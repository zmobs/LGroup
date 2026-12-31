import 'dart:async';
import 'dart:io';

import 'package:lgroup_chat_core/lgroup_chat_core.dart';

/// daemon 侧局域网直连宿主：beacon 广播 + 票据门禁 ws 服务端。
///
/// **已退役（Deprecated）**：仅兼容 `hub.enabled=false` 的旧云端 Room 模式与旧
/// `direct_ticket` 票据路径；Hub 模式（默认）使用 `core/hub_core` 的 HubLink 握手
/// 与端到端加密链路，不再执行本类。
///
/// 职责边界（doc/lan-direct-connect.md）：
/// - 本类只管**传输与鉴权**，不管帧语义——对端帧原样回调 [onPeerFrame]，
///   回给对端的帧走 [sendToPeer]，由 daemon 的执行层决定怎么应答。
/// - 票据来自云端：daemon 收到 `direct_ticket` 帧（由 `AgentWsClient` 转交
///   [acceptDirectTicketFrame]）后，在有效期内放行持票连接；票据不落盘。
/// - beacon 每 2s 广播一次本机直连端口与终端 id，主终端监听发现。
///
/// 已知取舍：v1 票据在有效期内可重复使用（支持断线重连不重新要票）；
/// 票据只能从同一云端通道获得，泄露面收敛在同一 LAN 内。
class LanDirectHost {
  LanDirectHost({
    required this.terminalId,
    required this.logger,
    required this.onPeerFrame,
    this.port = kLanDirectDefaultPort,
    this.deviceName,
    this.beaconInterval = const Duration(seconds: 2),
  });

  /// 本机终端 id：进 beacon 载荷，主终端用它匹配目标 bot 的归属设备。
  final String terminalId;
  final ChatLogger logger;

  /// 收到对端一帧（ping/pong 已消化）。由 daemon 的执行层实现语义。
  final void Function(Map<String, dynamic> frame) onPeerFrame;

  /// 直连 ws 端口。
  final int port;

  /// beacon 里的展示名（设备名）；为空时用终端 id。
  final String? deviceName;
  final Duration beaconInterval;

  LanDirectServer? _server;
  LanBeaconAnnouncer? _beacon;
  String _startError = '';
  List<String> _localAddresses = const <String>[];
  bool _refreshing = false;

  /// 当前有效票据；null 表示云端还没下发，任何直连都被拒。
  _DirectTicket? _ticket;

  bool get hasPeer => _server?.hasPeer ?? false;

  /// 服务端是否已监听（绑定失败时为 false，直连不可用但 daemon 正常运行）。
  bool get isServing => _server != null;

  /// 现场自检用的状态快照（`dobuilder-agent ctl lan.status` 直接消费）。
  Map<String, Object?> status() => <String, Object?>{
    'terminalId': terminalId,
    'deviceName': deviceName ?? '',
    'serving': isServing,
    'wsPort': _server?.boundPort ?? port,
    'hasPeer': hasPeer,
    'localAddresses': _localAddresses,
    'startError': _startError,
    'ticket': _ticket == null
        ? const <String, Object?>{'present': false}
        : <String, Object?>{
            'present': true,
            'expiresAt': _ticket!.expiresAt.toIso8601String(),
            'expired': DateTime.now().isAfter(_ticket!.expiresAt),
          },
    'beacon': _beacon?.statusJson(),
  };

  /// 启动 beacon 与直连 ws 服务端。失败只记日志，不抛出——直连是增强
  /// 通道，云端路径必须完全不受影响。
  Future<void> start() async {
    if (_server != null) {
      return;
    }
    _localAddresses = await _localIPv4Addresses();
    final server = LanDirectServer(
      port: port,
      validateTicket: validateTicket,
      onFrame: onPeerFrame,
      logger: logger,
      logTag: 'Lan',
    );
    await server.start();
    if (!server.isServing) {
      // 绑定失败：LanDirectServer.start 内部已记日志，不再起 beacon。
      _startError = '直连端口 $port 绑定失败，beacon 未启动（直连不可用）';
      logger.warn('Lan', _startError);
      return;
    }
    _server = server;
    _startError = '';
    final beacon = LanBeaconAnnouncer(
      infoBuilder: () => LanBeaconInfo(
        terminalId: terminalId,
        name: deviceName?.isNotEmpty == true ? deviceName! : terminalId,
        port: server.boundPort ?? port,
        address: '',
      ),
      interval: beaconInterval,
      logger: logger,
      logTag: 'Lan',
    );
    await beacon.start();
    _beacon = beacon;
    logger.info(
      'Lan',
      '直连宿主已启动：ws=:$port beacon=${beacon.isActive ? '开' : '关'} '
          '本机地址=${_localAddresses.join('、')}',
    );
  }

  /// 网络切换 / 睡眠唤醒后主动重启：重建 48986 ws 服务端与 beacon 发送口，
  /// 让多播从新的默认网卡重新发出。保留当前票据（有效期内仍可放行）。
  Future<void> refresh() async {
    if (_refreshing) {
      return;
    }
    _refreshing = true;
    try {
      logger.info('Lan', '主动刷新直连宿主：重建 ws 服务端与 beacon');
      await _beacon?.stop();
      _beacon = null;
      await _server?.stop();
      _server = null;
      _startError = '';
      await start();
    } finally {
      _refreshing = false;
    }
  }

  Future<void> stop() async {
    await _beacon?.stop();
    _beacon = null;
    await _server?.stop();
    _server = null;
    _ticket = null;
  }

  /// 处理云端下发的 `direct_ticket` 帧；不在有效期的帧被忽略。
  void acceptDirectTicketFrame(Map<String, dynamic> frame) {
    final ticket = frame['ticket'];
    final ttl = frame['ttlMs'];
    if (ticket is! String || ticket.isEmpty) {
      return;
    }
    final expiresAt = DateTime.now().add(
      ttl is num && ttl > 0
          ? Duration(milliseconds: ttl.toInt())
          : kLanDirectTicketTtl,
    );
    _ticket = _DirectTicket(token: ticket, expiresAt: expiresAt);
    logger.info('Lan', '收到直连票据，有效期至 $expiresAt');
  }

  /// 校验对端出示的票据：存在、匹配、未过期。
  bool validateTicket(String ticket, String terminalId) {
    final current = _ticket;
    if (current == null) {
      logger.warn('Lan', '拒绝直连：云端尚未下发票据');
      return false;
    }
    if (current.token != ticket) {
      logger.warn('Lan', '拒绝直连：票据不匹配（terminalId=$terminalId）');
      return false;
    }
    if (DateTime.now().isAfter(current.expiresAt)) {
      logger.warn('Lan', '拒绝直连：票据已过期');
      return false;
    }
    return true;
  }

  /// 向对端发一帧；没有活跃对端时静默丢弃。
  void sendToPeer(Map<String, dynamic> frame) => _server?.send(frame);
}

class _DirectTicket {
  const _DirectTicket({required this.token, required this.expiresAt});

  final String token;
  final DateTime expiresAt;
}

Future<List<String>> _localIPv4Addresses() async {
  try {
    final interfaces = await NetworkInterface.list(
      type: InternetAddressType.IPv4,
      includeLoopback: false,
    );
    return <String>[
      for (final interface in interfaces)
        for (final address in interface.addresses)
          '${interface.name}:${address.address}',
    ];
  } on Object {
    return const <String>[];
  }
}
