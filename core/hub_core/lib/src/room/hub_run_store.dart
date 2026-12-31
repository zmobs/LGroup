import 'dart:math';

import 'package:sqlite3/sqlite3.dart';

import '../storage/hub_database.dart';

final Random _runRandom = Random.secure();

String _randomToken(int bytes) {
  final buffer = StringBuffer();
  for (var i = 0; i < bytes; i++) {
    buffer.write(_runRandom.nextInt(256).toRadixString(16).padLeft(2, '0'));
  }
  return buffer.toString();
}

/// 一次运行（`runs` 表）：本机助手对话与任务群多步 run 都落本地库，
/// 终态保留而非删除，重启后可审计/恢复。
class HubRun {
  const HubRun({
    required this.runId,
    required this.botId,
    required this.ownerTerminalId,
    required this.requesterId,
    required this.topicId,
    required this.triggerMessageId,
    required this.instruction,
    required this.projectId,
    required this.cardMessageId,
    required this.status,
    required this.createdAtMs,
    required this.updatedAtMs,
    this.expiresAtMs,
  });

  final String runId;
  final String botId;
  final String ownerTerminalId;
  final String requesterId;
  final String topicId;
  final String triggerMessageId;
  final String instruction;
  final String projectId;
  final String cardMessageId;

  /// `running` / `succeeded` / `failed` / `timeout` / `canceled` /
  /// `interrupted`。
  final String status;
  final int createdAtMs;
  final int updatedAtMs;
  final int? expiresAtMs;

  static const Set<String> terminalStatuses = <String>{
    'succeeded',
    'failed',
    'timeout',
    'canceled',
    'interrupted',
  };

  bool get isTerminal => terminalStatuses.contains(status);

  bool get isActive => status == 'running';

  Map<String, dynamic> toJson() => <String, dynamic>{
    'runId': runId,
    'botId': botId,
    'ownerTerminalId': ownerTerminalId,
    'requesterId': requesterId,
    'topicId': topicId,
    'triggerMessageId': triggerMessageId,
    'instruction': instruction,
    'projectId': projectId,
    'cardMessageId': cardMessageId,
    'status': status,
    'createdAt': createdAtMs,
    'updatedAt': updatedAtMs,
    if (expiresAtMs != null) 'expiresAt': expiresAtMs,
  };
}

/// `run_steps` 表的一步：每一步对应一个 Hub 任务（可跨 bot/终端）。
class HubRunStep {
  const HubRunStep({
    required this.runId,
    required this.stepId,
    required this.seq,
    required this.actionId,
    required this.taskId,
    required this.status,
    required this.summary,
    required this.startedAtMs,
    required this.updatedAtMs,
  });

  final String runId;
  final String stepId;
  final int seq;
  final String actionId;
  final String taskId;

  /// `pending` / `running` / `succeeded` / `failed` / `timeout` /
  /// `canceled` / `interrupted`。
  final String status;
  final String summary;
  final int startedAtMs;
  final int updatedAtMs;

  static const Set<String> terminalStatuses = <String>{
    'succeeded',
    'failed',
    'timeout',
    'canceled',
    'interrupted',
  };

  bool get isTerminal => terminalStatuses.contains(status);

  Map<String, dynamic> toJson() => <String, dynamic>{
    'runId': runId,
    'stepId': stepId,
    'seq': seq,
    'actionId': actionId,
    'taskId': taskId,
    'status': status,
    'summary': summary,
    'startedAt': startedAtMs,
    'updatedAt': updatedAtMs,
  };
}

/// `runs` / `run_steps` 表的读写封装；终态保留而非删除。
class HubRunStore {
  HubRunStore(this.db, {DateTime Function()? clock})
    : _clock = clock ?? DateTime.now;

  final HubDatabase db;
  final DateTime Function() _clock;

  int _nowMs() => _clock().millisecondsSinceEpoch;

  String newRunId() => 'run_${_nowMs().toRadixString(36)}_${_randomToken(6)}';

  String newStepId() => 'step_${_nowMs().toRadixString(36)}_${_randomToken(6)}';

  int start({
    required String runId,
    required String botId,
    String ownerTerminalId = '',
    String requesterId = '',
    String topicId = '',
    String triggerMessageId = '',
    String instruction = '',
    String projectId = '',
    String cardMessageId = '',
    int? expiresAtMs,
  }) {
    final now = _nowMs();
    db.transaction(() {
      db.raw.execute(
        'INSERT INTO runs (run_id, bot_id, owner_terminal_id, requester_id, '
        'topic_id, trigger_message_id, instruction, project_id, '
        'card_message_id, status, created_at, updated_at, expires_at) '
        "VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, 'running', ?, ?, ?) "
        "ON CONFLICT(run_id) DO UPDATE SET status = 'running', "
        'updated_at = excluded.updated_at',
        <Object?>[
          runId,
          botId,
          ownerTerminalId,
          requesterId,
          topicId,
          triggerMessageId,
          instruction,
          projectId,
          cardMessageId,
          now,
          now,
          expiresAtMs,
        ],
      );
    });
    return now;
  }

  void finish(String runId, {required String status}) {
    db.transaction(() {
      db.raw.execute(
        'UPDATE runs SET status = ?, updated_at = ? WHERE run_id = ?',
        <Object?>[status, _nowMs(), runId],
      );
    });
  }

  HubRun? updateRun(
    String runId, {
    String? status,
    String? cardMessageId,
    int? expiresAtMs,
    String? instruction,
  }) {
    final existing = getRun(runId);
    if (existing == null) {
      return null;
    }
    final sets = <String>['updated_at = ?'];
    final params = <Object?>[_nowMs()];
    if (status != null) {
      sets.add('status = ?');
      params.add(status);
    }
    if (cardMessageId != null) {
      sets.add('card_message_id = ?');
      params.add(cardMessageId);
    }
    if (expiresAtMs != null) {
      sets.add('expires_at = ?');
      params.add(expiresAtMs);
    }
    if (instruction != null) {
      sets.add('instruction = ?');
      params.add(instruction);
    }
    params.add(runId.trim());
    db.transaction(() {
      db.raw.execute(
        'UPDATE runs SET ${sets.join(', ')} WHERE run_id = ?',
        params,
      );
    });
    return getRun(runId);
  }

  /// 启动时调用：上一个进程里没跑完的 run / step 统一标记为 `interrupted`，
  /// 不假装成功。
  int markInterrupted() {
    return db.transaction(() {
      final now = _nowMs();
      db.raw.execute(
        "UPDATE runs SET status = 'interrupted', updated_at = ? "
        "WHERE status = 'running'",
        <Object?>[now],
      );
      final runs = db.raw.updatedRows;
      db.raw.execute(
        "UPDATE run_steps SET status = 'interrupted', updated_at = ? "
        "WHERE status IN ('pending', 'running')",
        <Object?>[now],
      );
      return runs;
    });
  }

  HubRun? getRun(String runId) {
    final rows = db.raw.select('SELECT * FROM runs WHERE run_id = ?', <Object?>[
      runId.trim(),
    ]);
    return rows.isEmpty ? null : _fromRow(rows.first);
  }

  List<HubRun> listRuns({int limit = 50}) {
    final rows = db.raw.select(
      'SELECT * FROM runs ORDER BY created_at DESC, run_id DESC LIMIT ?',
      <Object?>[limit.clamp(1, 500)],
    );
    return <HubRun>[for (final row in rows) _fromRow(row)];
  }

  /// 未终态 run：超时扫描与启动恢复用。
  List<HubRun> listActiveRuns({int limit = 500}) {
    final rows = db.raw.select(
      "SELECT * FROM runs WHERE status = 'running' "
      'ORDER BY created_at ASC, run_id ASC LIMIT ?',
      <Object?>[limit.clamp(1, 500)],
    );
    return <HubRun>[for (final row in rows) _fromRow(row)];
  }

  // ---- 步骤 ----

  HubRunStep startStep({
    required String runId,
    String? stepId,
    required int seq,
    String actionId = '',
    String taskId = '',
    String status = 'pending',
    String summary = '',
  }) {
    final id = (stepId == null || stepId.trim().isEmpty)
        ? newStepId()
        : stepId.trim();
    final now = _nowMs();
    db.transaction(() {
      db.raw.execute(
        'INSERT INTO run_steps (run_id, step_id, seq, action_id, task_id, '
        'status, summary, started_at, updated_at) '
        'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?) '
        'ON CONFLICT(run_id, step_id) DO UPDATE SET '
        'seq = excluded.seq, action_id = excluded.action_id, '
        "task_id = CASE WHEN excluded.task_id != '' THEN excluded.task_id "
        'ELSE run_steps.task_id END, '
        'status = excluded.status, summary = excluded.summary, '
        'updated_at = excluded.updated_at',
        <Object?>[runId, id, seq, actionId, taskId, status, summary, now, now],
      );
    });
    return getStep(runId, id)!;
  }

  HubRunStep? getStep(String runId, String stepId) {
    final rows = db.raw.select(
      'SELECT * FROM run_steps WHERE run_id = ? AND step_id = ?',
      <Object?>[runId.trim(), stepId.trim()],
    );
    return rows.isEmpty ? null : _stepFromRow(rows.first);
  }

  HubRunStep? findStepByTask(String taskId) {
    final rows = db.raw.select(
      'SELECT * FROM run_steps WHERE task_id = ? LIMIT 1',
      <Object?>[taskId.trim()],
    );
    return rows.isEmpty ? null : _stepFromRow(rows.first);
  }

  bool updateStep(
    String runId,
    String stepId, {
    String? status,
    String? taskId,
    String? summary,
  }) {
    final sets = <String>['updated_at = ?'];
    final params = <Object?>[_nowMs()];
    if (status != null) {
      sets.add('status = ?');
      params.add(status);
    }
    if (taskId != null) {
      sets.add('task_id = ?');
      params.add(taskId);
    }
    if (summary != null) {
      sets.add('summary = ?');
      params.add(summary);
    }
    params.add(runId.trim());
    params.add(stepId.trim());
    return db.transaction(() {
      db.raw.execute(
        'UPDATE run_steps SET ${sets.join(', ')} '
        'WHERE run_id = ? AND step_id = ?',
        params,
      );
      return db.raw.updatedRows > 0;
    });
  }

  List<HubRunStep> listSteps(String runId) {
    final rows = db.raw.select(
      'SELECT * FROM run_steps WHERE run_id = ? ORDER BY seq ASC, step_id ASC',
      <Object?>[runId.trim()],
    );
    return <HubRunStep>[for (final row in rows) _stepFromRow(row)];
  }

  HubRun _fromRow(Row row) => HubRun(
    runId: row['run_id'] as String,
    botId: row['bot_id'] as String,
    ownerTerminalId: (row['owner_terminal_id'] as String?) ?? '',
    requesterId: (row['requester_id'] as String?) ?? '',
    topicId: (row['topic_id'] as String?) ?? '',
    triggerMessageId: (row['trigger_message_id'] as String?) ?? '',
    instruction: (row['instruction'] as String?) ?? '',
    projectId: (row['project_id'] as String?) ?? '',
    cardMessageId: (row['card_message_id'] as String?) ?? '',
    status: row['status'] as String,
    createdAtMs: (row['created_at'] as int?) ?? 0,
    updatedAtMs: (row['updated_at'] as int?) ?? 0,
    expiresAtMs: row['expires_at'] as int?,
  );

  HubRunStep _stepFromRow(Row row) => HubRunStep(
    runId: row['run_id'] as String,
    stepId: row['step_id'] as String,
    seq: (row['seq'] as int?) ?? 0,
    actionId: (row['action_id'] as String?) ?? '',
    taskId: (row['task_id'] as String?) ?? '',
    status: row['status'] as String,
    summary: (row['summary'] as String?) ?? '',
    startedAtMs: (row['started_at'] as int?) ?? 0,
    updatedAtMs: (row['updated_at'] as int?) ?? 0,
  );
}
