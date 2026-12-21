import 'dart:math';

import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'diary_meta_database.dart';
import 'diary_topic_variables.dart';

/// 主题的一条记录：带日期的备注 + 各变量的数值。
///
/// 数值只按变量稳定 id 存，且统一用固定精度 micros（×10^4）保存，
/// 与变量"当前小数位"解耦：改变量 precision 不会改写历史记录。
class DiaryTopicRecord {
  const DiaryTopicRecord({
    required this.id,
    required this.topicId,
    required this.dateKey,
    required this.note,
    required this.values,
    required this.createdAt,
    required this.updatedAt,
  });

  final String id;
  final String topicId;

  /// `YYYY-MM-DD`，记录归属日期；只用于展示与排序，不要求当天有日记。
  final String dateKey;

  final String note;

  /// 变量 id → micros（真实值 × 10^4）。
  final Map<String, int> values;

  final DateTime createdAt;
  final DateTime updatedAt;

  DiaryTopicRecord copyWith({
    String? dateKey,
    String? note,
    Map<String, int>? values,
    DateTime? updatedAt,
  }) {
    return DiaryTopicRecord(
      id: id,
      topicId: topicId,
      dateKey: dateKey ?? this.dateKey,
      note: note ?? this.note,
      values: values ?? this.values,
      createdAt: createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
    );
  }

  static DiaryTopicRecord fromMap(
    Map<String, Object?> row,
    Map<String, int> values,
  ) {
    return DiaryTopicRecord(
      id: row['id'] as String,
      topicId: row['topic_id'] as String,
      dateKey: row['date_key'] as String,
      note: (row['note'] as String?) ?? '',
      values: values,
      createdAt: DateTime.fromMillisecondsSinceEpoch(row['created_at'] as int),
      updatedAt: DateTime.fromMillisecondsSinceEpoch(row['updated_at'] as int),
    );
  }
}

/// 主题记录表的唯一入口。
///
/// `topic_records` 是记录真相，`topic_record_values` 按 `record_id + variable_id`
/// 存数值。两者都只在数据库里，不写进任何 Markdown。
class DiaryTopicRecordRepository {
  DiaryTopicRecordRepository(this._metaDb);

  final DiaryMetaDatabase _metaDb;
  final Random _random = Random.secure();

  static const String idPrefix = 'tr_';

  Future<Database> get database => _metaDb.database;

  /// 某主题的全部记录，按日期倒序、同一天按创建时间倒序。
  Future<List<DiaryTopicRecord>> recordsFor(String topicId) async {
    final db = await database;
    final rows = await db.query(
      'topic_records',
      where: 'topic_id = ?',
      whereArgs: [topicId],
      orderBy: 'date_key DESC, created_at DESC',
    );
    if (rows.isEmpty) {
      return const [];
    }
    final values = await _valuesFor(
      rows.map((row) => row['id'] as String).toList(),
    );
    return [
      for (final row in rows)
        DiaryTopicRecord.fromMap(row, values[row['id']] ?? const {}),
    ];
  }

  Future<int> countFor(String topicId) async {
    final db = await database;
    final rows = await db.rawQuery(
      'SELECT COUNT(*) AS c FROM topic_records WHERE topic_id = ?',
      [topicId],
    );
    return (rows.first['c'] as int?) ?? 0;
  }

  /// 当前值汇总：变量 id → micros。
  Future<Map<String, int>> sumFor(String topicId) async {
    final db = await database;
    final rows = await db.rawQuery(
      '''
      SELECT v.variable_id AS variable_id, SUM(v.value) AS total
      FROM topic_record_values v
      JOIN topic_records r ON r.id = v.record_id
      WHERE r.topic_id = ?
      GROUP BY v.variable_id
      ''',
      [topicId],
    );
    return {
      for (final row in rows)
        (row['variable_id'] as String): (row['total'] as int?) ?? 0,
    };
  }

  Future<DiaryTopicRecord> add({
    required String topicId,
    required String dateKey,
    String note = '',
    Map<String, int> values = const {},
  }) async {
    final now = DateTime.now();
    final record = DiaryTopicRecord(
      id: _newId(idPrefix),
      topicId: topicId,
      dateKey: dateKey,
      note: note.trim(),
      values: Map<String, int>.of(values),
      createdAt: now,
      updatedAt: now,
    );
    final db = await database;
    await db.transaction((txn) async {
      await txn.insert('topic_records', {
        'id': record.id,
        'topic_id': topicId,
        'date_key': dateKey,
        'note': record.note,
        'created_at': now.millisecondsSinceEpoch,
        'updated_at': now.millisecondsSinceEpoch,
      });
      await _replaceValues(txn, record.id, record.values);
    });
    return record;
  }

  Future<void> update(
    String id, {
    required String dateKey,
    required String note,
    required Map<String, int> values,
  }) async {
    final db = await database;
    await db.transaction((txn) async {
      await txn.update(
        'topic_records',
        {
          'date_key': dateKey,
          'note': note.trim(),
          'updated_at': DateTime.now().millisecondsSinceEpoch,
        },
        where: 'id = ?',
        whereArgs: [id],
      );
      await _replaceValues(txn, id, values);
    });
  }

  Future<void> delete(String id) async {
    final db = await database;
    await db.transaction((txn) async {
      await txn.delete(
        'topic_record_values',
        where: 'record_id = ?',
        whereArgs: [id],
      );
      await txn.delete('topic_records', where: 'id = ?', whereArgs: [id]);
    });
  }

  /// 删除某主题的全部记录与数值（主题硬删时调用）。
  Future<void> deleteForTopic(
    String topicId, {
    DatabaseExecutor? executor,
  }) async {
    final exec = executor ?? await database;
    await exec.delete(
      'topic_record_values',
      where: 'record_id IN (SELECT id FROM topic_records WHERE topic_id = ?)',
      whereArgs: [topicId],
    );
    await exec.delete(
      'topic_records',
      where: 'topic_id = ?',
      whereArgs: [topicId],
    );
  }

  Future<Map<String, Map<String, int>>> _valuesFor(
    List<String> recordIds,
  ) async {
    if (recordIds.isEmpty) {
      return const {};
    }
    final db = await database;
    final placeholders = List<String>.filled(recordIds.length, '?').join(',');
    final rows = await db.rawQuery(
      'SELECT record_id, variable_id, value FROM topic_record_values '
      'WHERE record_id IN ($placeholders)',
      recordIds,
    );
    final result = <String, Map<String, int>>{};
    for (final row in rows) {
      final recordId = row['record_id'] as String;
      result.putIfAbsent(
        recordId,
        () => <String, int>{},
      )[row['variable_id'] as String] = (row['value'] as int?) ?? 0;
    }
    return result;
  }

  Future<void> _replaceValues(
    DatabaseExecutor exec,
    String recordId,
    Map<String, int> values,
  ) async {
    await exec.delete(
      'topic_record_values',
      where: 'record_id = ?',
      whereArgs: [recordId],
    );
    for (final entry in values.entries) {
      if (entry.key.trim().isEmpty || entry.value == 0) {
        continue;
      }
      await exec.insert('topic_record_values', {
        'record_id': recordId,
        'variable_id': entry.key,
        'value': entry.value,
      });
    }
  }

  /// 把用户输入的带符号十进制值解析成 micros；非法返回 null。
  static int? parseValue(String raw) => TopicVariables.parseToMicros(raw);

  /// 把 micros 按变量定义格式化。
  static String formatValue(int micros, TopicVariable variable) =>
      TopicVariables.formatMicros(micros, variable.scale, unit: variable.unit);

  String _newId(String prefix) {
    final buffer = StringBuffer(prefix);
    for (var i = 0; i < 8; i++) {
      buffer.write(_random.nextInt(16).toRadixString(16));
    }
    return buffer.toString();
  }
}
