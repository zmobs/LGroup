import 'dart:convert';
import 'dart:math';

import 'package:sqlite3/sqlite3.dart';

import '../storage/hub_database.dart';

final Random _taskRandom = Random.secure();

String _randomToken(int bytes) {
  final buffer = StringBuffer();
  for (var i = 0; i < bytes; i++) {
    buffer.write(_taskRandom.nextInt(256).toRadixString(16).padLeft(2, '0'));
  }
  return buffer.toString();
}

Map<String, dynamic> _decodeMap(Object? raw) {
  if (raw is! String || raw.trim().isEmpty) {
    return <String, dynamic>{};
  }
  try {
    final decoded = jsonDecode(raw);
    if (decoded is Map) {
      return Map<String, dynamic>.from(decoded);
    }
  } on FormatException {
    // 坏数据按空参数处理，执行端会自己报「缺少参数」。
  }
  return <String, dynamic>{};
}

List<String> _decodeStringList(Object? raw) {
  if (raw is! String || raw.trim().isEmpty) {
    return <String>[];
  }
  try {
    final decoded = jsonDecode(raw);
    if (decoded is List) {
      return <String>[
        for (final item in decoded)
          if (item is String && item.isNotEmpty) item,
      ];
    }
  } on FormatException {
    // 同上。
  }
  return <String>[];
}

List<Map<String, dynamic>> _decodeMapList(Object? raw) {
  if (raw is! String || raw.trim().isEmpty) {
    return const <Map<String, dynamic>>[];
  }
  try {
    final decoded = jsonDecode(raw);
    if (decoded is List) {
      return <Map<String, dynamic>>[
        for (final item in decoded)
          if (item is Map) Map<String, dynamic>.from(item),
      ];
    }
  } on FormatException {
    // 同上。
  }
  return const <Map<String, dynamic>>[];
}

/// 结构化分发给分身的任务（`tasks` 表）。
class HubTask {
  const HubTask({
    required this.id,
    required this.botId,
    required this.triggerMessageId,
    required this.requesterId,
    required this.ownerTerminalId,
    required this.instruction,
    required this.actionId,
    required this.args,
    required this.script,
    required this.context,
    required this.status,
    required this.approval,
    required this.progress,
    this.topicId = '',
    this.projectId = '',
    this.scopeType = '',
    this.scopeId = '',
    this.appSessionId = '',
    this.appId = '',
    this.attachments = const <Map<String, dynamic>>[],
    this.resultMessageId,
    this.error,
    required this.createdAtMs,
    required this.updatedAtMs,
    this.expiresAtMs,
    required this.transport,
  });

  final String id;
  final String botId;
  final String triggerMessageId;
  final String requesterId;
  final String ownerTerminalId;
  final String instruction;
  final String actionId;
  final Map<String, dynamic> args;
  final String script;
  final List<String> context;

  /// 远程应用会话（P6）：任务所属主题、工程/作用域绑定、应用会话与输入附件。
  final String topicId;
  final String projectId;
  final String scopeType;
  final String scopeId;
  final String appSessionId;
  final String appId;
  final List<Map<String, dynamic>> attachments;

  /// `pending` / `pending_approval` / `dispatched` / `running` /
  /// `waiting_input` / `waiting_approval` /
  /// `success` / `failed` / `timeout` / `expired` / `canceled` / `rejected`。
  final String status;

  /// `user` / `llm` / `trusted` / ''。
  final String approval;
  final String progress;
  final String? resultMessageId;
  final String? error;
  final int createdAtMs;
  final int updatedAtMs;
  final int? expiresAtMs;

  /// `lan` / `relay` / `none`。
  final String transport;

  static const Set<String> terminalStatuses = <String>{
    'success',
    'failed',
    'timeout',
    'expired',
    'canceled',
    'rejected',
  };

  bool get isTerminal => terminalStatuses.contains(status);

  bool get isActive =>
      status == 'pending' ||
      status == 'pending_approval' ||
      status == 'dispatched' ||
      status == 'running' ||
      status == 'waiting_input' ||
      status == 'waiting_approval';

  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id,
    'botId': botId,
    'triggerMessageId': triggerMessageId,
    'requesterId': requesterId,
    'ownerTerminalId': ownerTerminalId,
    'instruction': instruction,
    'actionId': actionId,
    'args': args,
    'script': script,
    'context': context,
    'status': status,
    'approval': approval,
    'progress': progress,
    if (topicId.isNotEmpty) 'topicId': topicId,
    if (projectId.isNotEmpty) 'projectId': projectId,
    if (scopeType.isNotEmpty) 'scopeType': scopeType,
    if (scopeId.isNotEmpty) 'scopeId': scopeId,
    if (appSessionId.isNotEmpty) 'appSessionId': appSessionId,
    if (appId.isNotEmpty) 'appId': appId,
    if (attachments.isNotEmpty) 'attachments': attachments,
    if (resultMessageId != null) 'resultMessageId': resultMessageId,
    if (error != null) 'error': error,
    'createdAt': createdAtMs,
    'updatedAt': updatedAtMs,
    if (expiresAtMs != null) 'expiresAt': expiresAtMs,
    'transport': transport,
  };
}

/// 任务事件追加日志（`task_events`）：每任务局部序 `seq` 从 1 单调递增。
class HubTaskEvent {
  const HubTaskEvent({
    required this.id,
    required this.taskId,
    required this.seq,
    required this.kind,
    required this.payload,
    required this.createdAtMs,
  });

  final int id;
  final String taskId;
  final int seq;

  /// `dispatched` / `accepted` / `status` / `progress` / `confirm` /
  /// `cancel` / `result` / `timeout`。
  final String kind;
  final Map<String, dynamic> payload;
  final int createdAtMs;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id,
    'taskId': taskId,
    'seq': seq,
    'kind': kind,
    'payload': payload,
    'createdAt': createdAtMs,
  };
}

/// 执行端发起的写确认（`confirmations` 表）：重复响应只生效一次。
class HubConfirmation {
  const HubConfirmation({
    required this.id,
    required this.botId,
    required this.taskId,
    required this.confirmId,
    required this.actionLabel,
    required this.target,
    required this.requester,
    required this.status,
    required this.createdAtMs,
    this.resolvedAtMs,
    this.resolvedBy,
  });

  final String id;
  final String botId;
  final String taskId;
  final String confirmId;
  final String actionLabel;
  final String target;
  final String requester;

  /// `pending` / `approved` / `denied` / `expired`。
  final String status;
  final int createdAtMs;
  final int? resolvedAtMs;
  final String? resolvedBy;

  bool get isPending => status == 'pending';

  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id,
    'botId': botId,
    'taskId': taskId,
    'confirmId': confirmId,
    'actionLabel': actionLabel,
    'target': target,
    'requester': requester,
    'status': status,
    'createdAt': createdAtMs,
    if (resolvedAtMs != null) 'resolvedAt': resolvedAtMs,
    if (resolvedBy != null) 'resolvedBy': resolvedBy,
  };
}

/// 交互回答（`bot_task_input`）的持久待投递记录（`task_input_deliveries` 表）。
///
/// 执行端离线或发送失败时保持 `pending`，重连/定时扫描时按目标 `peerId`
/// 补偿投递；发送成功置 `delivered`，任务终态/取消/超时清理为 `canceled`。
class HubTaskInputDelivery {
  const HubTaskInputDelivery({
    required this.taskId,
    required this.interactionId,
    required this.peerId,
    required this.answer,
    required this.answeredBy,
    required this.status,
    required this.attempts,
    required this.createdAtMs,
    required this.updatedAtMs,
    this.deliveredAtMs,
  });

  final String taskId;
  final String interactionId;
  final String peerId;
  final String answer;
  final String answeredBy;

  /// `pending` / `delivered` / `canceled`。
  final String status;
  final int attempts;
  final int createdAtMs;
  final int updatedAtMs;
  final int? deliveredAtMs;

  bool get isPending => status == 'pending';

  Map<String, dynamic> toJson() => <String, dynamic>{
    'taskId': taskId,
    'interactionId': interactionId,
    'peerId': peerId,
    'answer': answer,
    'answeredBy': answeredBy,
    'status': status,
    'attempts': attempts,
    'createdAt': createdAtMs,
    'updatedAt': updatedAtMs,
    if (deliveredAtMs != null) 'deliveredAt': deliveredAtMs,
  };
}

/// `tasks` / `task_events` / `confirmations` 的读写封装。
///
/// 单写者：只有 Hub daemon 写 `hub.db`；任务 ID 固定、重发不变；事件日志只追加。
class HubTaskStore {
  HubTaskStore(this.db, {DateTime Function()? clock})
    : _clock = clock ?? DateTime.now;

  final HubDatabase db;
  final DateTime Function() _clock;

  /// 每任务事件日志上限（与 Room `MAX_TASK_EVENTS` 同口径，按 seq 裁剪旧事件）。
  static const int maxTaskEventsPerTask = 300;

  /// 交互卡未提供 expiresAt 时的兜底 TTL（与 Room 10 分钟兜底一致）。
  static const int defaultInteractionTtlMs = 10 * 60 * 1000;

  int _nowMs() => _clock().millisecondsSinceEpoch;

  String newTaskId() => 'tsk_${_nowMs().toRadixString(36)}_${_randomToken(6)}';

  HubTask? getTask(String id) {
    final rows = db.raw.select('SELECT * FROM tasks WHERE id = ?', <Object?>[
      id.trim(),
    ]);
    return rows.isEmpty ? null : _taskFromRow(rows.first);
  }

  HubTask? findByTrigger(String botId, String triggerMessageId) {
    final rows = db.raw.select(
      'SELECT * FROM tasks WHERE bot_id = ? AND trigger_message_id = ?',
      <Object?>[botId, triggerMessageId],
    );
    return rows.isEmpty ? null : _taskFromRow(rows.first);
  }

  /// 新建任务；同 `id` 或同 `(bot_id, trigger_message_id)` 重发幂等返回已有任务。
  HubTask createTask({
    String? id,
    required String botId,
    required String triggerMessageId,
    String requesterId = '',
    String ownerTerminalId = '',
    String instruction = '',
    required String actionId,
    Map<String, dynamic> args = const <String, dynamic>{},
    String script = '',
    List<String> context = const <String>[],
    String status = 'pending',
    String approval = '',
    String progress = '',
    String topicId = '',
    String projectId = '',
    String scopeType = '',
    String scopeId = '',
    String appSessionId = '',
    String appId = '',
    List<Map<String, dynamic>> attachments = const <Map<String, dynamic>>[],
    String? resultMessageId,
    String? error,
    int? expiresAtMs,
    String transport = 'none',
  }) {
    final taskId = (id == null || id.trim().isEmpty) ? newTaskId() : id.trim();
    final existing = getTask(taskId);
    if (existing != null) {
      return existing;
    }
    final byTrigger = findByTrigger(botId, triggerMessageId);
    if (byTrigger != null) {
      return byTrigger;
    }
    final now = _nowMs();
    db.transaction(() {
      db.raw.execute(
        'INSERT INTO tasks (id, bot_id, trigger_message_id, requester_id, '
        'owner_terminal_id, instruction, action_id, args_json, script, '
        'context_json, status, approval, progress, result_message_id, error, '
        'created_at, updated_at, expires_at, transport, topic_id, '
        'project_id, scope_type, scope_id, app_session_id, app_id, '
        'attachments_json) '
        'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
        <Object?>[
          taskId,
          botId,
          triggerMessageId,
          requesterId,
          ownerTerminalId,
          instruction,
          actionId,
          jsonEncode(args),
          script,
          jsonEncode(context),
          status,
          approval,
          progress,
          resultMessageId,
          error,
          now,
          now,
          expiresAtMs,
          transport,
          topicId,
          projectId,
          scopeType,
          scopeId,
          appSessionId,
          appId,
          jsonEncode(attachments),
        ],
      );
    });
    return getTask(taskId)!;
  }

  /// 更新任务字段（仅非 null 字段生效），`updated_at` 前进。
  HubTask? updateTask(
    String id, {
    String? status,
    String? approval,
    String? progress,
    String? resultMessageId,
    String? error,
    int? expiresAtMs,
    String? transport,
    String? appSessionId,
  }) {
    final existing = getTask(id);
    if (existing == null) {
      return null;
    }
    final sets = <String>['updated_at = ?'];
    final params = <Object?>[_nowMs()];
    void setValue(String column, Object? value) {
      sets.add('$column = ?');
      params.add(value);
    }

    if (status != null) {
      setValue('status', status);
    }
    if (approval != null) {
      setValue('approval', approval);
    }
    if (progress != null) {
      setValue('progress', progress);
    }
    if (resultMessageId != null) {
      setValue('result_message_id', resultMessageId);
    }
    if (error != null) {
      setValue('error', error);
    }
    if (expiresAtMs != null) {
      setValue('expires_at', expiresAtMs);
    }
    if (transport != null) {
      setValue('transport', transport);
    }
    if (appSessionId != null) {
      setValue('app_session_id', appSessionId);
    }
    params.add(id.trim());
    db.transaction(() {
      db.raw.execute(
        'UPDATE tasks SET ${sets.join(', ')} WHERE id = ?',
        params,
      );
    });
    return getTask(id);
  }

  List<HubTask> listTasks({
    String botId = '',
    List<String>? statuses,
    int limit = 50,
  }) {
    final where = <String>[];
    final params = <Object?>[];
    if (botId.trim().isNotEmpty) {
      where.add('bot_id = ?');
      params.add(botId.trim());
    }
    if (statuses != null && statuses.isNotEmpty) {
      where.add(
        'status IN (${List<String>.filled(statuses.length, '?').join(', ')})',
      );
      params.addAll(statuses);
    }
    params.add(limit.clamp(1, 500));
    final rows = db.raw.select(
      'SELECT * FROM tasks ${where.isEmpty ? '' : 'WHERE ${where.join(' AND ')} '}'
      'ORDER BY created_at DESC, id DESC LIMIT ?',
      params,
    );
    return <HubTask>[for (final row in rows) _taskFromRow(row)];
  }

  /// 未终态任务：重启核对、超时扫描与恢复重发用。
  List<HubTask> listActiveTasks() => listTasks(
    statuses: const <String>[
      'pending',
      'pending_approval',
      'dispatched',
      'running',
      'waiting_input',
      'waiting_approval',
    ],
    limit: 500,
  );

  List<HubTask> listPendingApprovalTasks() =>
      listTasks(statuses: const <String>['pending_approval'], limit: 500);

  /// 同一主题下仍有未终态任务（轮次互斥用）：无则返回 null。
  HubTask? findActiveTaskForTopic(String topicId) {
    final topic = topicId.trim();
    if (topic.isEmpty) {
      return null;
    }
    final rows = db.raw.select(
      "SELECT * FROM tasks WHERE topic_id = ? "
      "AND status IN ('pending', 'pending_approval', 'dispatched', 'running', "
      "'waiting_input', 'waiting_approval') "
      'ORDER BY created_at DESC LIMIT 1',
      <Object?>[topic],
    );
    return rows.isEmpty ? null : _taskFromRow(rows.first);
  }

  /// 同设备同应用同动作已有在途任务（应用安装/更新/卸载去重）。
  HubTask? findActiveAppManageTask({
    required String botId,
    required String actionId,
    required String appId,
  }) {
    final app = appId.trim();
    if (app.isEmpty) {
      return null;
    }
    final rows = db.raw.select(
      "SELECT * FROM tasks WHERE bot_id = ? AND action_id = ? "
      "AND status IN ('pending', 'pending_approval', 'dispatched', 'running') "
      'ORDER BY created_at DESC LIMIT 50',
      <Object?>[botId, actionId],
    );
    for (final row in rows) {
      final task = _taskFromRow(row);
      final rawApp = task.args['app'];
      if (rawApp is String && rawApp.trim() == app) {
        return task;
      }
    }
    return null;
  }

  /// 从本地名册（`devices.write_capabilities_json`）读取设备的写能力集合；
  /// 没有名册行时返回空集合。
  Set<String> botWriteCapabilities(String botId) {
    final rows = db.raw.select(
      'SELECT write_capabilities_json FROM devices WHERE bot_id = ?',
      <Object?>[botId.trim()],
    );
    if (rows.isEmpty) {
      return const <String>{};
    }
    return _decodeStringList(rows.first['write_capabilities_json']).toSet();
  }

  // ---- 事件日志 ----

  HubTaskEvent appendEvent(
    String taskId,
    String kind, [
    Map<String, dynamic> payload = const <String, dynamic>{},
  ]) {
    final now = _nowMs();
    return db.transaction(() {
      final rows = db.raw.select(
        'SELECT COALESCE(MAX(seq), 0) AS max_seq FROM task_events '
        'WHERE task_id = ?',
        <Object?>[taskId],
      );
      final seq = ((rows.first['max_seq'] as int?) ?? 0) + 1;
      db.raw.execute(
        'INSERT INTO task_events (task_id, seq, kind, payload_json, created_at) '
        'VALUES (?, ?, ?, ?, ?)',
        <Object?>[taskId, seq, kind, jsonEncode(payload), now],
      );
      final id = db.raw.lastInsertRowId;
      if (seq > maxTaskEventsPerTask) {
        db.raw.execute(
          'DELETE FROM task_events WHERE task_id = ? AND seq <= ?',
          <Object?>[taskId, seq - maxTaskEventsPerTask],
        );
      }
      return HubTaskEvent(
        id: id,
        taskId: taskId,
        seq: seq,
        kind: kind,
        payload: Map<String, dynamic>.from(payload),
        createdAtMs: now,
      );
    });
  }

  List<HubTaskEvent> listEvents(
    String taskId, {
    int afterSeq = 0,
    int limit = 200,
  }) {
    final rows = db.raw.select(
      'SELECT * FROM task_events WHERE task_id = ? AND seq > ? '
      'ORDER BY seq ASC LIMIT ?',
      <Object?>[taskId.trim(), afterSeq, limit.clamp(1, 500)],
    );
    return <HubTaskEvent>[
      for (final row in rows)
        HubTaskEvent(
          id: row['id'] as int,
          taskId: row['task_id'] as String,
          seq: row['seq'] as int,
          kind: row['kind'] as String,
          payload: _decodeMap(row['payload_json']),
          createdAtMs: (row['created_at'] as int?) ?? 0,
        ),
    ];
  }

  /// 取某任务最新 [limit] 条事件并按 seq 升序返回（长任务不被最早事件冻结）。
  List<HubTaskEvent> listLatestEvents(String taskId, {int limit = 500}) {
    final cap = limit.clamp(1, 500);
    final rows = db.raw.select(
      'SELECT * FROM task_events WHERE task_id = ? '
      'ORDER BY seq DESC LIMIT ?',
      <Object?>[taskId.trim(), cap],
    );
    final events = <HubTaskEvent>[
      for (final row in rows)
        HubTaskEvent(
          id: row['id'] as int,
          taskId: row['task_id'] as String,
          seq: row['seq'] as int,
          kind: row['kind'] as String,
          payload: _decodeMap(row['payload_json']),
          createdAtMs: (row['created_at'] as int?) ?? 0,
        ),
    ];
    return events.reversed.toList(growable: false);
  }

  // ---- 确认 ----

  HubConfirmation? getConfirmationById(String id) {
    final rows = db.raw.select(
      'SELECT * FROM confirmations WHERE id = ?',
      <Object?>[id.trim()],
    );
    return rows.isEmpty ? null : _confirmationFromRow(rows.first);
  }

  HubConfirmation? getConfirmation({
    required String botId,
    required String confirmId,
  }) {
    final rows = db.raw.select(
      'SELECT * FROM confirmations WHERE bot_id = ? AND confirm_id = ?',
      <Object?>[botId, confirmId],
    );
    return rows.isEmpty ? null : _confirmationFromRow(rows.first);
  }

  /// 新建确认卡；同 `(bot_id, confirm_id)` 重发幂等返回已有记录。
  HubConfirmation createConfirmation({
    String? id,
    required String botId,
    String taskId = '',
    required String confirmId,
    String actionLabel = '',
    String target = '',
    String requester = '',
  }) {
    final existing = getConfirmation(botId: botId, confirmId: confirmId);
    if (existing != null) {
      return existing;
    }
    final confirmationId = (id == null || id.trim().isEmpty)
        ? 'cf_${_nowMs().toRadixString(36)}_${_randomToken(6)}'
        : id.trim();
    final now = _nowMs();
    db.transaction(() {
      db.raw.execute(
        'INSERT INTO confirmations (id, bot_id, task_id, confirm_id, '
        'action_label, target, requester, status, created_at, resolved_at, '
        'resolved_by) VALUES (?, ?, ?, ?, ?, ?, ?, \'pending\', ?, NULL, NULL)',
        <Object?>[
          confirmationId,
          botId,
          taskId,
          confirmId,
          actionLabel,
          target,
          requester,
          now,
        ],
      );
    });
    return getConfirmationById(confirmationId)!;
  }

  /// 解析确认卡；仅 `pending` 可转一次，重复响应返回 false 且不改状态。
  bool resolveConfirmation({
    required String botId,
    required String confirmId,
    required String status,
    String resolvedBy = '',
  }) {
    if (status != 'approved' && status != 'denied' && status != 'expired') {
      throw ArgumentError.value(status, 'status', '非法确认状态');
    }
    final now = _nowMs();
    return db.transaction(() {
      db.raw.execute(
        'UPDATE confirmations SET status = ?, resolved_at = ?, resolved_by = ? '
        "WHERE bot_id = ? AND confirm_id = ? AND status = 'pending'",
        <Object?>[status, now, resolvedBy, botId, confirmId],
      );
      return db.raw.updatedRows > 0;
    });
  }

  List<HubConfirmation> listPendingConfirmations({String botId = ''}) {
    final where = <String>["status = 'pending'"];
    final params = <Object?>[];
    if (botId.trim().isNotEmpty) {
      where.add('bot_id = ?');
      params.add(botId.trim());
    }
    final rows = db.raw.select(
      'SELECT * FROM confirmations WHERE ${where.join(' AND ')} '
      'ORDER BY created_at DESC',
      params,
    );
    return <HubConfirmation>[for (final row in rows) _confirmationFromRow(row)];
  }

  /// 扫描超过 TTL 的待确认卡片并标记 `expired`，返回过期条数。
  int expirePendingConfirmations({required int ttlMs}) {
    final cutoff = _nowMs() - ttlMs;
    return db.transaction(() {
      db.raw.execute(
        "UPDATE confirmations SET status = 'expired', resolved_at = ? "
        "WHERE status = 'pending' AND created_at <= ?",
        <Object?>[_nowMs(), cutoff],
      );
      return db.raw.updatedRows;
    });
  }

  HubTask _taskFromRow(Row row) {
    return HubTask(
      id: row['id'] as String,
      botId: row['bot_id'] as String,
      triggerMessageId: (row['trigger_message_id'] as String?) ?? '',
      requesterId: (row['requester_id'] as String?) ?? '',
      ownerTerminalId: (row['owner_terminal_id'] as String?) ?? '',
      instruction: (row['instruction'] as String?) ?? '',
      actionId: (row['action_id'] as String?) ?? '',
      args: _decodeMap(row['args_json']),
      script: (row['script'] as String?) ?? '',
      context: _decodeStringList(row['context_json']),
      status: (row['status'] as String?) ?? 'pending',
      approval: (row['approval'] as String?) ?? '',
      progress: (row['progress'] as String?) ?? '',
      topicId: (row['topic_id'] as String?) ?? '',
      projectId: (row['project_id'] as String?) ?? '',
      scopeType: (row['scope_type'] as String?) ?? '',
      scopeId: (row['scope_id'] as String?) ?? '',
      appSessionId: (row['app_session_id'] as String?) ?? '',
      appId: (row['app_id'] as String?) ?? '',
      attachments: _decodeMapList(row['attachments_json']),
      resultMessageId: row['result_message_id'] as String?,
      error: row['error'] as String?,
      createdAtMs: (row['created_at'] as int?) ?? 0,
      updatedAtMs: (row['updated_at'] as int?) ?? 0,
      expiresAtMs: row['expires_at'] as int?,
      transport: (row['transport'] as String?) ?? 'none',
    );
  }

  // ---- 交互与产物（P6） ----

  Map<String, dynamic> createTaskInteraction({
    required String taskId,
    required Map<String, dynamic> interaction,
    required String messageId,
  }) {
    final id = '${interaction['interactionId'] ?? ''}'.trim();
    final existing = getTaskInteraction(taskId, id);
    if (existing != null) {
      return existing;
    }
    final now = _nowMs();
    db.raw.execute(
      'INSERT INTO task_interactions (task_id, interaction_id, kind, prompt, '
      'options_json, multi_select, allow_free_text, details_json, status, '
      'answer, answered_by, answered_at, expires_at, message_id, created_at) '
      "VALUES (?, ?, ?, ?, ?, ?, ?, ?, 'pending', '', '', 0, ?, ?, ?)",
      <Object?>[
        taskId,
        id,
        '${interaction['kind'] ?? 'question'}',
        '${interaction['prompt'] ?? ''}',
        jsonEncode(interaction['options'] ?? const <Object?>[]),
        interaction['multiSelect'] == true ? 1 : 0,
        interaction['allowFreeText'] == true ? 1 : 0,
        jsonEncode(interaction['details'] ?? const <String, dynamic>{}),
        interaction['expiresAt'] is num &&
                (interaction['expiresAt'] as num).toInt() > 0
            ? (interaction['expiresAt'] as num).toInt()
            : now + defaultInteractionTtlMs,
        messageId,
        now,
      ],
    );
    return getTaskInteraction(taskId, id)!;
  }

  Map<String, dynamic>? getTaskInteraction(
    String taskId,
    String interactionId,
  ) {
    final rows = db.raw.select(
      'SELECT * FROM task_interactions WHERE task_id = ? AND interaction_id = ?',
      <Object?>[taskId, interactionId],
    );
    return rows.isEmpty ? null : _interactionFromRow(rows.first);
  }

  List<Map<String, dynamic>> listTaskInteractions(
    String taskId, {
    String? status,
  }) {
    final rows = db.raw.select(
      status == null
          ? 'SELECT * FROM task_interactions WHERE task_id = ? ORDER BY created_at ASC'
          : 'SELECT * FROM task_interactions WHERE task_id = ? AND status = ? ORDER BY created_at ASC',
      <Object?>[taskId, if (status != null) status],
    );
    return <Map<String, dynamic>>[
      for (final row in rows) _interactionFromRow(row),
    ];
  }

  bool resolveTaskInteraction({
    required String taskId,
    required String interactionId,
    required String status,
    String answer = '',
    String answeredBy = '',
  }) {
    final now = _nowMs();
    return db.transaction(() {
      final rows = db.raw.select(
        'SELECT * FROM task_interactions WHERE task_id = ? AND interaction_id = ?',
        <Object?>[taskId, interactionId],
      );
      if (rows.isEmpty || rows.first['status'] != 'pending') {
        return false;
      }
      db.raw.execute(
        'UPDATE task_interactions SET status = ?, answer = ?, answered_by = ?, '
        'answered_at = ? WHERE task_id = ? AND interaction_id = ?',
        <Object?>[status, answer, answeredBy, now, taskId, interactionId],
      );
      return true;
    });
  }

  /// 把超过 `expires_at` 的待回答交互卡收敛为 `expired`，返回本条事务内
  /// 实际过期的 `(taskId, interactionId)` 列表（幂等，已终态不重复返回）。
  List<Map<String, String>> expirePendingTaskInteractions({
    required int nowMs,
  }) {
    return db.transaction(() {
      final rows = db.raw.select(
        "SELECT task_id, interaction_id FROM task_interactions "
        "WHERE status = 'pending' AND expires_at > 0 AND expires_at < ? "
        'ORDER BY created_at ASC',
        <Object?>[nowMs],
      );
      final expired = <Map<String, String>>[];
      for (final row in rows) {
        final taskId = row['task_id'] as String;
        final interactionId = row['interaction_id'] as String;
        db.raw.execute(
          "UPDATE task_interactions SET status = 'expired', answered_at = ? "
          "WHERE task_id = ? AND interaction_id = ? AND status = 'pending'",
          <Object?>[nowMs, taskId, interactionId],
        );
        if (db.raw.updatedRows > 0) {
          expired.add(<String, String>{
            'taskId': taskId,
            'interactionId': interactionId,
          });
        }
      }
      return expired;
    });
  }

  // ---- 交互回答待投递（离线补偿） ----

  /// 登记一条待投递的交互回答；同 `(task_id, interaction_id)` 幂等返回已有记录，
  /// 已标记 `delivered` 的记录不会被重复覆盖。
  HubTaskInputDelivery createTaskInputDelivery({
    required String taskId,
    required String interactionId,
    required String peerId,
    required String answer,
    String answeredBy = '',
  }) {
    final existing = getTaskInputDelivery(taskId, interactionId);
    if (existing != null) {
      return existing;
    }
    final now = _nowMs();
    db.transaction(() {
      db.raw.execute(
        'INSERT INTO task_input_deliveries (task_id, interaction_id, peer_id, '
        'answer, answered_by, status, attempts, created_at, updated_at, '
        "delivered_at) VALUES (?, ?, ?, ?, ?, 'pending', 0, ?, ?, NULL)",
        <Object?>[
          taskId.trim(),
          interactionId.trim(),
          peerId.trim(),
          answer,
          answeredBy,
          now,
          now,
        ],
      );
    });
    return getTaskInputDelivery(taskId, interactionId)!;
  }

  HubTaskInputDelivery? getTaskInputDelivery(
    String taskId,
    String interactionId,
  ) {
    final rows = db.raw.select(
      'SELECT * FROM task_input_deliveries '
      'WHERE task_id = ? AND interaction_id = ?',
      <Object?>[taskId.trim(), interactionId.trim()],
    );
    return rows.isEmpty ? null : _deliveryFromRow(rows.first);
  }

  /// 待投递回答列表（可按目标 peer 过滤）；按创建时间升序。
  List<HubTaskInputDelivery> listPendingTaskInputDeliveries({
    String peerId = '',
  }) {
    final peer = peerId.trim();
    final rows = db.raw.select(
      'SELECT * FROM task_input_deliveries '
      "WHERE status = 'pending'${peer.isEmpty ? '' : ' AND peer_id = ?'} "
      'ORDER BY created_at ASC, task_id ASC, interaction_id ASC',
      <Object?>[if (peer.isNotEmpty) peer],
    );
    return <HubTaskInputDelivery>[
      for (final row in rows) _deliveryFromRow(row),
    ];
  }

  /// 记录一次发送尝试（仅 pending 生效，已投递/已清理的不计入）。
  bool recordTaskInputDeliveryAttempt(String taskId, String interactionId) {
    final now = _nowMs();
    return db.transaction(() {
      db.raw.execute(
        'UPDATE task_input_deliveries SET attempts = attempts + 1, '
        "updated_at = ? WHERE task_id = ? AND interaction_id = ? AND status = 'pending'",
        <Object?>[now, taskId.trim(), interactionId.trim()],
      );
      return db.raw.updatedRows > 0;
    });
  }

  /// 标记投递成功；仅 `pending` 可转一次，重复调用返回 false（幂等防重复投递）。
  bool markTaskInputDelivered(String taskId, String interactionId) {
    final now = _nowMs();
    return db.transaction(() {
      db.raw.execute(
        'UPDATE task_input_deliveries SET status = \'delivered\', '
        'delivered_at = ?, updated_at = ? '
        "WHERE task_id = ? AND interaction_id = ? AND status = 'pending'",
        <Object?>[now, now, taskId.trim(), interactionId.trim()],
      );
      return db.raw.updatedRows > 0;
    });
  }

  /// 清理某任务所有待投递回答（终态/取消/超时），返回被清理的记录。
  List<HubTaskInputDelivery> cancelPendingTaskInputDeliveries(String taskId) {
    final id = taskId.trim();
    final now = _nowMs();
    return db.transaction(() {
      final rows = db.raw.select(
        'SELECT * FROM task_input_deliveries '
        "WHERE task_id = ? AND status = 'pending' ORDER BY created_at ASC",
        <Object?>[id],
      );
      if (rows.isEmpty) {
        return const <HubTaskInputDelivery>[];
      }
      db.raw.execute(
        'UPDATE task_input_deliveries SET status = \'canceled\', updated_at = ? '
        "WHERE task_id = ? AND status = 'pending'",
        <Object?>[now, id],
      );
      return <HubTaskInputDelivery>[
        for (final row in rows)
          HubTaskInputDelivery(
            taskId: row['task_id'] as String,
            interactionId: row['interaction_id'] as String,
            peerId: (row['peer_id'] as String?) ?? '',
            answer: (row['answer'] as String?) ?? '',
            answeredBy: (row['answered_by'] as String?) ?? '',
            status: 'canceled',
            attempts: (row['attempts'] as int?) ?? 0,
            createdAtMs: (row['created_at'] as int?) ?? 0,
            updatedAtMs: now,
            deliveredAtMs: row['delivered_at'] as int?,
          ),
      ];
    });
  }

  HubTaskInputDelivery _deliveryFromRow(Row row) {
    return HubTaskInputDelivery(
      taskId: row['task_id'] as String,
      interactionId: row['interaction_id'] as String,
      peerId: (row['peer_id'] as String?) ?? '',
      answer: (row['answer'] as String?) ?? '',
      answeredBy: (row['answered_by'] as String?) ?? '',
      status: (row['status'] as String?) ?? 'pending',
      attempts: (row['attempts'] as int?) ?? 0,
      createdAtMs: (row['created_at'] as int?) ?? 0,
      updatedAtMs: (row['updated_at'] as int?) ?? 0,
      deliveredAtMs: row['delivered_at'] as int?,
    );
  }

  Map<String, dynamic> _interactionFromRow(Row row) {
    Object? decode(String? raw, Object? fallback) {
      if (raw == null || raw.trim().isEmpty) {
        return fallback;
      }
      try {
        return jsonDecode(raw);
      } on FormatException {
        return fallback;
      }
    }

    return <String, dynamic>{
      'taskId': row['task_id'] as String,
      'interactionId': row['interaction_id'] as String,
      'kind': (row['kind'] as String?) ?? 'question',
      'prompt': (row['prompt'] as String?) ?? '',
      'options': decode(row['options_json'] as String?, const <Object?>[]),
      'multiSelect': ((row['multi_select'] as int?) ?? 0) == 1,
      'allowFreeText': ((row['allow_free_text'] as int?) ?? 0) == 1,
      'details': decode(
        row['details_json'] as String?,
        const <String, dynamic>{},
      ),
      'status': (row['status'] as String?) ?? 'pending',
      'answer': (row['answer'] as String?) ?? '',
      'answeredBy': (row['answered_by'] as String?) ?? '',
      'answeredAt': (row['answered_at'] as int?) ?? 0,
      'expiresAt': (row['expires_at'] as int?) ?? 0,
      'messageId': (row['message_id'] as String?) ?? '',
      'createdAt': (row['created_at'] as int?) ?? 0,
    };
  }

  /// 追加产物；同 `(task_id, artifact_id)` 幂等，返回是否本次新增。
  bool addTaskArtifact(String taskId, Map<String, dynamic> artifact) {
    final id = '${artifact['id'] ?? artifact['name'] ?? ''}'.trim();
    if (id.isEmpty || '${artifact['url'] ?? ''}'.trim().isEmpty) {
      return false;
    }
    db.raw.execute(
      'INSERT OR IGNORE INTO task_artifacts (task_id, artifact_id, name, '
      'size, content_type, url, created_at) VALUES (?, ?, ?, ?, ?, ?, ?)',
      <Object?>[
        taskId,
        id,
        '${artifact['name'] ?? ''}',
        artifact['size'] is num ? (artifact['size'] as num).toInt() : 0,
        '${artifact['contentType'] ?? ''}',
        '${artifact['url'] ?? ''}',
        _nowMs(),
      ],
    );
    return db.raw.updatedRows > 0;
  }

  List<Map<String, dynamic>> listTaskArtifacts(String taskId) {
    final rows = db.raw.select(
      'SELECT * FROM task_artifacts WHERE task_id = ? ORDER BY created_at ASC LIMIT 50',
      <Object?>[taskId],
    );
    return <Map<String, dynamic>>[
      for (final row in rows)
        <String, dynamic>{
          'id': row['artifact_id'] as String,
          'name': (row['name'] as String?) ?? '',
          'size': (row['size'] as int?) ?? 0,
          'contentType': (row['content_type'] as String?) ?? '',
          'url': (row['url'] as String?) ?? '',
        },
    ];
  }

  HubConfirmation _confirmationFromRow(Row row) {
    return HubConfirmation(
      id: row['id'] as String,
      botId: row['bot_id'] as String,
      taskId: (row['task_id'] as String?) ?? '',
      confirmId: row['confirm_id'] as String,
      actionLabel: (row['action_label'] as String?) ?? '',
      target: (row['target'] as String?) ?? '',
      requester: (row['requester'] as String?) ?? '',
      status: (row['status'] as String?) ?? 'pending',
      createdAtMs: (row['created_at'] as int?) ?? 0,
      resolvedAtMs: row['resolved_at'] as int?,
      resolvedBy: row['resolved_by'] as String?,
    );
  }
}
