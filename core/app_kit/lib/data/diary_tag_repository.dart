import 'dart:math';
import 'dart:ui' show Color;

import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../models/diary_tag_catalog.dart';
import 'diary_meta_database.dart';

/// 标签目录（`tag_catalog`）的唯一入口。
///
/// 标签只打在页上；关联的派生数据在 `page_tags`（由页索引维护，见
/// [DiaryPageIndexRepository]）。这里只负责目录本身：名字、颜色、改名、删除，
/// 以及按标签统计页数。
class DiaryTagRepository {
  DiaryTagRepository(this._metaDb);

  final DiaryMetaDatabase _metaDb;
  final Random _random = Random.secure();

  static const int _defaultColorArgb = 0xFF2196F3;

  Future<Database> get database => _metaDb.database;

  Future<List<DiaryTagCatalogItem>> listTags() async {
    final db = await database;
    final rows = await db.query(
      'tag_catalog',
      orderBy: 'name COLLATE NOCASE ASC',
    );
    return rows.map(DiaryTagCatalogItem.fromMap).toList();
  }

  /// 重名（忽略大小写）时返回已有标签，保证同一标签只有一条目录记录。
  Future<DiaryTagCatalogItem> ensureTag(
    String name, {
    int? colorArgb,
    DatabaseExecutor? executor,
  }) async {
    final trimmed = name.trim();
    if (trimmed.isEmpty) {
      throw ArgumentError.value(name, 'name', '标签名不能为空');
    }
    final exec = executor ?? await database;
    final existing = await exec.query(
      'tag_catalog',
      where: 'LOWER(name) = LOWER(?)',
      whereArgs: [trimmed],
      limit: 1,
    );
    if (existing.isNotEmpty) {
      return DiaryTagCatalogItem.fromMap(existing.first);
    }
    final now = DateTime.now();
    final item = DiaryTagCatalogItem(
      id: _newId('tag_'),
      name: trimmed,
      color: Color(colorArgb ?? _defaultColorArgb),
      createdAt: now,
      updatedAt: now,
    );
    await exec.insert('tag_catalog', item.toMap());
    return item;
  }

  /// 重命名标签。关联按名字存在页文件头部，改名由调用方重写文件。
  Future<void> renameTag(String currentName, String newName) async {
    final from = currentName.trim();
    final to = newName.trim();
    if (to.isEmpty) {
      throw ArgumentError.value(newName, 'newName', '标签名不能为空');
    }
    if (from.toLowerCase() == to.toLowerCase()) {
      // 只改大小写时也要落库，但不需要重名检查。
      final db = await database;
      await db.update(
        'tag_catalog',
        {'name': to, 'updated_at': DateTime.now().millisecondsSinceEpoch},
        where: 'LOWER(name) = LOWER(?)',
        whereArgs: [from],
      );
      return;
    }
    final db = await database;
    final conflict = await db.query(
      'tag_catalog',
      columns: ['id'],
      where: 'LOWER(name) = LOWER(?)',
      whereArgs: [to],
      limit: 1,
    );
    if (conflict.isNotEmpty) {
      throw ArgumentError.value(newName, 'newName', '标签名已存在');
    }
    await db.update(
      'tag_catalog',
      {'name': to, 'updated_at': DateTime.now().millisecondsSinceEpoch},
      where: 'LOWER(name) = LOWER(?)',
      whereArgs: [from],
    );
  }

  /// 修改标签颜色（只影响目录与卡片上的标签颜色，不改正文）。
  Future<void> updateTagColor(String name, int colorArgb) async {
    final db = await database;
    await db.update(
      'tag_catalog',
      {'color': colorArgb, 'updated_at': DateTime.now().millisecondsSinceEpoch},
      where: 'LOWER(name) = LOWER(?)',
      whereArgs: [name.trim()],
    );
  }

  Future<DiaryTagCatalogItem?> getTagByName(String name) async {
    final db = await database;
    final rows = await db.query(
      'tag_catalog',
      where: 'LOWER(name) = LOWER(?)',
      whereArgs: [name.trim()],
      limit: 1,
    );
    if (rows.isEmpty) {
      return null;
    }
    return DiaryTagCatalogItem.fromMap(rows.first);
  }

  /// 删除标签会一并移除它在所有页上的索引，但不会删除页本身。
  Future<void> deleteTag(String tagName) async {
    final trimmed = tagName.trim();
    if (trimmed.isEmpty) {
      return;
    }
    final db = await database;
    await db.transaction((txn) async {
      await txn.delete(
        'page_tags',
        where: 'LOWER(tag) = LOWER(?)',
        whereArgs: [trimmed],
      );
      await txn.delete(
        'tag_catalog',
        where: 'LOWER(name) = LOWER(?)',
        whereArgs: [trimmed],
      );
    });
  }

  /// 各标签的页数（大小写不敏感），供标签工作区展示。
  Future<Map<String, int>> usageCounts() async {
    final db = await database;
    final rows = await db.rawQuery('''
      SELECT c.name AS name, COUNT(t.page_id) AS count
      FROM tag_catalog c
      LEFT JOIN page_tags t ON LOWER(t.tag) = LOWER(c.name)
      GROUP BY c.id
      ORDER BY count DESC, c.name COLLATE NOCASE ASC
      ''');
    return {
      for (final row in rows)
        row['name'] as String: (row['count'] as int?) ?? 0,
    };
  }

  String _newId(String prefix) {
    final buffer = StringBuffer(prefix);
    for (var i = 0; i < 16; i++) {
      buffer.write(_random.nextInt(16).toRadixString(16));
    }
    return buffer.toString();
  }
}
