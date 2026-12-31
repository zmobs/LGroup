import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:lgroup_chat_core/lgroup_chat_core.dart';
import 'package:path/path.dart' as p;

import 'chat_service.dart';
import 'lan_direct_status.dart';

/// 主终端局域网直连协调器（已退役，仅兼容 `hub.enabled=false` 旧云端模式）。
///
/// Hub 模式（默认）不启动本类：在线与任务链路由主终端 Hub / HubLink 承担，
/// 不再需要云端 `direct_ticket` 票据。旧模式保留以下职责边界：
/// 只加速「任务结果回主终端」这一跳，**派发与审批仍在云端**——daemon 只执行
/// 服务端放行下发的 bot_task，本类从不经 LAN 下发任何执行指令。LAN 收到的帧
/// 只有 `bot_agent_step_result` 一种，经白名单 + 去重后喂进
/// [ChatService.injectFrame]，让 `waitForAgentStepResult` 的等待者即刻收敛。
///
/// 生命周期：随旧模式会话 start/stop。任何一步失败（多播被墙、端口占用、
/// 票据没下来、对端离线）都静默降级——没有 LAN 时云端路径完全等价。
@Deprecated(
  '旧 LAN 直连票据协调器仅兼容 hub.enabled=false 旧云端模式；'
  'Hub 模式改用主终端 HubLink（core/hub_core）。',
)
class LanDirectCoordinator {
  LanDirectCoordinator({
    required this.service,
    required this.logger,
    this.beaconTimeout = const Duration(seconds: 8),
    this.dataDirectory,
  });

  /// 持有 role=agent 的会话；它本身就是 ChatSession，可直接 inject/要票。
  final ChatService service;
  final ChatLogger logger;
  final Duration beaconTimeout;

  /// 诊断状态文件落盘目录（`<数据目录>/lan_direct/status.json`）；为空时不写。
  final Directory? dataDirectory;

  LanBeaconListener? _beacon;
  LanDirectChannel? _channel;
  Timer? _housekeeping;

  /// 最近一台匹配到目标 bot 的 daemon beacon（beacon 每 2s 刷新）。
  LanBeaconInfo? _agentHost;

  /// 同网段已发现的 daemon：终端 id → 最近一次 beacon 时间。
  final Map<String, DateTime> _seenBeacons = <String, DateTime>{};

  /// 收到过的全部 beacon（含未匹配 bot 名册的）：terminal id → 观测记录。
  final Map<String, LanBeaconObservation> _beaconObservations =
      <String, LanBeaconObservation>{};

  /// 未匹配告警限频：terminal id → 上次日志时间。
  final Map<String, DateTime> _unmatchedLoggedAt = <String, DateTime>{};

  /// 当前已建立直连的 daemon 终端 id；空串表示未建连。
  String _connectedTerminalId = '';

  /// 当前持有有效票据的 botId；票据到手后为对应 bot 建通道。
  String? _ticketBotId;
  String? _ticket;

  /// 已收敛的 stepId：云端与 LAN 谁先到都只喂一次，避免重复回调/重复唤醒。
  final Set<String> _settledSteps = <String>{};

  /// 保存并链式转发会话原有的步骤结果回调（若别处已挂）。
  void Function(RemoteBotAgentStepResult result)? _previousStepResult;

  String _lastStatusSignature = '';
  DateTime _lastStatusWriteAt = DateTime.fromMillisecondsSinceEpoch(0);
  bool _stopped = false;

  bool get isStarted => _beacon != null;

  bool get isConnected => _channel?.isOpen ?? false;

  /// 最近一次诊断快照（与落盘文件同构）。
  LanDirectDiagnostics get diagnostics {
    final beacon = _beacon;
    final observations = _beaconObservations.values.toList()
      ..sort((a, b) => a.terminalId.compareTo(b.terminalId));
    final owners = <String>{
      for (final bot in service.bots)
        if (bot.ownerTerminalId.isNotEmpty) bot.ownerTerminalId,
    }.toList()..sort();
    return LanDirectDiagnostics(
      updatedAt: DateTime.now(),
      listenerActive: beacon?.isActive ?? false,
      listenerError: beacon?.lastError ?? '',
      localAddresses: beacon?.localAddresses ?? const <String>[],
      packetsReceived: beacon?.packetsReceived ?? 0,
      lastPacketAt: beacon?.lastPacketAt,
      lastPacketFrom: beacon?.lastPacketFrom ?? '',
      lastPacketTerminalId: beacon?.lastPacketTerminalId ?? '',
      beacons: observations,
      botOwners: owners,
      connectedTerminalId: _connectedTerminalId,
      ticketPresent: _ticket != null,
      ticketBotId: _ticketBotId ?? '',
      beaconTimeoutSeconds: beaconTimeout.inSeconds,
    );
  }

  void start() {
    if (_beacon != null) {
      return;
    }
    _stopped = false;
    _previousStepResult = service.onBotAgentStepResult;
    service.onBotAgentStepResult = _onStepResult;
    service.onDirectTicket = _onDirectTicket;

    _seenBeacons.clear();
    _beaconObservations.clear();
    _unmatchedLoggedAt.clear();
    _connectedTerminalId = '';
    _publishLanStatus(forceWrite: true);
    _beacon = LanBeaconListener(logger: logger, onBeacon: _onBeacon);
    unawaited(_startListener());
    // 定时清理过期 beacon：以前只在收到下一帧时才清理，beacon 停了界面会
    // 一直停在「已发现」，排查时看不出对端早已不广播。
    _housekeeping?.cancel();
    _housekeeping = Timer.periodic(const Duration(seconds: 2), (_) {
      _publishLanStatus();
    });
    logger.info('Lan', '直连协调器已启动（仅加速结果回程，派发仍走云端）');
  }

  Future<void> _startListener() async {
    final beacon = _beacon;
    if (beacon == null) {
      return;
    }
    await beacon.start();
    if (beacon.isActive) {
      logger.info('Lan', 'beacon 监听可用：本机地址=${beacon.localAddresses.join('、')}');
    } else {
      logger.warn('Lan', 'beacon 监听不可用：${beacon.lastError}');
    }
    _publishLanStatus(forceWrite: true);
  }

  Future<void> stop() async {
    _stopped = true;
    _housekeeping?.cancel();
    _housekeeping = null;
    final beacon = _beacon;
    _beacon = null;
    await beacon?.stop();
    await _channel?.close();
    _channel = null;
    _agentHost = null;
    _seenBeacons.clear();
    _beaconObservations.clear();
    _unmatchedLoggedAt.clear();
    _connectedTerminalId = '';
    _publishLanStatus(forceWrite: true);
    _ticket = null;
    _ticketBotId = null;
    _settledSteps.clear();
    if (identical(service.onBotAgentStepResult, _onStepResult)) {
      service.onBotAgentStepResult = _previousStepResult;
    }
    _previousStepResult = null;
    service.onDirectTicket = null;
  }

  /// 主动刷新局域网直连探测：停掉旧多播监听与通道后重新绑定。
  ///
  /// 网络切换 / 睡眠唤醒后旧 socket 可能仍绑在失效网卡上，靠 beacon 自己
  /// 恢复不了；由界面按钮、CLI 或网络恢复事件显式触发。
  Future<void> refresh() async {
    if (_beacon == null && _stopped) {
      // 协调器从未启动或已彻底停止：按正常启动流程重建。
      logger.info('Lan', '主动刷新直连探测：启动协调器');
      start();
      return;
    }
    logger.info('Lan', '主动刷新直连探测：重建 beacon 监听与通道');
    await stop();
    start();
    logger.info('Lan', '直连探测已刷新（已重新绑定多播监听）');
  }

  void _onBeacon(LanBeaconInfo beacon) {
    final now = DateTime.now();
    // 只对「名册里存在、且归属这台 daemon」的 bot 感兴趣。
    final matched = service.bots.any(
      (bot) => bot.ownerTerminalId == beacon.terminalId,
    );
    final alreadyDiscovered = _seenBeacons.containsKey(beacon.terminalId);
    _beaconObservations[beacon.terminalId] = LanBeaconObservation(
      terminalId: beacon.terminalId,
      name: beacon.name,
      address: beacon.address,
      port: beacon.port,
      matched: matched,
      lastSeenAt: now,
    );
    if (!matched) {
      // 收到但匹配不上：以前静默 return，现场完全看不出对端在广播。
      final owners = <String>{
        for (final bot in service.bots)
          if (bot.ownerTerminalId.isNotEmpty) bot.ownerTerminalId,
      };
      final last = _unmatchedLoggedAt[beacon.terminalId];
      if (last == null || now.difference(last) > const Duration(seconds: 30)) {
        _unmatchedLoggedAt[beacon.terminalId] = now;
        logger.info(
          'Lan',
          '收到 beacon 但名册里没有归属它的 bot：device=${beacon.terminalId} '
              'name=${beacon.name} 来源=${beacon.address}:${beacon.port}；'
              '当前机器人归属=[${owners.join('、')}]',
        );
      }
      _publishLanStatus();
      return;
    }
    _agentHost = beacon;
    _seenBeacons[beacon.terminalId] = now;
    if (!alreadyDiscovered) {
      logger.info(
        'Lan',
        '发现同网段分身：device=${beacon.terminalId} name=${beacon.name} '
            '来源=${beacon.address} 直连端口=${beacon.port}',
      );
    } else {
      logger.debug(
        'Lan',
        'beacon 刷新：device=${beacon.terminalId} 来源=${beacon.address}',
      );
    }
    _publishLanStatus();
    final ticketBotId = _ticketBotId;
    if (_ticket == null || ticketBotId == null) {
      return;
    }
    // beacon 刷新可能换了 IP 或换了 daemon：只连票据归属的那台。
    final belongs = service.bots.any(
      (bot) =>
          bot.id == ticketBotId && bot.ownerTerminalId == beacon.terminalId,
    );
    if (belongs) {
      unawaited(_connect(beacon));
    }
  }

  void _onDirectTicket(Map<String, dynamic> frame) {
    final ticket = frame['ticket'];
    final botId = frame['botId'];
    if (ticket is! String || ticket.isEmpty || botId is! String) {
      return;
    }
    // 票据绑定 bot：只连它归属的那台 daemon，避免多 bot 场景连错对端。
    final ownerTerminalId = <String>[
      for (final bot in service.bots)
        if (bot.id == botId) bot.ownerTerminalId,
    ];
    final host = _agentHost;
    if (host == null ||
        (ownerTerminalId.isNotEmpty &&
            !ownerTerminalId.contains(host.terminalId))) {
      logger.info(
        'Lan',
        '收到直连票据但尚未匹配到 beacon：botId=$botId 归属=$ownerTerminalId '
            '当前已匹配 host=${host?.terminalId ?? '(无)'}',
      );
      return;
    }
    logger.info(
      'Lan',
      '收到直连票据并开始建连：botId=$botId host=${host.terminalId} '
          '${host.address}:${host.port}',
    );
    _ticket = ticket;
    _ticketBotId = botId;
    unawaited(_connect(host));
  }

  Future<void> _connect(LanBeaconInfo host) async {
    final ticket = _ticket;
    if (ticket == null || _channel?.isOpen == true) {
      return;
    }
    final channel = _channel ?? LanDirectChannel(logger: logger);
    _channel = channel;
    final ok = await channel.connect(
      host: host.address,
      port: host.port,
      ticket: ticket,
      terminalId: service.credentials.terminalId,
      onFrame: _onFrame,
      onClosed: (reason) {
        if (_connectedTerminalId == host.terminalId) {
          _connectedTerminalId = '';
          _publishLanStatus();
        }
        logger.info('Lan', '直连断开（$reason），回落到云端结果路径');
      },
    );
    if (!ok) {
      await channel.close();
      if (identical(_channel, channel)) {
        _channel = null;
      }
      _publishLanStatus(forceWrite: true);
      logger.warn('Lan', '直连 ${host.address}:${host.port} 失败，已回落云端结果路径');
    } else {
      _connectedTerminalId = host.terminalId;
      _publishLanStatus(forceWrite: true);
      logger.info('Lan', '已直连 ${host.address}:${host.port}（仅加速结果回程）');
    }
  }

  /// 把发现 / 建连状态同步给共享会话，供分身网格展示增强通道。
  /// 同时刷新落盘诊断文件（`<数据目录>/lan_direct/status.json`）。
  void _publishLanStatus({bool forceWrite = false}) {
    final now = DateTime.now();
    final expired = <String>[];
    _seenBeacons.removeWhere((terminalId, seenAt) {
      final stale = now.difference(seenAt) > beaconTimeout;
      if (stale) {
        expired.add(terminalId);
      }
      return stale;
    });
    for (final terminalId in expired) {
      logger.info(
        'Lan',
        '分身 beacon 超时（>${beaconTimeout.inSeconds}s）：device=$terminalId，'
            '从已发现移除',
      );
    }
    _beaconObservations.removeWhere(
      (_, observation) =>
          now.difference(observation.lastSeenAt) > beaconTimeout,
    );
    service.updateLanDirect(
      LanDirectSnapshot(
        discoveredTerminalIds: Set<String>.unmodifiable(_seenBeacons.keys),
        connectedTerminalId: _connectedTerminalId,
      ),
    );
    _writeStatusFile(force: forceWrite);
  }

  void _writeStatusFile({required bool force}) {
    final dir = dataDirectory;
    if (dir == null) {
      return;
    }
    final diagnostics = this.diagnostics;
    final signature = <String>[
      '${diagnostics.listenerActive}',
      diagnostics.listenerError,
      diagnostics.connectedTerminalId,
      '${diagnostics.ticketPresent}',
      diagnostics.ticketBotId,
      '${diagnostics.packetsReceived}',
      diagnostics.botOwners.join(','),
      diagnostics.localAddresses.join(','),
      diagnostics.beacons
          .map((b) => '${b.terminalId}:${b.matched}:${b.address}:${b.port}')
          .join(','),
    ].join('|');
    final now = DateTime.now();
    final sameSignature = signature == _lastStatusSignature;
    final recentlyWritten =
        now.difference(_lastStatusWriteAt) < const Duration(seconds: 5);
    if (!force && sameSignature && recentlyWritten) {
      return;
    }
    _lastStatusSignature = signature;
    _lastStatusWriteAt = now;
    unawaited(_persistStatusFile(dir, diagnostics));
  }

  Future<void> _persistStatusFile(
    Directory dataDirectory,
    LanDirectDiagnostics diagnostics,
  ) async {
    try {
      final dir = Directory(p.join(dataDirectory.path, 'lan_direct'));
      if (!await dir.exists()) {
        await dir.create(recursive: true);
      }
      final payload = <String, Object?>{
        'version': 1,
        'scope': 'primary',
        'pid': pid,
        'alive': !_stopped && _beacon != null,
        ...diagnostics.toJson(),
      };
      await File(p.join(dir.path, 'status.json'))
          .writeAsString(const JsonEncoder.withIndent('  ').convert(payload));
    } on Object catch (error) {
      logger.warn('Lan', '写直连诊断文件失败：$error');
    }
  }

  void _onFrame(Map<String, dynamic> frame) {
    // 白名单：LAN 通道只接受步骤终态帧，其它一律丢弃。
    if (frame['type'] != ChatFrame.botAgentStepResult) {
      logger.warn('Lan', '丢弃非预期直连帧：${frame['type'] ?? '(无类型)'}');
      return;
    }
    final stepId = frame['stepId'];
    if (stepId is! String || stepId.isEmpty) {
      return;
    }
    // 云端结果可能已经收敛过这一步；重复 inject 会重复触发回调与等待者。
    if (_settledSteps.contains(stepId)) {
      return;
    }
    service.injectFrame(frame);
  }

  void _onStepResult(RemoteBotAgentStepResult result) {
    // 记录终态 stepId：云端的 bot_agent_step_result 也走这个回调，记下后
    // LAN 那份重复帧就不会再 inject。非终态（dispatched/pending）不记。
    if (result.isSettled) {
      _settledSteps.add(result.stepId);
      // 防止集合无限增长：一次 Agent run 的步骤数远小于此，取个稳妥上限。
      if (_settledSteps.length > 2000) {
        _settledSteps.clear();
        _settledSteps.add(result.stepId);
      }
    }
    _previousStepResult?.call(result);
  }
}
