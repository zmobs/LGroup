import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'diary_meta_database.dart';
import 'diary_variables.dart';

/// 日记变量定义表（`diary_variables`）的唯一入口。
///
/// 变量是全局声明，不归属主题也不归属日记页；名称去空白后大小写不敏感唯一。
class DiaryVariableRepository {
  DiaryVariableRepository(this._metaDb);

  final DiaryMetaDatabase _metaDb;

  Future<Database> get database => _metaDb.database;

  Future<List<DiaryVariable>> list() async {
    final db = await database;
    final rows = await db.query(
      'diary_variables',
      orderBy: 'name COLLATE NOCASE ASC',
    );
    return rows.map(DiaryVariable.fromMap).toList();
  }

  Future<DiaryVariable?> byId(String id) async {
    final db = await database;
    final rows = await db.query(
      'diary_variables',
      where: 'id = ?',
      whereArgs: [id],
      limit: 1,
    );
    return rows.isEmpty ? null : DiaryVariable.fromMap(rows.first);
  }

  Future<DiaryVariable> create({
    required String name,
    String unit = '',
    int scale = 0,
  }) async {
    final trimmed = _validName(name);
    final normalizedUnit = unit.trim();
    final normalizedScale = _validScale(scale);
    final db = await database;
    final existing = await db.query(
      'diary_variables',
      where: 'name = ? COLLATE NOCASE',
      whereArgs: [trimmed],
      limit: 1,
    );
    if (existing.isNotEmpty) {
      throw ArgumentError('变量「$trimmed」已存在');
    }
    final now = DateTime.now();
    final variable = DiaryVariable(
      id: DiaryVariables.newVariableId(),
      name: trimmed,
      unit: normalizedUnit,
      scale: normalizedScale,
      createdAt: now,
      updatedAt: now,
    );
    await db.insert('diary_variables', {
      'id': variable.id,
      'name': variable.name,
      'unit': variable.unit,
      'scale': variable.scale,
      'created_at': now.millisecondsSinceEpoch,
      'updated_at': now.millisecondsSinceEpoch,
    });
    return variable;
  }

  Future<void> update(
    String id, {
    required String name,
    required String unit,
    required int scale,
  }) async {
    final trimmed = _validName(name);
    final normalizedUnit = unit.trim();
    final normalizedScale = _validScale(scale);
    final db = await database;
    final existing = await db.query(
      'diary_variables',
      where: 'name = ? COLLATE NOCASE AND id != ?',
      whereArgs: [trimmed, id],
      limit: 1,
    );
    if (existing.isNotEmpty) {
      throw ArgumentError('变量「$trimmed」已存在');
    }
    final changed = await db.update(
      'diary_variables',
      {
        'name': trimmed,
        'unit': normalizedUnit,
        'scale': normalizedScale,
        'updated_at': DateTime.now().millisecondsSinceEpoch,
      },
      where: 'id = ?',
      whereArgs: [id],
    );
    if (changed == 0) {
      throw ArgumentError('变量不存在：$id');
    }
  }

  /// 删除变量及其全部变化记录（单事务）。
  Future<void> delete(String id) async {
    final db = await database;
    await db.transaction((txn) async {
      await txn.delete(
        'diary_variable_records',
        where: 'variable_id = ?',
        whereArgs: [id],
      );
      await txn.delete('diary_variables', where: 'id = ?', whereArgs: [id]);
    });
  }

  static String _validName(String name) {
    final trimmed = name.trim();
    if (trimmed.isEmpty) {
      throw ArgumentError('变量名不能为空');
    }
    if (trimmed.length > DiaryVariables.maxNameLength) {
      throw ArgumentError('变量名最多 ${DiaryVariables.maxNameLength} 个字');
    }
    if (trimmed.contains(',') || trimmed.contains(':')) {
      throw ArgumentError('变量名不能包含逗号或冒号');
    }
    return trimmed;
  }

  static int _validScale(int scale) {
    if (scale < 0 || scale > DiaryVariables.maxScale) {
      throw ArgumentError('小数位最多 ${DiaryVariables.maxScale} 位');
    }
    return scale;
  }
}

/// 变量变化记录表（`diary_variable_records`）的唯一入口。
///
/// 记录只存日期、增量与备注，不关联日记页；当前值与操作后数值都由增量累加得出。
class DiaryVariableRecordRepository {
  DiaryVariableRecordRepository(this._metaDb);

  final DiaryMetaDatabase _metaDb;

  Future<Database> get database => _metaDb.database;

  /// 某变量的全部记录（最新在前），每条带「操作后数值」。
  Future<List<DiaryVariableRecord>> recordsFor(String variableId) async {
    final variable = await _variableById(variableId);
    if (variable == null) {
      return const <DiaryVariableRecord>[];
    }
    final db = await database;
    final rows = await db.rawQuery(
      '''
      SELECT id, variable_id, date_key, delta_micros, note, created_at
      FROM diary_variable_records
      WHERE variable_id = ?
      ORDER BY date_key ASC, created_at ASC, rowid ASC
      ''',
      [variableId],
    );
    var total = 0;
    final records = <DiaryVariableRecord>[];
    for (final row in rows) {
      final delta = (row['delta_micros'] as int?) ?? 0;
      total += delta;
      records.add(_fromRow(row, variable, total));
    }
    return records.reversed.toList(growable: false);
  }

  /// 某一天发生的全部变量变化（跨变量），供日记界面特殊展示。
  Future<List<DiaryVariableRecord>> recordsOnDate(String dateKey) async {
    final trimmed = dateKey.trim();
    if (trimmed.isEmpty) {
      return const <DiaryVariableRecord>[];
    }
    final variables = await DiaryVariableRepository(_metaDb).list();
    if (variables.isEmpty) {
      return const <DiaryVariableRecord>[];
    }
    final records = <DiaryVariableRecord>[];
    for (final variable in variables) {
      final all = await recordsFor(variable.id);
      for (final record in all) {
        if (record.dateKey == trimmed) {
          records.add(record);
        }
      }
    }
    records.sort((a, b) {
      final byTime = b.createdAt.compareTo(a.createdAt);
      if (byTime != 0) {
        return byTime;
      }
      return b.id.compareTo(a.id);
    });
    return records;
  }

  /// 各变量当前累计值：变量 id → micros。
  Future<Map<String, int>> totalsByVariable() async {
    final db = await database;
    final rows = await db.rawQuery('''
      SELECT variable_id, SUM(delta_micros) AS total
      FROM diary_variable_records
      GROUP BY variable_id
      ''');
    return {
      for (final row in rows)
        (row['variable_id'] as String): (row['total'] as int?) ?? 0,
    };
  }

  Future<int> totalMicrosFor(String variableId) async {
    final db = await database;
    final rows = await db.rawQuery(
      '''
      SELECT SUM(delta_micros) AS total
      FROM diary_variable_records
      WHERE variable_id = ?
      ''',
      [variableId],
    );
    if (rows.isEmpty) {
      return 0;
    }
    return (rows.first['total'] as int?) ?? 0;
  }

  Future<DiaryVariableRecord> add({
    required String variableId,
    required String dateKey,
    required int deltaMicros,
    String note = '',
  }) async {
    final variable = await _requireVariable(variableId);
    final now = DateTime.now();
    final record = DiaryVariableRecord(
      id: DiaryVariables.newRecordId(),
      variableId: variable.id,
      variableName: variable.name,
      unit: variable.unit,
      scale: variable.scale,
      dateKey: dateKey,
      deltaMicros: deltaMicros,
      note: note.trim(),
      createdAt: now,
      totalAfterMicros: deltaMicros,
    );
    final db = await database;
    await db.insert('diary_variable_records', {
      'id': record.id,
      'variable_id': variable.id,
      'date_key': dateKey,
      'delta_micros': deltaMicros,
      'note': record.note,
      'created_at': now.millisecondsSinceEpoch,
    });
    return record;
  }

  Future<void> update(
    String id, {
    required String dateKey,
    required int deltaMicros,
    required String note,
  }) async {
    final db = await database;
    final changed = await db.update(
      'diary_variable_records',
      {'date_key': dateKey, 'delta_micros': deltaMicros, 'note': note.trim()},
      where: 'id = ?',
      whereArgs: [id],
    );
    if (changed == 0) {
      throw ArgumentError('变量记录不存在：$id');
    }
  }

  Future<void> delete(String id) async {
    final db = await database;
    await db.delete('diary_variable_records', where: 'id = ?', whereArgs: [id]);
  }

  Future<DiaryVariable?> _variableById(String id) {
    return DiaryVariableRepository(_metaDb).byId(id);
  }

  Future<DiaryVariable> _requireVariable(String id) async {
    final variable = await _variableById(id);
    if (variable == null) {
      throw ArgumentError('变量不存在：$id');
    }
    return variable;
  }

  static DiaryVariableRecord _fromRow(
    Map<String, Object?> row,
    DiaryVariable variable,
    int totalAfterMicros,
  ) {
    return DiaryVariableRecord(
      id: row['id'] as String,
      variableId: variable.id,
      variableName: variable.name,
      unit: variable.unit,
      scale: variable.scale,
      dateKey: row['date_key'] as String,
      deltaMicros: (row['delta_micros'] as int?) ?? 0,
      note: (row['note'] as String?) ?? '',
      createdAt: DateTime.fromMillisecondsSinceEpoch(
        (row['created_at'] as int?) ?? 0,
      ),
      totalAfterMicros: totalAfterMicros,
    );
  }
}
