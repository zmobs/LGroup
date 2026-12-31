import '../room/hub_room.dart';
import 'hub_task_store.dart';

/// 把任务状态投影成聊天消息（进度卡）的接缝：引擎只管状态机与事件，
/// 消息落库/广播由实现方负责（Hub daemon 用 [HubRoomTaskProjector]）。
abstract interface class HubTaskProgressProjector {
  HubMessage? project(HubTask task, {String? note, String? phase});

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

/// 把 [HubTask] 投影成 `prog_<taskId>` 进度卡消息：同任务始终更新同一行
/// （`message.updated`），终态后保留卡片，重启/重连可从历史恢复。
///
/// 文案与线协议对齐旧服务端 `buildTaskProgressMessage`，桌面 Hub 客户端可直接
/// 复用现有 `ChatProgressBody` 渲染。
class HubRoomTaskProjector implements HubTaskProgressProjector {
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
      for (final event in taskStore.listEvents(task.id, limit: 500)) {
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
    final messageRoom = trigger?.room ?? 'lobby';
    final topicId = trigger?.topicId ?? '';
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
    final existing = room.getMessage(messageId);
    if (existing != null) {
      return room.updateMessage(messageId, interaction: payload, text: prompt);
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
      meta: <String, dynamic>{'isBot': true, 'taskId': task.id},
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
    final payload = <String, dynamic>{...interaction, 'taskId': task.id};
    return room.updateMessage(messageId, interaction: payload);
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
