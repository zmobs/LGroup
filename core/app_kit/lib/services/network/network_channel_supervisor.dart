import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../../core/app_logger.dart';
import '../../core/atomic_file.dart';
import '../chat/chat_service.dart';
import '../chat/lan_direct_coordinator.dart';

/// 主终端内置网络通道的类型。
enum NetworkChannelKind { cloudWebSocket, lanDirect }

extension NetworkChannelKindName on NetworkChannelKind {
  String get wireName => switch (this) {
    NetworkChannelKind.cloudWebSocket => 'cloud_ws',
    NetworkChannelKind.lanDirect => 'lan_direct',
  };
}

/// 统一通道状态。协议内的细分状态（如 connected / connecting / error）
/// 由各自适配器映射到这一组，供界面、CLI 与诊断文件统一读取。
enum NetworkChannelState { stopped, starting, ready, degraded, error }

/// 单条通道的统一快照。
class NetworkChannelSnapshot {
  const NetworkChannelSnapshot({
    required this.id,
    required this.kind,
    required this.state,
    this.lastError = '',
    this.lastActivityAt,
    this.details = const <String, Object?>{},
  });

  final String id;
  final NetworkChannelKind kind;
  final NetworkChannelState state;
  final String lastError;
  final DateTime? lastActivityAt;
  final Map<String, Object?> details;

  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'kind': kind.wireName,
    'state': state.name,
    'lastError': lastError,
    if (lastActivityAt != null)
      'lastActivityAt': lastActivityAt!.toIso8601String(),
    'details': details,
  };
}

/// 统一监督器管理的通道接口：只统一生命周期、刷新与诊断，不统一传输实现。
abstract class ManagedNetworkChannel {
  String get id;

  NetworkChannelKind get kind;

  NetworkChannelSnapshot snapshot();

  Future<void> start();

  Future<void> stop();

  /// 网络切换 / 睡眠唤醒 / 手动刷新；由通道按自身协议决定怎么恢复。
  Future<void> refresh({bool forceReconnect = false});
}

/// 云端 WebSocket 通道适配器：状态与重连状态机仍由 [ChatService] 负责。
class CloudWebSocketChannel implements ManagedNetworkChannel {
  CloudWebSocketChannel({required this.service});

  final ChatService service;

  @override
  String get id => 'cloud-ws';

  @override
  NetworkChannelKind get kind => NetworkChannelKind.cloudWebSocket;

  @override
  NetworkChannelSnapshot snapshot() {
    final state = switch (service.state) {
      ChatConnectionState.connected => NetworkChannelState.ready,
      ChatConnectionState.connecting => NetworkChannelState.starting,
      ChatConnectionState.error => NetworkChannelState.error,
      ChatConnectionState.disconnected => NetworkChannelState.stopped,
    };
    final details = <String, Object?>{};
    if (service.hasCredentials) {
      try {
        final credentials = service.credentials;
        details['wsUrl'] = credentials.wsUrl;
        details['room'] = credentials.room;
        details['terminalId'] = credentials.terminalId;
      } catch (_) {
        // 凭据正在切换时读不到，不影响连接状态本身。
      }
    }
    return NetworkChannelSnapshot(
      id: id,
      kind: kind,
      state: state,
      lastError: service.lastError ?? '',
      details: details,
    );
  }

  @override
  Future<void> start() async {
    if (service.hasCredentials &&
        service.state == ChatConnectionState.disconnected) {
      unawaited(service.connect());
    }
  }

  @override
  Future<void> stop() => service.disconnect();

  @override
  Future<void> refresh({bool forceReconnect = false}) async {
    if (forceReconnect) {
      await service.disconnect();
    }
    final state = service.state;
    if (state == ChatConnectionState.connected ||
        state == ChatConnectionState.connecting) {
      return;
    }
    await service.connect();
  }
}

/// 局域网直连通道适配器：发现、票据与直连管道仍由 [LanDirectCoordinator] 负责。
class LanDirectChannel implements ManagedNetworkChannel {
  LanDirectChannel({required this.coordinator});

  final LanDirectCoordinator coordinator;

  @override
  String get id => 'lan-direct';

  @override
  NetworkChannelKind get kind => NetworkChannelKind.lanDirect;

  @override
  NetworkChannelSnapshot snapshot() {
    final diagnostics = coordinator.diagnostics;
    final error = diagnostics.listenerError;
    final state = !coordinator.isStarted
        ? NetworkChannelState.stopped
        : error.isNotEmpty
        ? NetworkChannelState.error
        : diagnostics.listenerActive
        ? (coordinator.isConnected
              ? NetworkChannelState.ready
              : NetworkChannelState.degraded)
        : NetworkChannelState.starting;
    final discovered = <String>[
      for (final beacon in diagnostics.beacons)
        if (beacon.matched) beacon.terminalId,
    ]..sort();
    return NetworkChannelSnapshot(
      id: id,
      kind: kind,
      state: state,
      lastError: error,
      lastActivityAt: diagnostics.lastPacketAt,
      details: <String, Object?>{
        'listenerActive': diagnostics.listenerActive,
        'localAddresses': diagnostics.localAddresses,
        'discoveredTerminalIds': discovered,
        'connectedTerminalId': diagnostics.connectedTerminalId,
        'ticketPresent': diagnostics.ticketPresent,
        'packetsReceived': diagnostics.packetsReceived,
      },
    );
  }

  @override
  Future<void> start() async {
    coordinator.start();
  }

  @override
  Future<void> stop() => coordinator.stop();

  @override
  Future<void> refresh({bool forceReconnect = false}) => coordinator.refresh();
}

/// 主终端网络通道统一监督器。
///
/// 只集中做四件事：
/// - 生命周期：统一 start/stop 各内置通道；
/// - 恢复入口：网络/睡眠唤醒恢复时统一触发各通道 refresh；
/// - 可观测性：轮询/事件后生成统一快照，记录状态变迁日志并写入
///   `<数据目录>/network/status.json`；
/// - 状态查询：供状态灯、终端页、CLI 读取统一通道视图。
///
/// 传输协议、心跳、重连状态机仍留在各自实现里：云端 WS 是主路径，LAN 直连
/// 只是结果回程加速，二者不共享重试状态，也不能互相影响在线判定。
class NetworkChannelSupervisor extends ChangeNotifier {
  NetworkChannelSupervisor({
    required List<ManagedNetworkChannel> channels,
    this.dataDirectory,
    this.pollInterval = const Duration(seconds: 2),
  }) : _channels = List<ManagedNetworkChannel>.unmodifiable(channels);

  final List<ManagedNetworkChannel> _channels;
  final Directory? dataDirectory;
  final Duration pollInterval;

  final Map<String, NetworkChannelSnapshot> _snapshots =
      <String, NetworkChannelSnapshot>{};
  Future<void> _writeChain = Future<void>.value();
  Timer? _pollTimer;
  bool _started = false;
  bool _disposed = false;
  String _lastSignature = '';
  DateTime _lastStatusWriteAt = DateTime.fromMillisecondsSinceEpoch(0);

  bool get isStarted => _started;

  List<ManagedNetworkChannel> get channels => _channels;

  /// 按注册顺序返回最近一次快照。
  List<NetworkChannelSnapshot> get snapshots => <NetworkChannelSnapshot>[
    for (final channel in _channels)
      if (_snapshots[channel.id] != null) _snapshots[channel.id]!,
  ];

  NetworkChannelSnapshot? snapshotOf(String id) => _snapshots[id];

  /// 诊断文件同构载荷：`<数据目录>/network/status.json`。
  Map<String, Object?> toJson() => <String, Object?>{
    'version': 1,
    'alive': _started,
    'updatedAt': DateTime.now().toIso8601String(),
    'channels': <Object?>[for (final snapshot in snapshots) snapshot.toJson()],
  };

  Future<void> start() async {
    if (_started || _disposed) {
      return;
    }
    _started = true;
    AppLogger.instance.info(
      'NetSupervisor',
      '启动网络通道监督：${_channels.map((channel) => channel.id).join('、')}',
    );
    for (final channel in _channels) {
      try {
        await channel.start();
      } catch (error, stackTrace) {
        AppLogger.instance.warn(
          'NetSupervisor',
          '启动通道 ${channel.id} 失败',
          error: error,
          stackTrace: stackTrace,
        );
      }
    }
    _pollTimer?.cancel();
    _pollTimer = Timer.periodic(pollInterval, (_) => refreshSnapshots());
    refreshSnapshots(forceNotify: true, forceWrite: true);
  }

  Future<void> stop() async {
    if (!_started && _pollTimer == null) {
      return;
    }
    _started = false;
    _pollTimer?.cancel();
    _pollTimer = null;
    for (final channel in _channels.reversed) {
      try {
        await channel.stop();
      } catch (error, stackTrace) {
        AppLogger.instance.warn(
          'NetSupervisor',
          '停止通道 ${channel.id} 失败',
          error: error,
          stackTrace: stackTrace,
        );
      }
    }
    refreshSnapshots(forceNotify: true, forceWrite: true);
    await _writeChain;
  }

  /// 统一恢复入口：网络切换、睡眠唤醒或应用回到前台时由宿主调用。
  Future<void> handleNetworkChanged({bool forceReconnect = false}) async {
    if (!_started || _disposed) {
      return;
    }
    AppLogger.instance.info(
      'NetSupervisor',
      '刷新全部网络通道（forceReconnect=$forceReconnect）',
    );
    await Future.wait<void>(<Future<void>>[
      for (final channel in _channels) _refreshChannel(channel, forceReconnect),
    ]);
    refreshSnapshots(forceNotify: true, forceWrite: true);
  }

  Future<void> _refreshChannel(
    ManagedNetworkChannel channel,
    bool forceReconnect,
  ) async {
    try {
      await channel.refresh(forceReconnect: forceReconnect);
    } catch (error, stackTrace) {
      AppLogger.instance.warn(
        'NetSupervisor',
        '刷新通道 ${channel.id} 失败',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }

  /// 生成快照并按内容去重通知 / 落盘。
  void refreshSnapshots({bool forceNotify = false, bool forceWrite = false}) {
    if (_disposed) {
      return;
    }
    final next = <String, NetworkChannelSnapshot>{};
    for (final channel in _channels) {
      try {
        next[channel.id] = channel.snapshot();
      } catch (error) {
        next[channel.id] = NetworkChannelSnapshot(
          id: channel.id,
          kind: channel.kind,
          state: NetworkChannelState.error,
          lastError: '$error',
        );
      }
    }
    final signature = jsonEncode(<Object?>[
      for (final channel in _channels)
        if (next[channel.id] != null) next[channel.id]!.toJson(),
    ]);
    final changed = signature != _lastSignature;
    if (!changed && !forceNotify) {
      // 状态未变化也定期刷新文件，保证 CLI 的新鲜度判定能区分「存活且稳定」
      // 与「主终端已退出、文件停更」。
      final staleWrite =
          DateTime.now().difference(_lastStatusWriteAt) >=
          const Duration(seconds: 30);
      if (forceWrite || staleWrite) {
        unawaited(_writeStatusFile());
      }
      return;
    }
    if (changed) {
      _logTransitions(next);
      _lastSignature = signature;
    }
    _snapshots
      ..clear()
      ..addAll(next);
    if (forceNotify || changed) {
      notifyListeners();
    }
    unawaited(_writeStatusFile());
  }

  void _logTransitions(Map<String, NetworkChannelSnapshot> next) {
    for (final channel in _channels) {
      final current = next[channel.id];
      if (current == null) {
        continue;
      }
      final previous = _snapshots[channel.id];
      final stateChanged = previous?.state != current.state;
      final errorChanged = previous?.lastError != current.lastError;
      if (!stateChanged && !errorChanged) {
        continue;
      }
      final message =
          '通道 ${channel.id} 状态 ${previous?.state.name ?? '(未注册)'} -> '
          '${current.state.name}'
          '${current.lastError.isEmpty ? '' : '：${current.lastError}'}';
      if (current.state == NetworkChannelState.error) {
        AppLogger.instance.warn('NetSupervisor', message);
      } else {
        AppLogger.instance.info('NetSupervisor', message);
      }
    }
  }

  Future<void> _writeStatusFile() {
    final directory = dataDirectory;
    if (directory == null) {
      return Future<void>.value();
    }
    _lastStatusWriteAt = DateTime.now();
    final payload = toJson();
    final text = const JsonEncoder.withIndent('  ').convert(payload);
    _writeChain = _writeChain.then((_) async {
      try {
        final root = Directory(p.join(directory.path, 'network'));
        await root.create(recursive: true);
        await writeStringAtomically(
          File(p.join(root.path, 'status.json')),
          text,
        );
      } catch (error, stackTrace) {
        AppLogger.instance.warn(
          'NetSupervisor',
          '写网络通道诊断文件失败',
          error: error,
          stackTrace: stackTrace,
        );
      }
    });
    return _writeChain;
  }

  @override
  void dispose() {
    if (_disposed) {
      return;
    }
    _disposed = true;
    _pollTimer?.cancel();
    _pollTimer = null;
    super.dispose();
  }
}
