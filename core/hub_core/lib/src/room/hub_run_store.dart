import 'package:sqlite3/sqlite3.dart';

import '../storage/hub_database.dart';

/// 一次本机助手运行（`runs` 表）：多轮工具调用与终态都落本地库，重启后可审计。
class HubRun {
  const HubRun({
    required this.runId,
    required this.botId,
    required this.ownerTerminalId,
    required this.topicId,
    required this.triggerMessageId,
    required this.instruction,
    required this.status,
    required this.createdAtMs,
    required this.updatedAtMs,
  });

  final String runId;
  final String botId;
  final String ownerTerminalId;
  final String topicId;
  final String triggerMessageId;
  final String instruction;
  final String status;
  final int createdAtMs;
  final int updatedAtMs;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'runId': runId,
    'botId': botId,
    'ownerTerminalId': ownerTerminalId,
    'topicId': topicId,
    'triggerMessageId': triggerMessageId,
    'instruction': instruction,
    'status': status,
    'createdAt': createdAtMs,
    'updatedAt': updatedAtMs,
  };
}

/// `runs` 表的读写封装；终态保留而非删除。
class HubRunStore {
  HubRunStore(this.db, {DateTime Function()? clock})
    : _clock = clock ?? DateTime.now;

  final HubDatabase db;
  final DateTime Function() _clock;

  int _nowMs() => _clock().millisecondsSinceEpoch;

  int start({
    required String runId,
    required String botId,
    String ownerTerminalId = '',
    String requesterId = '',
    String topicId = '',
    String triggerMessageId = '',
    String instruction = '',
  }) {
    final now = _nowMs();
    db.transaction(() {
      db.raw.execute(
        'INSERT INTO runs (run_id, bot_id, owner_terminal_id, requester_id, '
        'topic_id, trigger_message_id, instruction, project_id, '
        'card_message_id, status, created_at, updated_at, expires_at) '
        'VALUES (?, ?, ?, ?, ?, ?, ?, \'\', \'\', \'running\', ?, ?, NULL) '
        'ON CONFLICT(run_id) DO UPDATE SET status = \'running\', '
        'updated_at = excluded.updated_at',
        <Object?>[
          runId,
          botId,
          ownerTerminalId,
          requesterId,
          topicId,
          triggerMessageId,
          instruction,
          now,
          now,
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

  /// 启动时调用：上一个进程里没跑完的 run 统一标记为 `interrupted`，不假装成功。
  int markInterrupted() {
    return db.transaction(() {
      db.raw.execute(
        "UPDATE runs SET status = 'interrupted', updated_at = ? "
        "WHERE status = 'running'",
        <Object?>[_nowMs()],
      );
      return db.raw.updatedRows;
    });
  }

  HubRun? getRun(String runId) {
    final rows = db.raw.select('SELECT * FROM runs WHERE run_id = ?', <Object?>[
      runId,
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

  HubRun _fromRow(Row row) => HubRun(
    runId: row['run_id'] as String,
    botId: row['bot_id'] as String,
    ownerTerminalId: (row['owner_terminal_id'] as String?) ?? '',
    topicId: (row['topic_id'] as String?) ?? '',
    triggerMessageId: (row['trigger_message_id'] as String?) ?? '',
    instruction: (row['instruction'] as String?) ?? '',
    status: row['status'] as String,
    createdAtMs: (row['created_at'] as int?) ?? 0,
    updatedAtMs: (row['updated_at'] as int?) ?? 0,
  );
}
