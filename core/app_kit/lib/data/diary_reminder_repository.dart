import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../models/diary_reminder.dart';
import 'diary_meta_database.dart';
import 'reminder_repository.dart';

/// 提醒的 SQLite 读写（旧路径，测试与尚未迁移的宿主持有）。
/// 提醒以数据库为唯一数据源，这里是 [ReminderRepository] 的 SQLite 实现。
class DiaryReminderRepository implements ReminderRepository {
  DiaryReminderRepository(this._metaDatabase);

  final DiaryMetaDatabase _metaDatabase;

  @override
  Future<List<DiaryReminder>> loadAll() async {
    final db = await _metaDatabase.database;
    final rows = await db.query('reminders', orderBy: 'scheduled_at ASC');
    return [for (final row in rows) ?DiaryReminder.fromRow(row)];
  }

  Future<DiaryReminder?> byId(String id) async {
    final db = await _metaDatabase.database;
    final rows = await db.query(
      'reminders',
      where: 'id = ?',
      whereArgs: [id],
      limit: 1,
    );
    if (rows.isEmpty) {
      return null;
    }
    return DiaryReminder.fromRow(rows.first);
  }

  @override
  Future<void> insert(DiaryReminder reminder) async {
    final db = await _metaDatabase.database;
    await db.insert(
      'reminders',
      reminder.toRow(),
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  /// 批量导入，编号已存在时保留数据库里的记录（迁移时数据库更新）。
  @override
  Future<void> insertAll(Iterable<DiaryReminder> reminders) async {
    final db = await _metaDatabase.database;
    final batch = db.batch();
    for (final reminder in reminders) {
      batch.insert(
        'reminders',
        reminder.toRow(),
        conflictAlgorithm: ConflictAlgorithm.ignore,
      );
    }
    await batch.commit(noResult: true);
  }

  @override
  Future<void> update(DiaryReminder reminder) async {
    final db = await _metaDatabase.database;
    await db.update(
      'reminders',
      reminder.toRow(),
      where: 'id = ?',
      whereArgs: [reminder.id],
    );
  }

  @override
  Future<void> delete(String id) async {
    final db = await _metaDatabase.database;
    await db.delete('reminders', where: 'id = ?', whereArgs: [id]);
  }

  /// 按状态汇总数量，键为 [DiaryReminder.statusPending] / [DiaryReminder.statusDone]。
  @override
  Future<Map<String, int>> statusCounts() async {
    final db = await _metaDatabase.database;
    final rows = await db.rawQuery(
      'SELECT status, COUNT(*) AS count FROM reminders GROUP BY status',
    );
    return {
      for (final row in rows)
        if (row['status'] is String)
          row['status'] as String: (row['count'] as int?) ?? 0,
    };
  }

  /// 按编号批量取提醒文案，供标签搜索展示提醒标题。
  @override
  Future<Map<String, String>> messagesByIds(Iterable<String> ids) async {
    final unique = ids.toSet().toList();
    if (unique.isEmpty) {
      return const {};
    }
    final db = await _metaDatabase.database;
    final placeholders = List.filled(unique.length, '?').join(',');
    final rows = await db.rawQuery(
      'SELECT id, message FROM reminders WHERE id IN ($placeholders)',
      unique,
    );
    return {
      for (final row in rows) row['id'] as String: row['message'] as String,
    };
  }

  @override
  Future<bool> hasMarker(String key) async {
    final db = await _metaDatabase.database;
    final rows = await db.query(
      'app_meta',
      where: 'key = ?',
      whereArgs: [key],
      limit: 1,
    );
    return rows.isNotEmpty;
  }

  @override
  Future<void> setMarker(String key, String value) async {
    final db = await _metaDatabase.database;
    await db.insert('app_meta', {
      'key': key,
      'value': value,
    }, conflictAlgorithm: ConflictAlgorithm.replace);
  }
}
