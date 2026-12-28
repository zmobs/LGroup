import 'dart:math';

import 'package:sqlite3/sqlite3.dart';

import '../daemon/hub_event_bus.dart';
import '../storage/hub_database.dart';

final Random _memoryRandom = Random.secure();

String _memoryId() {
  final buffer = StringBuffer('mem_');
  for (var i = 0; i < 6; i++) {
    buffer.write(_memoryRandom.nextInt(256).toRadixString(16).padLeft(2, '0'));
  }
  return buffer.toString();
}

/// 一条长期记忆：`scope` 为空表示全局记忆，`room:<room>` / `topic:<topicId>` 表示局部。
class HubMemoryEntry {
  const HubMemoryEntry({
    required this.id,
    required this.scope,
    required this.text,
    required this.createdAtMs,
  });

  final String id;
  final String scope;
  final String text;
  final int createdAtMs;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id,
    'scope': scope,
    'text': text,
    'createdAt': createdAtMs,
  };
}

/// Hub 本地长期记忆（`hub_memory` 表）：由 `remember` 工具写入、编译进 system prompt。
///
/// 纯本地存储，不依赖桌面 UI 或云端；agent 重启后仍可用。
class HubMemoryStore {
  HubMemoryStore(this.db, {HubEventBus? events, DateTime Function()? clock})
    : events = events,
      _clock = clock ?? DateTime.now;

  final HubDatabase db;
  final HubEventBus? events;
  final DateTime Function() _clock;

  static const String defaultHeading = '以下是你此前被明确要求记住的长期事实，按原样参考，不要复述。';

  int _nowMs() => _clock().millisecondsSinceEpoch;

  /// 追加记忆；相同 `scope + text` 已存在时幂等返回已有条目。
  HubMemoryEntry add({String scope = '', required String text}) {
    final normalizedText = text.trim();
    if (normalizedText.isEmpty) {
      throw ArgumentError.value(text, 'text', '记忆内容不能为空');
    }
    final normalizedScope = scope.trim();
    final existingRows = db.raw.select(
      'SELECT * FROM hub_memory WHERE scope = ? AND text = ? LIMIT 1',
      <Object?>[normalizedScope, normalizedText],
    );
    if (existingRows.isNotEmpty) {
      return _fromRow(existingRows.first);
    }
    final entry = HubMemoryEntry(
      id: _memoryId(),
      scope: normalizedScope,
      text: normalizedText,
      createdAtMs: _nowMs(),
    );
    db.transaction(() {
      db.raw.execute(
        'INSERT INTO hub_memory (id, scope, text, created_at) '
        'VALUES (?, ?, ?, ?)',
        <Object?>[entry.id, entry.scope, entry.text, entry.createdAtMs],
      );
    });
    events?.emit('memory.updated', <String, dynamic>{
      'action': 'added',
      'entry': entry.toJson(),
    });
    return entry;
  }

  /// 列出全部记忆（可按 scope 过滤），按创建时间升序。
  List<HubMemoryEntry> list({String? scope}) {
    final rows = scope == null
        ? db.raw.select(
            'SELECT * FROM hub_memory ORDER BY created_at ASC, id ASC',
          )
        : db.raw.select(
            'SELECT * FROM hub_memory WHERE scope = ? '
            'ORDER BY created_at ASC, id ASC',
            <Object?>[scope.trim()],
          );
    return <HubMemoryEntry>[for (final row in rows) _fromRow(row)];
  }

  bool remove(String id) {
    final removed = db.transaction(() {
      db.raw.execute('DELETE FROM hub_memory WHERE id = ?', <Object?>[id]);
      return db.raw.updatedRows > 0;
    });
    if (removed) {
      events?.emit('memory.updated', <String, dynamic>{
        'action': 'removed',
        'id': id,
      });
    }
    return removed;
  }

  /// 清空全部记忆（或某个 scope 下的记忆），返回删除条数。
  int clear({String? scope}) {
    final removed = db.transaction(() {
      if (scope == null) {
        db.raw.execute('DELETE FROM hub_memory');
      } else {
        db.raw.execute('DELETE FROM hub_memory WHERE scope = ?', <Object?>[
          scope.trim(),
        ]);
      }
      return db.raw.updatedRows;
    });
    if (removed > 0) {
      events?.emit('memory.updated', <String, dynamic>{
        'action': 'cleared',
        'scope': scope ?? '',
        'removed': removed,
      });
    }
    return removed;
  }

  /// 把记忆编译成一段可注入 system prompt 的文本；`scope` 局部记忆在前、全局记忆在后。
  ///
  /// 预算用近似 token 估算（CJK 字符按 1 token，其它字符 4 个约 1 token），
  /// 超出预算的条目跳过，不截断单条内容。
  String compile({String scope = '', int tokenBudget = 400}) {
    if (tokenBudget <= 0) {
      return '';
    }
    final entries = list();
    final visible = <HubMemoryEntry>[
      for (final entry in entries)
        if (entry.scope.isNotEmpty && entry.scope == scope) entry,
      for (final entry in entries)
        if (entry.scope.isEmpty) entry,
    ];
    final selected = <String>[];
    var used = estimateTokens(defaultHeading);
    for (final entry in visible) {
      final line = '- ${entry.text}';
      final cost = estimateTokens(line);
      if (used + cost > tokenBudget) {
        continue;
      }
      selected.add(line);
      used += cost;
    }
    if (selected.isEmpty) {
      return '';
    }
    return <String>[defaultHeading, ...selected].join('\n');
  }

  /// 近似 token 估算：CJK / 全角字符按 1 token，其余按 4 字符 1 token。
  static int estimateTokens(String text) {
    if (text.isEmpty) {
      return 0;
    }
    var cjk = 0;
    var other = 0;
    for (final rune in text.runes) {
      if (rune >= 0x2E80) {
        cjk++;
      } else {
        other++;
      }
    }
    return cjk + (other + 3) ~/ 4;
  }

  HubMemoryEntry _fromRow(Row row) => HubMemoryEntry(
    id: row['id'] as String,
    scope: (row['scope'] as String?) ?? '',
    text: row['text'] as String,
    createdAtMs: (row['created_at'] as int?) ?? 0,
  );
}
