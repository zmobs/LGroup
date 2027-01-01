import '../room/hub_room.dart';
import '../room/hub_run_store.dart';
import 'hub_task_policy.dart';
import 'hub_task_store.dart';

/// 把任务状态投影成聊天消息（进度卡/确认卡）的接缝：引擎只管状态机与事件，
/// 消息落库/广播由实现方负责（Hub daemon 用 [HubRoomTaskProjector]）。
abstract interface class HubTaskProgressProjector {
  HubMessage? project(HubTask task, {String? note, String? phase});

  /// 把执行端写确认落成本地确认卡消息（同 id 幂等更新）。
  HubMessage? projectConfirmation(HubConfirmation confirmation);

  /// 落一条交互卡消息（同 id 幂等）。
  HubMessage? upsertInteraction(
    HubTask task,
    Map<String, dynamic> interaction, {
    required String messageId,
  });

  /// 更新已有交互卡消息的状态/回答。
  HubMessage? updateInteractionMessage(
    HubTask task,
    String messageId,
    Map<String, dynamic> interaction,
  );
}

/// 把多步 run / step 状态投影成一张进度卡消息的接缝。
abstract interface class HubRunProgressProjector {
  HubMessage? projectRun(
    HubRun run,
    List<HubRunStep> steps, {
    String? note,
    String? phase,
  });
}

/// 把 [HubTask] 投影成 `prog_<taskId>` 进度卡消息：同任务始终更新同一行
/// （`message.updated`），终态后保留卡片，重启/重连可从历史恢复。
///
/// 文案与线协议对齐旧服务端 `buildTaskProgressMessage`，桌面 Hub 客户端可直接
/// 复用现有 `ChatProgressBody` 渲染。
class HubRoomTaskProjector
    implements HubTaskProgressProjector, HubRunProgressProjector {
  HubRoomTaskProjector({required this.room, this.botNameResolver, this.store});

  final HubRoom room;
  final String Function(String botId)? botNameResolver;

  /// 可选：读取运行事件/产物，随进度卡一起投影给客户端。
  final HubTaskStore? store;

  static const Map<String, String> _statusLabels = <String, String>{
    'success': '执行完成',
    'failed': '执行失败',
    'timeout': '执行超时',
    'canceled': '已取消',
    'expired': '已过期',
    'rejected': '已拒绝',
    'running': '执行中',
  };

  /// 确认卡消息稳定 ID：按 `(botId, confirmId)` 唯一。
  static String confirmationMessageId(String botId, String confirmId) =>
      'cf_${botId}_$confirmId';

  /// run 进度卡消息稳定 ID：优先用 `runs.card_message_id`，否则 `prog_run_<runId>`。
  static String runMessageId(HubRun run) => run.cardMessageId.trim().isEmpty
      ? 'prog_run_${run.runId}'
      : run.cardMessageId.trim();

  @override
  HubMessage? project(HubTask task, {String? note, String? phase}) {
    final botId = task.botId.trim();
    if (botId.isEmpty) {
      return null;
    }
    final resolvedName = (botNameResolver?.call(botId) ?? '').trim();
    final botName = resolvedName.isEmpty ? '机器人' : resolvedName;
    final action = task.actionId.trim();
    final label = action.isEmpty ? botName : '$botName · $action';
    final status = task.isTerminal ? task.status : 'running';
    final statusLabel = _statusLabels[status] ?? '执行中';
    final rawNote =
        note ??
        (task.error?.trim().isNotEmpty == true
            ? task.error!
            : task.isTerminal
            ? statusLabel
            : task.progress);
    final effectiveNote = _trimText(rawNote, 500);
    final effectivePhase = _trimText(phase, 80);
    final text = _trimText(
      '$label：$statusLabel${effectiveNote.isEmpty ? '' : ' · $effectiveNote'}',
      8000,
    );
    final rawApp = task.args['app'];
    final app = rawApp is String ? rawApp.trim() : '';
    final events = <Map<String, dynamic>>[];
    final artifacts = <Map<String, dynamic>>[];
    final taskStore = store;
    if (taskStore != null) {
      for (final event in taskStore.listLatestEvents(task.id, limit: 500)) {
        if (event.kind == 'run_event' && event.payload['seq'] is num) {
          events.add(Map<String, dynamic>.from(event.payload));
        }
      }
      if (events.length > 50) {
        events.removeRange(0, events.length - 50);
      }
      artifacts.addAll(taskStore.listTaskArtifacts(task.id));
    }
    final progress = <String, dynamic>{
      'taskId': task.id,
      'botId': botId,
      'actionId': task.actionId,
      'label': label,
      'status': status,
      'note': effectiveNote,
      if (app.isNotEmpty) 'app': app,
      if (effectivePhase.isNotEmpty) 'phase': effectivePhase,
      if (events.isNotEmpty) 'events': events,
      if (artifacts.isNotEmpty) 'artifacts': artifacts,
      'at': task.updatedAtMs,
      'text': text,
    };
    final trigger = task.triggerMessageId.trim().isEmpty
        ? null
        : room.getMessage(task.triggerMessageId.trim());
    final topicId = trigger?.topicId.isNotEmpty == true
        ? trigger!.topicId
        : task.topicId;
    final messageRoom = trigger?.room ?? _roomForTopic(topicId);
    final messageId = 'prog_${task.id}';
    final existing = room.getMessage(messageId);
    if (existing == null) {
      return room.appendMessage(
        id: messageId,
        room: messageRoom,
        topicId: topicId,
        senderId: botId,
        senderName: botName,
        kind: 'bot',
        text: text,
        progress: progress,
        meta: <String, dynamic>{'isBot': true, 'taskId': task.id},
      );
    }
    return room.updateMessage(
      messageId,
      text: text,
      progress: progress,
      meta:
          existing.meta ?? <String, dynamic>{'isBot': true, 'taskId': task.id},
    );
  }

  String _roomForTopic(String topicId) {
    final topic = topicId.trim().isEmpty ? null : room.getTopic(topicId);
    final name = topic?.room.trim() ?? '';
    return name.isEmpty ? 'lobby' : name;
  }

  @override
  HubMessage? projectConfirmation(HubConfirmation confirmation) {
    final botId = confirmation.botId.trim();
    if (botId.isEmpty || confirmation.confirmId.trim().isEmpty) {
      return null;
    }
    final resolvedName = (botNameResolver?.call(botId) ?? '').trim();
    final botName = resolvedName.isEmpty ? '机器人' : resolvedName;
    final task = confirmation.taskId.trim().isEmpty
        ? null
        : store?.getTask(confirmation.taskId.trim());
    final trigger = task == null || task.triggerMessageId.trim().isEmpty
        ? null
        : room.getMessage(task.triggerMessageId.trim());
    final topicId = trigger?.topicId.isNotEmpty == true
        ? trigger!.topicId
        : (task?.topicId ?? '');
    final messageRoom = trigger?.room ?? _roomForTopic(topicId);
    final messageId = confirmationMessageId(botId, confirmation.confirmId);
    final status = switch (confirmation.status) {
      'approved' => 'approved',
      'denied' => 'rejected',
      'expired' => 'expired',
      _ => 'pending',
    };
    final label = confirmation.actionLabel.trim();
    final target = confirmation.target.trim();
    final statusLabel = switch (status) {
      'approved' => '已确认',
      'rejected' => '已拒绝',
      'expired' => '已过期',
      _ => '待确认',
    };
    final text = _trimText(
      '请求确认：${label.isEmpty ? '写操作' : label}'
      '${target.isEmpty ? '' : ' · $target'}（$statusLabel）',
      1000,
    );
    final confirmPayload = <String, dynamic>{
      'status': status,
      'actionLabel': label,
      'target': target,
      'requesterName': confirmation.requester,
      'responderName': confirmation.resolvedBy ?? '',
      'expiresAt':
          confirmation.createdAtMs + HubTaskPolicy.confirmTtl.inMilliseconds,
    };
    final meta = <String, dynamic>{
      'isBot': true,
      'botId': botId,
      'botName': botName,
      'confirm': confirmPayload,
      'confirmationId': confirmation.confirmId,
      if (task != null) 'taskId': task.id,
    };
    final existing = room.getMessage(messageId);
    if (existing != null) {
      return room.updateMessage(
        messageId,
        kind: 'confirm',
        text: text,
        meta: meta,
      );
    }
    return room.appendMessage(
      id: messageId,
      room: messageRoom,
      topicId: topicId,
      senderId: botId,
      senderName: botName,
      kind: 'confirm',
      text: text,
      meta: meta,
    );
  }

  @override
  HubMessage? projectRun(
    HubRun run,
    List<HubRunStep> steps, {
    String? note,
    String? phase,
  }) {
    final botId = run.botId.trim();
    if (botId.isEmpty) {
      return null;
    }
    final resolvedName = (botNameResolver?.call(botId) ?? '').trim();
    final botName = resolvedName.isEmpty ? '机器人' : resolvedName;
    final label = '$botName · 任务';
    final cardStatus = switch (run.status) {
      'succeeded' => 'success',
      'interrupted' => 'failed',
      _ => run.status,
    };
    final statusLabel = _statusLabels[cardStatus] ?? '执行中';
    HubRunStep? current;
    for (final step in steps) {
      if (step.status == 'running') {
        current = step;
        break;
      }
    }
    if (current == null && steps.isNotEmpty) {
      current = steps.last;
    }
    final rawNote =
        note ??
        (current == null
            ? (run.instruction.trim().isEmpty ? statusLabel : run.instruction)
            : (current.summary.trim().isEmpty
                  ? (current.actionId.trim().isEmpty
                        ? '步骤 ${current.seq}'
                        : '步骤 ${current.seq} · ${current.actionId}')
                  : current.summary));
    final effectiveNote = _trimText(rawNote, 500);
    final effectivePhase = _trimText(phase, 80);
    final text = _trimText(
      '$label：$statusLabel${effectiveNote.isEmpty ? '' : ' · $effectiveNote'}',
      8000,
    );
    final stepJson = <Map<String, dynamic>>[
      for (final step in steps) step.toJson(),
    ];
    final progress = <String, dynamic>{
      'runId': run.runId,
      if (current != null && current.taskId.trim().isNotEmpty)
        'taskId': current.taskId,
      if (current != null && current.actionId.trim().isNotEmpty)
        'actionId': current.actionId,
      'label': label,
      'status': cardStatus,
      'runStatus': run.status,
      'note': effectiveNote,
      if (effectivePhase.isNotEmpty) 'phase': effectivePhase,
      'steps': stepJson,
      'at': run.updatedAtMs,
      'text': text,
    };
    final trigger = run.triggerMessageId.trim().isEmpty
        ? null
        : room.getMessage(run.triggerMessageId.trim());
    final topicId = trigger?.topicId.isNotEmpty == true
        ? trigger!.topicId
        : run.topicId;
    final messageRoom = trigger?.room ?? _roomForTopic(topicId);
    final messageId = runMessageId(run);
    final meta = <String, dynamic>{
      'isBot': true,
      'runId': run.runId,
      'card': 'run_progress',
    };
    final existing = room.getMessage(messageId);
    if (existing == null) {
      return room.appendMessage(
        id: messageId,
        room: messageRoom,
        topicId: topicId,
        senderId: botId,
        senderName: botName,
        kind: 'bot',
        text: text,
        progress: progress,
        meta: meta,
      );
    }
    return room.updateMessage(
      messageId,
      kind: 'bot',
      text: text,
      progress: progress,
      meta: meta,
    );
  }

  @override
  HubMessage? upsertInteraction(
    HubTask task,
    Map<String, dynamic> interaction, {
    required String messageId,
  }) {
    final botId = task.botId.trim();
    if (botId.isEmpty || messageId.trim().isEmpty) {
      return null;
    }
    final resolvedName = (botNameResolver?.call(botId) ?? '').trim();
    final botName = resolvedName.isEmpty ? '机器人' : resolvedName;
    final trigger = task.triggerMessageId.trim().isEmpty
        ? null
        : room.getMessage(task.triggerMessageId.trim());
    final messageRoom = trigger?.room ?? 'lobby';
    final topicId = task.topicId.isNotEmpty
        ? task.topicId
        : (trigger?.topicId ?? '');
    final payload = <String, dynamic>{...interaction, 'taskId': task.id};
    final prompt = '${interaction['prompt'] ?? ''}'.trim();
    final interactionId = '${payload['interactionId'] ?? ''}'.trim();
    final meta = <String, dynamic>{
      'isBot': true,
      'botId': botId,
      'botName': botName,
      'taskId': task.id,
      if (interactionId.isNotEmpty) 'interactionId': interactionId,
      'interactionStatus': '${payload['status'] ?? 'pending'}',
    };
    final existing = room.getMessage(messageId);
    if (existing != null) {
      return room.updateMessage(
        messageId,
        kind: 'interaction',
        interaction: payload,
        text: prompt.isEmpty ? existing.text : prompt,
        meta: <String, dynamic>{...?existing.meta, ...meta},
      );
    }
    return room.appendMessage(
      id: messageId,
      room: messageRoom,
      topicId: topicId,
      senderId: botId,
      senderName: botName,
      kind: 'interaction',
      text: prompt,
      interaction: payload,
      meta: meta,
    );
  }

  @override
  HubMessage? updateInteractionMessage(
    HubTask task,
    String messageId,
    Map<String, dynamic> interaction,
  ) {
    if (messageId.trim().isEmpty) {
      return null;
    }
    final existing = room.getMessage(messageId);
    if (existing == null) {
      return null;
    }
    final payload = <String, dynamic>{...interaction, 'taskId': task.id};
    final interactionId = '${payload['interactionId'] ?? ''}'.trim();
    final meta = <String, dynamic>{
      ...?existing.meta,
      'isBot': true,
      if (task.botId.trim().isNotEmpty) 'botId': task.botId.trim(),
      'taskId': task.id,
      if (interactionId.isNotEmpty) 'interactionId': interactionId,
      'interactionStatus': '${payload['status'] ?? ''}',
    };
    return room.updateMessage(
      messageId,
      kind: 'interaction',
      interaction: payload,
      meta: meta,
    );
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
