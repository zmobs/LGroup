import 'dart:convert';

import '../storage/hub_database.dart';

/// 幂等命令的执行结果：[replayed] 为 true 表示命中缓存、本次没有重新执行 action。
class CommandOutcome {
  const CommandOutcome({required this.result, required this.replayed});

  final Map<String, dynamic> result;
  final bool replayed;

  @override
  String toString() => 'CommandOutcome(replayed: $replayed, result: $result)';
}

/// `command_dedupe` 表：按 `(principal_id, req_id)` 缓存命令结果，重试不重复产生副作用。
///
/// 语义与 `doc/primary-hub-design.md` §6.2 对齐：
/// - 没有 `reqId` 的命令每次直接执行，不写缓存；
/// - 同一 `(principalId, reqId)` 再次执行返回首次的 `result_json`（[CommandOutcome.replayed] = true）；
/// - action 在事务内执行，抛异常时事务回滚且不写缓存，重试可以重新执行；
/// - 缓存按 TTL 清理（[prune]）。
class CommandDedupe {
  CommandDedupe(
    this.db, {
    DateTime Function()? clock,
    this.ttl = const Duration(hours: 24),
  }) : _clock = clock ?? DateTime.now;

  final HubDatabase db;
  final Duration ttl;
  final DateTime Function() _clock;

  int _nowMs() => _clock().millisecondsSinceEpoch;

  /// 执行或重放命令。
  ///
  /// [result] 必须是可 `jsonEncode` 的 Map；`action` 同步执行（单写者 SQLite 事务内）。
  CommandOutcome execute({
    required String principalId,
    required String reqId,
    required Map<String, dynamic> Function() action,
  }) {
    if (principalId.trim().isEmpty) {
      throw ArgumentError.value(principalId, 'principalId', '不能为空');
    }
    if (reqId.trim().isEmpty) {
      throw ArgumentError.value(reqId, 'reqId', '不能为空');
    }
    return db.transaction(() {
      final rows = db.raw.select(
        'SELECT result_json FROM command_dedupe '
        'WHERE principal_id = ? AND req_id = ?',
        <Object?>[principalId, reqId],
      );
      if (rows.isNotEmpty) {
        final raw = rows.first['result_json'] as String;
        final decoded = jsonDecode(raw);
        final result = decoded is Map
            ? Map<String, dynamic>.from(decoded)
            : <String, dynamic>{};
        return CommandOutcome(result: result, replayed: true);
      }
      final result = action();
      // 先编码再写库：不可序列化结果直接抛错并回滚副作用。
      final encoded = jsonEncode(result);
      db.raw.execute(
        'INSERT INTO command_dedupe (principal_id, req_id, result_json, created_at) '
        'VALUES (?, ?, ?, ?)',
        <Object?>[principalId, reqId, encoded, _nowMs()],
      );
      return CommandOutcome(result: result, replayed: false);
    });
  }

  /// 清理过期缓存，返回删除行数。
  int prune({Duration? maxAge}) {
    final cutoff = _nowMs() - (maxAge ?? ttl).inMilliseconds;
    return db.transaction(() {
      db.raw.execute(
        'DELETE FROM command_dedupe WHERE created_at < ?',
        <Object?>[cutoff],
      );
      return db.raw.updatedRows;
    });
  }

  /// 当前缓存条数（测试/诊断用）。
  int count() {
    final rows = db.raw.select('SELECT COUNT(*) AS c FROM command_dedupe');
    return rows.first['c'] as int;
  }
}
