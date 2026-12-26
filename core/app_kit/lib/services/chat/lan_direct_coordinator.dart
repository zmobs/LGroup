import 'dart:async';

import 'package:lgroup_chat_core/lgroup_chat_core.dart';

import 'chat_service.dart';
import 'lan_direct_status.dart';

/// 主终端局域网直连协调器。
///
/// 职责边界（doc/lan-direct-connect.md）：只加速「任务结果回主终端」这一跳，
/// **派发与审批仍在云端**——daemon 只执行服务端放行下发的 bot_task，本类从不
/// 经 LAN 下发任何执行指令。LAN 收到的帧只有 `bot_agent_step_result` 一种，
/// 经白名单 + 去重后喂进 [ChatService.injectFrame]，让 `waitForAgentStepResult`
/// 的等待者即刻收敛，省掉 daemon→CF 边缘→主终端那一跳（云端那份结果照旧到达，
/// 用于簿记/进度卡/历史）。
///
/// 生命周期：随会话 start/stop。任何一步失败（多播被墙、端口占用、票据没下来、
/// 对端离线）都静默降级——没有 LAN 时云端路径完全等价。
class LanDirectCoordinator {
  LanDirectCoordinator({
    required this.service,
    required this.logger,
    this.beaconTimeout = const Duration(seconds: 8),
  });

  /// 持有 role=agent 的会话；它本身就是 ChatSession，可直接 inject/要票。
  final ChatService service;
  final ChatLogger logger;
  final Duration beaconTimeout;

  LanBeaconListener? _beacon;
  LanDirectChannel? _channel;

  /// 最近一台匹配到目标 bot 的 daemon beacon（beacon 每 2s 刷新）。
  LanBeaconInfo? _agentHost;

  /// 同网段已发现的 daemon：终端 id → 最近一次 beacon 时间。
  final Map<String, DateTime> _seenBeacons = <String, DateTime>{};

  /// 当前已建立直连的 daemon 终端 id；空串表示未建连。
  String _connectedTerminalId = '';

  /// 当前持有有效票据的 botId；票据到手后为对应 bot 建通道。
  String? _ticketBotId;
  String? _ticket;

  /// 已收敛的 stepId：云端与 LAN 谁先到都只喂一次，避免重复回调/重复唤醒。
  final Set<String> _settledSteps = <String>{};

  /// 保存并链式转发会话原有的步骤结果回调（若别处已挂）。
  void Function(RemoteBotAgentStepResult result)? _previousStepResult;

  bool get isConnected => _channel?.isOpen ?? false;

  void start() {
    if (_beacon != null) {
      return;
    }
    _previousStepResult = service.onBotAgentStepResult;
    service.onBotAgentStepResult = _onStepResult;
    service.onDirectTicket = _onDirectTicket;

    _seenBeacons.clear();
    _connectedTerminalId = '';
    _publishLanStatus();
    _beacon = LanBeaconListener(logger: logger, onBeacon: _onBeacon);
    unawaited(_beacon!.start());
    logger.info('Lan', '直连协调器已启动（仅加速结果回程，派发仍走云端）');
  }

  Future<void> stop() async {
    final beacon = _beacon;
    _beacon = null;
    await beacon?.stop();
    await _channel?.close();
    _channel = null;
    _agentHost = null;
    _seenBeacons.clear();
    _connectedTerminalId = '';
    _publishLanStatus();
    _ticket = null;
    _ticketBotId = null;
    _settledSteps.clear();
    if (identical(service.onBotAgentStepResult, _onStepResult)) {
      service.onBotAgentStepResult = _previousStepResult;
    }
    _previousStepResult = null;
    service.onDirectTicket = null;
  }

  void _onBeacon(LanBeaconInfo beacon) {
    // 只对「名册里存在、且归属这台 daemon」的 bot 感兴趣。
    final matched = service.bots.any(
      (bot) => bot.ownerTerminalId == beacon.terminalId,
    );
    if (!matched) {
      return;
    }
    _agentHost = beacon;
    _seenBeacons[beacon.terminalId] = DateTime.now();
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
      return;
    }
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
    } else {
      _connectedTerminalId = host.terminalId;
      _publishLanStatus();
      logger.info('Lan', '已直连 ${host.address}:${host.port}（仅加速结果回程）');
    }
  }

  /// 把发现 / 建连状态同步给共享会话，供分身网格展示增强通道。
  void _publishLanStatus() {
    final now = DateTime.now();
    _seenBeacons.removeWhere(
      (_, seenAt) => now.difference(seenAt) > beaconTimeout,
    );
    service.updateLanDirect(
      LanDirectSnapshot(
        discoveredTerminalIds: Set<String>.unmodifiable(_seenBeacons.keys),
        connectedTerminalId: _connectedTerminalId,
      ),
    );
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
