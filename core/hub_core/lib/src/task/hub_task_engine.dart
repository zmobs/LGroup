import 'dart:async';

import '../daemon/hub_event_bus.dart';
import 'hub_task_policy.dart';
import 'hub_task_projection.dart';
import 'hub_task_store.dart';

/// 任务引擎抛出：参数非法、复核拒绝、状态不允许等。
class HubTaskException implements Exception {
  const HubTaskException(this.code, this.message);

  final String code;
  final String message;

  @override
  String toString() => 'HubTaskException($code): $message';
}

/// 任务引擎与链路层的接缝：按 peer 选链路（LAN 优先 / relay 兜底）并发送帧。
abstract interface class HubTaskLinkPort {
  /// 目标设备当前可用链路：`lan` / `relay`；离线返回 null。
  String? pickTransport(String peerId);

  /// 经指定链路发一帧；目标不在线/发送失败返回 false。
  Future<bool> sendFrame(
    String peerId,
    String transport,
    Map<String, dynamic> frame,
  );
}

/// 一次任务派发请求（审批输入与策略参数都来自本地名册/调用方）。
class HubTaskSubmitRequest {
  const HubTaskSubmitRequest({
    this.taskId = '',
    required this.botId,
    required this.ownerTerminalId,
    required this.capabilities,
    required this.writeCapabilities,
    required this.actionId,
    this.botName = '',
    this.approvalMode = HubTaskApprovalMode.confirm,
    this.allowWriteAuto = false,
    this.allowMediumAuto = false,
    this.args = const <String, dynamic>{},
    this.script = '',
    this.instruction = '',
    this.requesterId = '',
    this.triggerMessageId = '',
    this.topicId = '',
    this.projectId = '',
    this.scopeType = '',
    this.scopeId = '',
    this.appSessionId = '',
    this.appId = '',
    this.attachments = const <Map<String, dynamic>>[],
    this.review = const HubTaskReview(),
    this.userConfirmed,
  });

  /// 可选：调用方预分配的稳定任务 ID（多步 run 步骤先绑定 taskId）。
  final String taskId;
  final String botId;
  final String botName;
  final String ownerTerminalId;
  final Set<String> capabilities;
  final Set<String> writeCapabilities;
  final HubTaskApprovalMode approvalMode;
  final bool allowWriteAuto;
  final bool allowMediumAuto;
  final String actionId;
  final Map<String, dynamic> args;
  final String script;
  final String instruction;
  final String requesterId;
  final String triggerMessageId;
  final String topicId;
  final String projectId;
  final String scopeType;
  final String scopeId;
  final String appSessionId;
  final String appId;
  final List<Map<String, dynamic>> attachments;
  final HubTaskReview review;
  final Object? userConfirmed;
}

/// Hub 本地任务引擎（纯 Dart）：审批、派发、进度/结果收敛、确认卡、取消、
/// 超时扫描与重连重发。
///
/// - 单写者：所有状态落 `hub.db` 的 `tasks` / `task_events` / `confirmations`；
/// - 不依赖云端：无可用链路时立即收敛失败（「分身未连接主终端」），不排队等云端；
/// - 审批规则唯一实现是 [HubTaskPolicy]；执行端仍保留二次校验。
class HubTaskEngine {
  HubTaskEngine({
    required this.store,
    HubTaskLinkPort? linkPort,
    HubEventBus? events,
    HubTaskProgressProjector? projector,
    DateTime Function()? clock,
  }) : _linkPort = linkPort,
       _events = events,
       _projector = projector,
       _clock = clock ?? DateTime.now;

  final HubTaskStore store;
  final HubTaskLinkPort? _linkPort;
  final HubEventBus? _events;
  final HubTaskProgressProjector? _projector;
  final DateTime Function() _clock;

  static const String transportLan = 'lan';
  static const String transportRelay = 'relay';
  static const String transportNone = 'none';

  final List<void Function(HubTask task, HubTaskEvent? event)>
  _terminalListeners = <void Function(HubTask task, HubTaskEvent? event)>[];

  /// 正在进行的交互回答投递（`taskId|interactionId`），防止重连/扫描并发重复发送。
  final Set<String> _inFlightTaskInputs = <String>{};

  /// 每任务已应用的最大 `run_event.seq`，重复/旧 seq 的帧事件直接丢弃。
  final Map<String, int> _lastRunEventSeqs = <String, int>{};

  int _nowMs() => _clock().millisecondsSinceEpoch;

  /// 订阅任务终态（成功/失败/超时/取消/过期/拒绝），供多步 run 推进与会话续接用。
  void addTerminalListener(
    void Function(HubTask task, HubTaskEvent? event) listener,
  ) {
    _terminalListeners.add(listener);
  }

  void _notifyTerminal(HubTask task, HubTaskEvent? event) {
    if (!task.isTerminal) {
      return;
    }
    // 任务终态/超时/取消后清理尚未发出的交互回答，不再补偿投递。
    final canceled = store.cancelPendingTaskInputDeliveries(task.id);
    for (final item in canceled) {
      store.appendEvent(task.id, 'interaction_delivery', <String, dynamic>{
        'interactionId': item.interactionId,
        'peerId': item.peerId,
        'answer': item.answer,
        'status': 'canceled',
      });
    }
    for (final listener in List<void Function(HubTask, HubTaskEvent?)>.of(
      _terminalListeners,
    )) {
      listener(task, event);
    }
  }

  void _emit(String type, Map<String, dynamic> payload) {
    _events?.emit(type, payload);
  }

  void _projectConfirmation(HubConfirmation confirmation) {
    _projector?.projectConfirmation(confirmation);
  }

  void _emitTaskUpdated(HubTask task, {HubTaskEvent? event}) {
    _emit('task.updated', <String, dynamic>{
      'task': task.toJson(),
      if (event != null) 'event': event.toJson(),
    });
  }

  /// 把任务状态投影成进度卡消息；终态时回写 `result_message_id`，返回最新任务。
  HubTask _project(HubTask task, {String? note, String? phase}) {
    final projector = _projector;
    if (projector == null) {
      return task;
    }
    final message = projector.project(task, note: note, phase: phase);
    if (message == null) {
      return task;
    }
    if (task.isTerminal && task.resultMessageId == null) {
      return store.updateTask(task.id, resultMessageId: message.id) ?? task;
    }
    return task;
  }

  // ---- 派发与审批 ----

  /// 解析/派发一条结构化任务：校验 → 审批 → 落库 → 选链路并下发。
  Future<HubTask> submitTask(HubTaskSubmitRequest request) async {
    final actionId = request.actionId.trim();
    final botLabel = request.botName.trim().isEmpty
        ? request.botId
        : request.botName.trim();
    if (actionId.isEmpty || !request.capabilities.contains(actionId)) {
      throw HubTaskException(
        'invalid_action',
        '$botLabel：解析出的动作不可用（${actionId.isEmpty ? '空' : actionId}）',
      );
    }
    final argsError = HubTaskPolicy.argsSizeError(request.args);
    if (argsError != null) {
      throw HubTaskException('invalid_args', argsError);
    }
    if (actionId == 'app.invoke') {
      final invokeError = HubTaskPolicy.invokeArgsError(request.args);
      if (invokeError != null) {
        throw HubTaskException('invalid_args', invokeError);
      }
    }
    final scriptError = HubTaskPolicy.scriptSizeError(request.script);
    if (scriptError != null) {
      throw HubTaskException('invalid_args', scriptError);
    }
    final review = request.review;
    if (request.approvalMode == HubTaskApprovalMode.auto &&
        review.verdict == 'reject') {
      throw HubTaskException(
        'rejected',
        HubTaskPolicy.reviewRejectedMessage(botName: botLabel, review: review),
      );
    }

    // 同设备同应用同动作已有在途任务：复用，不重复派发。
    final rawApp = request.args['app'];
    if (HubTaskPolicy.isAppManageAction(actionId) &&
        rawApp is String &&
        rawApp.trim().isNotEmpty) {
      final active = store.findActiveAppManageTask(
        botId: request.botId,
        actionId: actionId,
        appId: rawApp,
      );
      if (active != null) {
        _emit('task.deduplicated', <String, dynamic>{'task': active.toJson()});
        return active;
      }
    }

    final decision = HubTaskPolicy.decideDispatch(
      mode: request.approvalMode,
      writeCapabilities: request.writeCapabilities,
      actionId: actionId,
      args: request.args,
      script: request.script,
      review: review,
      allowWriteAuto: request.allowWriteAuto,
      allowMediumAuto: request.allowMediumAuto,
      userConfirmed: request.userConfirmed,
    );
    final now = _nowMs();
    final trigger = request.triggerMessageId.trim().isEmpty
        ? 'dispatch:${store.newTaskId()}'
        : request.triggerMessageId.trim();
    final existingTask = store.findByTrigger(request.botId, trigger);
    if (existingTask != null) {
      return existingTask;
    }
    final ttlMs = HubTaskPolicy.taskTtlMs(
      actionId: actionId,
      isWrite: decision.isWrite,
    );

    String status;
    String approval = decision.approval;
    String transport = transportNone;
    String? error;
    int? expiresAtMs;

    if (decision.needsApproval) {
      status = 'pending_approval';
      approval = 'user';
      expiresAtMs = now + HubTaskPolicy.approvalTtl.inMilliseconds;
    } else {
      final picked = _pickTransport(request.ownerTerminalId);
      if (picked == null) {
        status = 'failed';
        error = '分身未连接主终端';
        expiresAtMs = now + ttlMs;
      } else {
        status = 'dispatched';
        transport = picked;
        expiresAtMs = now + ttlMs;
      }
    }

    final task = store.createTask(
      id: request.taskId.trim().isEmpty ? null : request.taskId.trim(),
      botId: request.botId,
      triggerMessageId: trigger,
      requesterId: request.requesterId,
      ownerTerminalId: request.ownerTerminalId,
      instruction: request.instruction.trim().isEmpty
          ? '$botLabel 执行 $actionId'
          : request.instruction.trim(),
      actionId: actionId,
      args: request.args,
      script: request.script,
      status: status,
      approval: approval,
      error: error,
      expiresAtMs: expiresAtMs,
      transport: transport,
      topicId: request.topicId,
      projectId: request.projectId,
      scopeType: request.scopeType,
      scopeId: request.scopeId,
      appSessionId: request.appSessionId,
      appId: request.appId,
      attachments: request.attachments,
    );
    _emit('task.created', <String, dynamic>{'task': task.toJson()});

    if (status == 'pending_approval') {
      final reason = HubTaskPolicy.approvalReason(
        review: review,
        readOnly: decision.readOnly,
        allowWriteAuto: request.allowWriteAuto,
      );
      final event = store.appendEvent(task.id, 'status', <String, dynamic>{
        'status': 'pending_approval',
        'approval': 'user',
        if (reason.isNotEmpty) 'reason': reason,
        'review': review.toJson(),
      });
      final current = _project(
        store.getTask(task.id)!,
        note: reason.isEmpty ? '等待审批' : reason,
      );
      _emitTaskUpdated(current, event: event);
      _emit('task.approval_required', <String, dynamic>{
        'task': current.toJson(),
        'reason': reason,
        'review': review.toJson(),
      });
      return current;
    }

    if (status == 'failed') {
      final event = store.appendEvent(task.id, 'status', <String, dynamic>{
        'status': 'failed',
        'error': error,
      });
      final current = _project(store.getTask(task.id)!, note: error);
      _emitTaskUpdated(current, event: event);
      _notifyTerminal(current, event);
      return current;
    }

    return _sendDispatchedTask(task);
  }

  /// 审批待确认任务：拒绝收敛为 `rejected`；批准后选链路下发。
  Future<HubTask> resolveApproval({
    required String taskId,
    required bool approved,
    String resolvedBy = '',
    bool? isWriteOverride,
  }) async {
    final task = store.getTask(taskId);
    if (task == null) {
      throw HubTaskException('not_found', '任务不存在：$taskId');
    }
    if (task.status != 'pending_approval') {
      throw HubTaskException('invalid_state', '任务不在待审批状态：${task.status}');
    }
    if (!approved) {
      final updated = store.updateTask(
        task.id,
        status: 'rejected',
        error: '用户拒绝了任务',
        progress: '已拒绝',
      )!;
      final event = store.appendEvent(task.id, 'status', <String, dynamic>{
        'status': 'rejected',
        'by': resolvedBy,
      });
      final current = _project(updated, note: '用户拒绝了任务');
      _emitTaskUpdated(current, event: event);
      _notifyTerminal(current, event);
      return current;
    }

    final picked = _pickTransport(task.ownerTerminalId);
    if (picked == null) {
      final failed = store.updateTask(
        task.id,
        status: 'failed',
        error: '分身未连接主终端',
        progress: '',
      )!;
      final event = store.appendEvent(task.id, 'status', <String, dynamic>{
        'status': 'failed',
        'error': '分身未连接主终端',
      });
      final current = _project(failed, note: '分身未连接主终端');
      _emitTaskUpdated(current, event: event);
      _notifyTerminal(current, event);
      return current;
    }

    final isWrite =
        isWriteOverride ??
        store.botWriteCapabilities(task.botId).contains(task.actionId);
    final ttlMs = HubTaskPolicy.taskTtlMs(
      actionId: task.actionId,
      isWrite: isWrite,
    );
    final now = _nowMs();
    final updated = store.updateTask(
      task.id,
      status: 'dispatched',
      approval: 'user',
      progress: '已派发',
      transport: picked,
      expiresAtMs: now + ttlMs,
    )!;
    return _sendDispatchedTask(
      updated,
      extraEvent: <String, dynamic>{
        if (resolvedBy.isNotEmpty) 'approvedBy': resolvedBy,
      },
    );
  }

  Future<HubTask> _sendDispatchedTask(
    HubTask task, {
    Map<String, dynamic> extraEvent = const <String, dynamic>{},
  }) async {
    final transport = task.transport == transportNone
        ? transportLan
        : task.transport;
    final dispatchedEvent = store.appendEvent(task.id, 'dispatched', {
      'transport': transport,
      'approval': task.approval,
      ...extraEvent,
    });
    final current = _project(
      store.getTask(task.id)!,
      note: task.progress.isEmpty ? '已派发' : task.progress,
    );
    _emitTaskUpdated(current, event: dispatchedEvent);

    final port = _linkPort;
    final sent =
        port != null &&
        await port.sendFrame(
          current.ownerTerminalId,
          transport,
          botTaskFrame(current),
        );
    if (sent) {
      return current;
    }
    final failed = store.updateTask(
      current.id,
      status: 'failed',
      error: '分身未连接主终端',
      progress: '',
      transport: transportNone,
    )!;
    final failedEvent = store.appendEvent(
      current.id,
      'status',
      <String, dynamic>{'status': 'failed', 'error': '分身未连接主终端'},
    );
    final projected = _project(failed, note: '分身未连接主终端');
    _emitTaskUpdated(projected, event: failedEvent);
    _notifyTerminal(projected, failedEvent);
    return projected;
  }

  String? _pickTransport(String peerId) {
    if (peerId.trim().isEmpty) {
      return null;
    }
    final port = _linkPort;
    if (port == null) {
      return null;
    }
    final transport = port.pickTransport(peerId)?.trim();
    if (transport == null || transport.isEmpty || transport == transportNone) {
      return null;
    }
    return transport;
  }

  // ---- 入站执行帧 ----

  /// 处理分身 Link 上报的任务帧；返回是否被识别并应用。
  bool handleIncomingFrame(String peerId, Map<String, dynamic> frame) {
    final type = frame['type'];
    final rawTaskId = frame['taskId'];
    final taskId = rawTaskId is String ? rawTaskId.trim() : '';
    if (type == 'bot_confirm_request') {
      _handleConfirmRequest(peerId, frame);
      return true;
    }
    if (taskId.isEmpty) {
      return false;
    }
    final task = store.getTask(taskId);
    if (task == null) {
      return false;
    }
    if (task.ownerTerminalId.isNotEmpty && task.ownerTerminalId != peerId) {
      return false;
    }
    switch (type) {
      case 'bot_task_accepted':
        if (task.isTerminal || task.status == 'pending_approval') {
          return false;
        }
        final updated = store.updateTask(task.id, status: 'running')!;
        final event = store.appendEvent(task.id, 'accepted', <String, dynamic>{
          if (frame['clientTaskId'] is String)
            'clientTaskId': frame['clientTaskId'],
        });
        final projected = _project(updated, note: '设备已接收');
        _emitTaskUpdated(projected, event: event);
        return true;
      case 'bot_task_status':
        return _handleTaskStatus(task, frame);
      case 'bot_task_progress':
        return _handleTaskProgress(task, frame);
      case 'bot_task_result':
        return _handleTaskResult(task, frame);
      default:
        return false;
    }
  }

  bool _handleTaskStatus(HubTask task, Map<String, dynamic> frame) {
    if (task.isTerminal || task.status == 'pending_approval') {
      return false;
    }
    final rawStatus = frame['status'];
    if (rawStatus is! String || rawStatus.isEmpty) {
      return false;
    }
    final note = _trimText(frame['note'], 500);
    if (rawStatus == 'accepted' ||
        rawStatus == 'progress' ||
        rawStatus == 'waiting_input' ||
        rawStatus == 'waiting_approval') {
      _applyFrameExtras(task, frame);
      final waiting =
          rawStatus == 'waiting_input' || rawStatus == 'waiting_approval';
      final resumeRunning = !waiting && _isWaitingStatus(task.status)
          ? 'running'
          : null;
      final updated = store.updateTask(
        task.id,
        status: waiting ? rawStatus : resumeRunning,
        progress: note.isEmpty
            ? (rawStatus == 'accepted' ? '设备已接收' : task.progress)
            : note,
      )!;
      final event = store.appendEvent(task.id, 'status', <String, dynamic>{
        'status': rawStatus,
        if (note.isNotEmpty) 'note': note,
        if (frame['phase'] is String) 'phase': frame['phase'],
        if (frame['seq'] is num) 'seq': (frame['seq'] as num).toInt(),
      });
      final projected = _project(
        updated,
        note: updated.progress,
        phase: frame['phase'] is String ? frame['phase'] as String : null,
      );
      _emitTaskUpdated(projected, event: event);
      return true;
    }
    if (rawStatus == 'success') {
      // 协议约定：成功终态只能由 bot_task_result 表达，status(success) 忽略。
      return false;
    }
    final status = switch (rawStatus) {
      'running' => 'running',
      'failed' => 'failed',
      'timeout' => 'timeout',
      'canceled' => 'canceled',
      'expired' => 'expired',
      'rejected' => 'rejected',
      _ => '',
    };
    if (status.isEmpty) {
      return false;
    }
    final terminal = HubTask.terminalStatuses.contains(status);
    final updated = store.updateTask(
      task.id,
      status: status,
      progress: note.isEmpty ? task.progress : note,
      error: terminal
          ? (note.isEmpty
                ? (status == 'timeout'
                      ? '执行超时'
                      : status == 'canceled'
                      ? '已取消'
                      : '执行失败')
                : note)
          : null,
    )!;
    if (terminal) {
      _closeTaskInteractions(
        updated,
        status == 'canceled'
            ? 'canceled'
            : (status == 'timeout' || status == 'expired')
            ? 'expired'
            : 'canceled',
      );
    }
    final event = store.appendEvent(task.id, 'status', <String, dynamic>{
      'status': status,
      if (note.isNotEmpty) 'note': note,
      if (frame['phase'] is String) 'phase': frame['phase'],
      if (frame['seq'] is num) 'seq': (frame['seq'] as num).toInt(),
    });
    final projected = _project(
      updated,
      note: terminal ? updated.error : updated.progress,
      phase: frame['phase'] is String ? frame['phase'] as String : null,
    );
    _emitTaskUpdated(projected, event: event);
    if (terminal) {
      _notifyTerminal(projected, event);
    }
    return true;
  }

  bool _handleTaskProgress(HubTask task, Map<String, dynamic> frame) {
    if (task.isTerminal || task.status == 'pending_approval') {
      return false;
    }
    _applyFrameExtras(task, frame);
    final note = _trimText(frame['note'] ?? frame['text'], 500);
    final updated = store.updateTask(
      task.id,
      progress: note.isEmpty ? task.progress : note,
      status: task.status == 'dispatched' || _isWaitingStatus(task.status)
          ? 'running'
          : null,
    )!;
    final event = store.appendEvent(task.id, 'progress', <String, dynamic>{
      if (note.isNotEmpty) 'note': note,
      if (frame['phase'] is String) 'phase': frame['phase'],
      if (frame['seq'] is num) 'seq': (frame['seq'] as num).toInt(),
    });
    final projected = _project(
      updated,
      note: updated.progress,
      phase: frame['phase'] is String ? frame['phase'] as String : null,
    );
    _emitTaskUpdated(projected, event: event);
    return true;
  }

  bool _handleTaskResult(HubTask task, Map<String, dynamic> frame) {
    if (task.isTerminal) {
      return false;
    }
    final rawStatus = frame['status'];
    final status = switch (rawStatus) {
      'success' || '' || null => 'success',
      'failed' ||
      'timeout' ||
      'canceled' ||
      'expired' ||
      'rejected' => rawStatus as String,
      _ => '',
    };
    if (status.isEmpty) {
      return false;
    }
    final error = _trimText(frame['error'], 500);
    final preview = _trimText(frame['preview'] ?? frame['fullText'], 2000);
    final sessionId = _trimText(
      frame['sessionId'] ?? frame['appSessionId'],
      200,
    );
    final updated = store.updateTask(
      task.id,
      status: status,
      progress: status == 'success' ? '已完成' : '失败',
      error: status == 'success'
          ? (error.isEmpty ? null : error)
          : (error.isEmpty ? '执行失败' : error),
      appSessionId: sessionId.isEmpty ? null : sessionId,
    )!;
    _closeTaskInteractions(
      updated,
      status == 'timeout' || status == 'expired' ? 'expired' : 'canceled',
    );
    final event = store.appendEvent(task.id, 'result', <String, dynamic>{
      'status': status,
      'preview': preview,
      if (error.isNotEmpty) 'error': error,
      if (frame['fullText'] is String) 'fullText': frame['fullText'],
      if (sessionId.isNotEmpty) 'sessionId': sessionId,
    });
    final projected = _project(
      updated,
      note: status == 'success'
          ? (preview.isEmpty ? '执行完成' : preview)
          : (updated.error ?? '执行失败'),
    );
    _emitTaskUpdated(projected, event: event);
    _emit('task.result', <String, dynamic>{
      'task': projected.toJson(),
      'status': status,
      'preview': preview,
      'error': error,
      if (sessionId.isNotEmpty) 'sessionId': sessionId,
    });
    _notifyTerminal(projected, event);
    return true;
  }

  void _handleConfirmRequest(String peerId, Map<String, dynamic> frame) {
    final rawId = frame['confirmId'] ?? frame['id'];
    final confirmId = rawId is String ? rawId.trim() : '';
    final botId = frame['botId'] is String
        ? (frame['botId'] as String).trim()
        : '';
    if (confirmId.isEmpty || botId.isEmpty) {
      return;
    }
    final taskId = frame['taskId'] is String
        ? (frame['taskId'] as String).trim()
        : '';
    final task = taskId.isEmpty ? null : store.getTask(taskId);
    if (task != null &&
        task.ownerTerminalId.isNotEmpty &&
        task.ownerTerminalId != peerId) {
      return;
    }
    final confirmation = store.createConfirmation(
      botId: botId,
      taskId: taskId,
      confirmId: confirmId,
      actionLabel: _trimText(frame['actionLabel'], 120),
      target: _trimText(frame['target'], 300),
      requester: _trimText(frame['requesterId'] ?? frame['requester'], 120),
    );
    if (task != null) {
      store.appendEvent(task.id, 'confirm', <String, dynamic>{
        'confirmId': confirmId,
        'status': confirmation.status,
      });
    }
    _projectConfirmation(confirmation);
    _emit('confirm.requested', <String, dynamic>{
      'confirmation': confirmation.toJson(),
    });
  }

  // ---- 确认响应 / 取消 / 超时 / 重连 ----

  /// 响应执行端写确认：只生效一次，结果回执行端。
  Future<HubConfirmation?> resolveConfirmation({
    required String botId,
    required String confirmId,
    required bool approved,
    String resolvedBy = '',
  }) async {
    final existing = store.getConfirmation(botId: botId, confirmId: confirmId);
    if (existing == null) {
      return null;
    }
    final status = approved ? 'approved' : 'denied';
    final applied = store.resolveConfirmation(
      botId: botId,
      confirmId: confirmId,
      status: status,
      resolvedBy: resolvedBy,
    );
    final current = store.getConfirmation(botId: botId, confirmId: confirmId)!;
    if (!applied) {
      return current;
    }
    final task = existing.taskId.isEmpty
        ? null
        : store.getTask(existing.taskId);
    if (task != null) {
      final event = store.appendEvent(task.id, 'confirm', <String, dynamic>{
        'confirmId': confirmId,
        'status': status,
        if (resolvedBy.isNotEmpty) 'by': resolvedBy,
      });
      _emitTaskUpdated(task, event: event);
    }
    _projectConfirmation(current);
    _emit('confirm.resolved', <String, dynamic>{
      'confirmation': current.toJson(),
    });
    final port = _linkPort;
    if (task != null &&
        port != null &&
        task.transport != transportNone &&
        task.ownerTerminalId.isNotEmpty) {
      await port.sendFrame(
        task.ownerTerminalId,
        task.transport,
        <String, dynamic>{
          'type': 'bot_confirm_result',
          'id': confirmId,
          'confirmId': confirmId,
          'botId': botId,
          'taskId': task.id,
          'approved': approved,
          if (resolvedBy.isNotEmpty) 'resolvedBy': resolvedBy,
        },
      );
    }
    return current;
  }

  /// 取消未终态任务并通知执行端。
  Future<HubTask?> cancelTask(String taskId, {String byId = ''}) async {
    final task = store.getTask(taskId);
    if (task == null || task.isTerminal) {
      return task;
    }
    final updated = store.updateTask(
      task.id,
      status: 'canceled',
      error: '已取消',
      progress: '已取消',
    )!;
    final event = store.appendEvent(task.id, 'cancel', <String, dynamic>{
      'by': byId,
    });
    _closeTaskInteractions(updated, 'canceled');
    final projected = _project(updated, note: '已取消');
    _emitTaskUpdated(projected, event: event);
    _notifyTerminal(projected, event);
    final port = _linkPort;
    if (port != null &&
        task.transport != transportNone &&
        task.ownerTerminalId.isNotEmpty) {
      await port.sendFrame(
        task.ownerTerminalId,
        task.transport,
        <String, dynamic>{'type': 'bot_task_cancel', 'taskId': task.id},
      );
    }
    return projected;
  }

  /// 把未终态任务收敛为超时（多步 run 过期扫描等场景复用同一收口）。
  HubTask? expireTask(
    String taskId, {
    String status = 'timeout',
    String error = '任务超时',
    String progress = '执行超时',
  }) {
    final task = store.getTask(taskId);
    if (task == null || task.isTerminal) {
      return task;
    }
    final updated = store.updateTask(
      task.id,
      status: status,
      error: error,
      progress: progress,
    )!;
    final event = store.appendEvent(task.id, 'timeout', <String, dynamic>{
      'status': status,
      'error': error,
    });
    _closeTaskInteractions(updated, 'expired');
    final projected = _project(updated, note: error);
    _emitTaskUpdated(projected, event: event);
    _notifyTerminal(projected, event);
    return projected;
  }

  /// 定时扫描：待处理/待审批/等待输入/等待审批任务因过期收敛
  /// （待审批 → expired，其余 → timeout）；已派发/执行中的任务不因过期被掐断。
  /// 过期确认卡与交互卡收敛、待投递补偿照常。
  HubTaskSweepResult sweepExpired() {
    final now = _nowMs();
    var timedOutTasks = 0;
    for (final task in store.listActiveTasks()) {
      if (task.status != 'pending' &&
          task.status != 'pending_approval' &&
          !_isWaitingStatus(task.status)) {
        continue;
      }
      final expiresAt = task.expiresAtMs;
      if (expiresAt == null || expiresAt > now) {
        continue;
      }
      final approvalPending = task.status == 'pending_approval';
      expireTask(
        task.id,
        status: approvalPending ? 'expired' : 'timeout',
        error: approvalPending ? '确认超时' : '任务超时',
        progress: approvalPending ? '确认超时' : '执行超时',
      );
      timedOutTasks++;
    }
    final pendingConfirmations = store.listPendingConfirmations();
    final expiredConfirmations = store.expirePendingConfirmations(
      ttlMs: HubTaskPolicy.confirmTtl.inMilliseconds,
    );
    if (expiredConfirmations > 0) {
      for (final pending in pendingConfirmations) {
        final current = store.getConfirmation(
          botId: pending.botId,
          confirmId: pending.confirmId,
        );
        if (current != null &&
            current.status == 'expired' &&
            pending.status == 'pending') {
          _projectConfirmation(current);
        }
      }
    }
    _expirePendingInteractions(now);
    if (_linkPort != null) {
      // 定时扫描同时补偿重发执行端离线的待投递交互回答。
      unawaited(flushPendingTaskInputs());
    }
    return HubTaskSweepResult(
      timedOutTasks: timedOutTasks,
      expiredConfirmations: expiredConfirmations,
    );
  }

  void _expirePendingInteractions(int nowMs) {
    final expired = store.expirePendingTaskInteractions(nowMs: nowMs);
    for (final item in expired) {
      final taskId = item['taskId'] ?? '';
      final interactionId = item['interactionId'] ?? '';
      if (taskId.isEmpty || interactionId.isEmpty) {
        continue;
      }
      final task = store.getTask(taskId);
      final updated = store.getTaskInteraction(taskId, interactionId);
      if (task == null || updated == null) {
        continue;
      }
      _projector?.updateInteractionMessage(
        task,
        '${updated['messageId'] ?? ''}',
        updated,
      );
      final event = store.appendEvent(taskId, 'interaction', <String, dynamic>{
        'interactionId': interactionId,
        'status': 'expired',
      });
      _emitTaskUpdated(task, event: event);
      final port = _linkPort;
      final peerId = task.ownerTerminalId.trim();
      if (port != null && peerId.isNotEmpty) {
        final transport = port.pickTransport(peerId)?.trim();
        if (transport != null &&
            transport.isNotEmpty &&
            transport != transportNone) {
          unawaited(
            _sendInteractionExpired(
              port,
              peerId,
              transport,
              taskId,
              interactionId,
            ),
          );
        }
      }
    }
  }

  Future<void> _sendInteractionExpired(
    HubTaskLinkPort port,
    String peerId,
    String transport,
    String taskId,
    String interactionId,
  ) async {
    try {
      await port.sendFrame(peerId, transport, <String, dynamic>{
        'type': 'bot_task_interaction_expired',
        'taskId': taskId,
        'interactionId': interactionId,
      });
    } on Object {
      // 执行端离线/发送失败静默，不阻塞定时扫描。
    }
  }

  static bool _isWaitingStatus(String status) =>
      status == 'waiting_input' || status == 'waiting_approval';

  void _applyFrameExtras(HubTask task, Map<String, dynamic> frame) {
    final rawEvent = frame['event'];
    if (rawEvent is Map) {
      final event = Map<String, dynamic>.from(rawEvent);
      if (event['seq'] is num) {
        final seq = (event['seq'] as num).toInt();
        final last =
            _lastRunEventSeqs[task.id] ?? _latestStoredRunEventSeq(task.id);
        if (seq > last) {
          _lastRunEventSeqs[task.id] = seq;
          store.appendEvent(task.id, 'run_event', event);
        }
      }
    }
    final rawInteraction = frame['interaction'];
    if (rawInteraction is Map) {
      final interaction = Map<String, dynamic>.from(rawInteraction);
      final id = '${interaction['interactionId'] ?? ''}'.trim();
      if (id.isNotEmpty) {
        final existing = store.getTaskInteraction(task.id, id);
        if (existing == null) {
          final messageId = 'int_$id';
          final stored = store.createTaskInteraction(
            taskId: task.id,
            interaction: interaction,
            messageId: messageId,
          );
          _projector?.upsertInteraction(task, stored, messageId: messageId);
          store.appendEvent(task.id, 'interaction', <String, dynamic>{
            'interactionId': id,
            'status': 'pending',
          });
        }
      }
    }
    final rawArtifact = frame['artifact'];
    if (rawArtifact is Map) {
      final artifact = Map<String, dynamic>.from(rawArtifact);
      if (store.addTaskArtifact(task.id, artifact)) {
        store.appendEvent(task.id, 'artifact', artifact);
      }
    }
  }

  int _latestStoredRunEventSeq(String taskId) {
    var maxSeq = 0;
    for (final item in store.listLatestEvents(taskId, limit: 500)) {
      if (item.kind != 'run_event') {
        continue;
      }
      final seq = item.payload['seq'];
      if (seq is num && seq.toInt() > maxSeq) {
        maxSeq = seq.toInt();
      }
    }
    return maxSeq;
  }

  void _closeTaskInteractions(HubTask task, String status) {
    final pending = store.listTaskInteractions(task.id, status: 'pending');
    for (final item in pending) {
      final id = '${item['interactionId'] ?? ''}'.trim();
      if (id.isEmpty) {
        continue;
      }
      final applied = store.resolveTaskInteraction(
        taskId: task.id,
        interactionId: id,
        status: status,
      );
      if (!applied) {
        continue;
      }
      final updated = store.getTaskInteraction(task.id, id);
      if (updated != null) {
        _projector?.updateInteractionMessage(
          task,
          '${updated['messageId'] ?? ''}',
          updated,
        );
      }
    }
  }

  /// 回答交互卡（P6 Hub 路径）：先答者生效、幂等，转发给执行端。
  Future<Map<String, dynamic>?> resolveInteraction({
    required String taskId,
    required String interactionId,
    required String answer,
    String resolvedBy = '',
  }) async {
    final task = store.getTask(taskId);
    if (task == null) {
      throw HubTaskException('not_found', '任务不存在：$taskId');
    }
    final row = store.getTaskInteraction(taskId, interactionId);
    if (row == null) {
      throw HubTaskException('not_found', '交互不存在：$interactionId');
    }
    if (row['status'] != 'pending') {
      return row;
    }
    if (task.isTerminal) {
      // 终态任务上的回答不生效：保持当前交互记录不变（幂等）。
      return row;
    }
    if (answer.trim().isEmpty) {
      throw const HubTaskException('invalid_args', '缺少 answer');
    }
    final kind = row['kind'];
    if (kind != 'permission' && row['allowFreeText'] != true) {
      final options = row['options'];
      if (options is List && options.isNotEmpty) {
        final ids = <String>[];
        for (final option in options) {
          if (option is Map) {
            final rawId = option['id'];
            if (rawId is String && rawId.trim().isNotEmpty) {
              ids.add(rawId.trim());
            }
          } else if (option is String && option.trim().isNotEmpty) {
            ids.add(option.trim());
          }
        }
        if (ids.isNotEmpty && !ids.contains(answer.trim())) {
          throw const HubTaskException('invalid_args', '回答不在交互选项中');
        }
      }
    }
    final now = _nowMs();
    final expiresAt = row['expiresAt'] is int ? row['expiresAt'] as int : 0;
    final String status;
    if (expiresAt > 0 && now > expiresAt) {
      status = 'expired';
    } else {
      final lowered = answer.toLowerCase();
      final rejected =
          row['kind'] == 'permission' &&
          (lowered == 'deny' ||
              lowered == 'reject' ||
              lowered == 'rejected' ||
              lowered == 'false');
      status = rejected ? 'rejected' : 'answered';
    }
    store.resolveTaskInteraction(
      taskId: taskId,
      interactionId: interactionId,
      status: status,
      answer: answer,
      answeredBy: resolvedBy,
    );
    final updated = store.getTaskInteraction(taskId, interactionId)!;
    _projector?.updateInteractionMessage(
      task,
      '${updated['messageId'] ?? ''}',
      updated,
    );
    final event = store.appendEvent(taskId, 'interaction', <String, dynamic>{
      'interactionId': interactionId,
      'status': status,
      if (answer.isNotEmpty) 'answer': answer,
      if (resolvedBy.isNotEmpty) 'by': resolvedBy,
    });
    final deliverable =
        (status == 'answered' || status == 'rejected') &&
        !task.isTerminal &&
        task.ownerTerminalId.trim().isNotEmpty;
    if (deliverable) {
      final delivery = store.createTaskInputDelivery(
        taskId: taskId,
        interactionId: interactionId,
        peerId: task.ownerTerminalId.trim(),
        answer: answer,
        answeredBy: resolvedBy,
      );
      store.appendEvent(taskId, 'interaction_delivery', <String, dynamic>{
        'interactionId': interactionId,
        'peerId': delivery.peerId,
        'answer': answer,
        'status': 'pending',
      });
      await _deliverTaskInput(delivery);
    }
    var currentTask = task;
    if (deliverable && _isWaitingStatus(task.status)) {
      currentTask = store.updateTask(task.id, status: 'running') ?? task;
    }
    _emitTaskUpdated(currentTask, event: event);
    return updated;
  }

  /// 把一条待投递交互回答经目标 peer 当前可用链路发出；发送失败/离线保持
  /// `pending`，发送成功幂等标记 `delivered`。
  Future<bool> _deliverTaskInput(HubTaskInputDelivery delivery) async {
    final key = '${delivery.taskId}|${delivery.interactionId}';
    if (_inFlightTaskInputs.contains(key)) {
      return false;
    }
    _inFlightTaskInputs.add(key);
    try {
      final current = store.getTaskInputDelivery(
        delivery.taskId,
        delivery.interactionId,
      );
      if (current == null || current.status != 'pending') {
        return false;
      }
      final task = store.getTask(delivery.taskId);
      if (task == null || task.isTerminal) {
        final canceled = store.cancelPendingTaskInputDeliveries(
          delivery.taskId,
        );
        for (final item in canceled) {
          store.appendEvent(
            task?.id ?? delivery.taskId,
            'interaction_delivery',
            <String, dynamic>{
              'interactionId': item.interactionId,
              'peerId': item.peerId,
              'answer': item.answer,
              'status': 'canceled',
            },
          );
        }
        return false;
      }
      final peerId = current.peerId.trim().isEmpty
          ? task.ownerTerminalId.trim()
          : current.peerId.trim();
      if (peerId.isEmpty) {
        return false;
      }
      final port = _linkPort;
      if (port == null) {
        return false;
      }
      final transport = port.pickTransport(peerId)?.trim();
      if (transport == null ||
          transport.isEmpty ||
          transport == transportNone) {
        return false;
      }
      if (!store.recordTaskInputDeliveryAttempt(
        delivery.taskId,
        delivery.interactionId,
      )) {
        return false;
      }
      final sent = await port.sendFrame(peerId, transport, <String, dynamic>{
        'type': 'bot_task_input',
        'taskId': delivery.taskId,
        'interactionId': delivery.interactionId,
        'answer': current.answer,
        if (current.answeredBy.isNotEmpty) 'byId': current.answeredBy,
      });
      if (!sent) {
        return false;
      }
      final marked = store.markTaskInputDelivered(
        delivery.taskId,
        delivery.interactionId,
      );
      if (!marked) {
        return false;
      }
      store.appendEvent(
        delivery.taskId,
        'interaction_delivery',
        <String, dynamic>{
          'interactionId': delivery.interactionId,
          'peerId': peerId,
          'answer': current.answer,
          'status': 'delivered',
        },
      );
      return true;
    } finally {
      _inFlightTaskInputs.remove(key);
    }
  }

  /// 补偿投递待发送的交互回答（peer 重连 / `link.changed` / 定时扫描调用）。
  ///
  /// 只发送 `pending` 记录；任务已终态则清理并不再重发；已投递记录不重复发送。
  Future<int> flushPendingTaskInputs({String peerId = ''}) async {
    final pending = store.listPendingTaskInputDeliveries(peerId: peerId);
    var delivered = 0;
    for (final item in pending) {
      final task = store.getTask(item.taskId);
      if (task == null || task.isTerminal) {
        final canceled = store.cancelPendingTaskInputDeliveries(item.taskId);
        for (final entry in canceled) {
          store.appendEvent(
            entry.taskId,
            'interaction_delivery',
            <String, dynamic>{
              'interactionId': entry.interactionId,
              'peerId': entry.peerId,
              'answer': entry.answer,
              'status': 'canceled',
            },
          );
        }
        continue;
      }
      if (await _deliverTaskInput(item)) {
        delivered++;
      }
    }
    return delivered;
  }

  /// Peer 重连后按同 `taskId` 重发已派发未终态任务，不新建任务、不重复审批。
  Future<int> redispatchPeer(String peerId) async {
    final port = _linkPort;
    final picked = _pickTransport(peerId);
    if (port == null || picked == null) {
      return 0;
    }
    var sentCount = 0;
    for (final task in store.listActiveTasks()) {
      if (task.ownerTerminalId != peerId) {
        continue;
      }
      if (task.status != 'dispatched' && task.status != 'running') {
        continue;
      }
      final sent = await port.sendFrame(peerId, picked, botTaskFrame(task));
      if (!sent) {
        continue;
      }
      final updated = store.updateTask(task.id, transport: picked)!;
      final event = store.appendEvent(task.id, 'dispatched', <String, dynamic>{
        'transport': picked,
        'redispatch': true,
      });
      _emitTaskUpdated(updated, event: event);
      sentCount++;
    }
    // peer 重连后同时补偿该执行端未发出的交互回答。
    await flushPendingTaskInputs(peerId: peerId);
    return sentCount;
  }

  /// `bot_task` 帧形状（与执行端 AgentTask.tryParse 对齐）。
  static Map<String, dynamic> botTaskFrame(HubTask task) {
    return <String, dynamic>{
      'type': 'bot_task',
      'taskId': task.id,
      'botId': task.botId,
      'actionId': task.actionId,
      'instruction': task.instruction,
      'requesterId': task.requesterId,
      'triggerMessageId': task.triggerMessageId,
      if (task.topicId.isNotEmpty) 'topicId': task.topicId,
      if (task.projectId.isNotEmpty) 'projectId': task.projectId,
      if (task.scopeType.isNotEmpty) 'scopeType': task.scopeType,
      if (task.scopeId.isNotEmpty) 'scopeId': task.scopeId,
      if (task.appSessionId.isNotEmpty) 'sessionId': task.appSessionId,
      if (task.appId.isNotEmpty) 'appId': task.appId,
      'args': task.args,
      if (task.attachments.isNotEmpty) 'attachments': task.attachments,
      if (task.script.isNotEmpty) 'script': task.script,
      if (task.context.isNotEmpty) 'context': task.context,
      if (task.approval.isNotEmpty) 'approval': task.approval,
    };
  }

  static String _trimText(Object? raw, int maxLength) {
    if (raw is! String) {
      return '';
    }
    final value = raw.trim();
    if (value.length <= maxLength) {
      return value;
    }
    return value.substring(0, maxLength);
  }
}

class HubTaskSweepResult {
  const HubTaskSweepResult({
    required this.timedOutTasks,
    required this.expiredConfirmations,
  });

  final int timedOutTasks;
  final int expiredConfirmations;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'timedOutTasks': timedOutTasks,
    'expiredConfirmations': expiredConfirmations,
  };
}
