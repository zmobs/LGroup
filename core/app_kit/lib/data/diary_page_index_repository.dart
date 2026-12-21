import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'diary_meta_database.dart';
import 'diary_pages.dart';

/// 页索引里的一条记录。纯派生，可由页文件随时重建。
class IndexedPage {
  const IndexedPage({
    required this.dateKey,
    required this.pageId,
    required this.title,
    required this.status,
    required this.tags,
    this.createdAt,
  });

  final String dateKey;
  final String pageId;
  final String title;
  final String status;
  final List<String> tags;
  final DateTime? createdAt;

  bool get hasStatus => status.trim().isNotEmpty;
}

/// 页的派生索引：标题、状态、标签按天落库。
///
/// Markdown 文件是唯一真相，这张表**随时可以清空重建**。它只回答
/// "哪些页打了这个标签"与按天列出标题，避免逐日回读文件。
class DiaryPageIndexRepository {
  DiaryPageIndexRepository(this._metaDatabase);

  final DiaryMetaDatabase _metaDatabase;

  /// 整体替换某一天的索引（先删后插，单事务）。
  Future<void> replaceDay(String dateKey, List<DiaryPage> pages) async {
    final db = await _metaDatabase.database;
    final now = DateTime.now().millisecondsSinceEpoch;
    await db.transaction((txn) async {
      await txn.delete(
        'page_index',
        where: 'date_key = ?',
        whereArgs: [dateKey],
      );
      await txn.delete(
        'page_tags',
        where: 'date_key = ?',
        whereArgs: [dateKey],
      );
      for (final page in pages) {
        if (page.id.trim().isEmpty) {
          continue;
        }
        await txn.insert('page_index', {
          'date_key': dateKey,
          'page_id': page.id,
          'file_name': page.id,
          'title': page.title,
          'status': page.status,
          'created_at': page.createdAt?.millisecondsSinceEpoch,
          'updated_at': now,
        }, conflictAlgorithm: ConflictAlgorithm.replace);
        final seen = <String>{};
        for (final tag in page.tags) {
          final trimmed = tag.trim();
          if (trimmed.isEmpty || !seen.add(trimmed.toLowerCase())) {
            continue;
          }
          await txn.insert('page_tags', {
            'date_key': dateKey,
            'page_id': page.id,
            'tag': trimmed,
          }, conflictAlgorithm: ConflictAlgorithm.replace);
        }
      }
    });
  }

  Future<void> deleteDay(String dateKey) async {
    final db = await _metaDatabase.database;
    await db.transaction((txn) async {
      await txn.delete(
        'page_index',
        where: 'date_key = ?',
        whereArgs: [dateKey],
      );
      await txn.delete(
        'page_tags',
        where: 'date_key = ?',
        whereArgs: [dateKey],
      );
    });
  }

  /// 只清派生表。`topics` / `topic_variables` / `topic_records` 是主题的唯一
  /// 真相，不得在这里清掉。
  Future<void> clear() async {
    final db = await _metaDatabase.database;
    await db.transaction((txn) async {
      await txn.delete('page_index');
      await txn.delete('page_tags');
    });
  }

  Future<List<IndexedPage>> forDay(String dateKey) async {
    final db = await _metaDatabase.database;
    final rows = await db.query(
      'page_index',
      where: 'date_key = ?',
      whereArgs: [dateKey],
      orderBy: 'created_at ASC, page_id ASC',
    );
    final tags = await _tagsForDay(dateKey);
    return [
      for (final row in rows)
        IndexedPage(
          dateKey: dateKey,
          pageId: row['page_id'] as String,
          title: (row['title'] as String?) ?? '',
          status: (row['status'] as String?) ?? '',
          tags: tags[row['page_id']] ?? const [],
          createdAt: row['created_at'] is int
              ? DateTime.fromMillisecondsSinceEpoch(row['created_at'] as int)
              : null,
        ),
    ];
  }

  /// 按标签跨日期查询（大小写不敏感）。
  Future<List<IndexedPage>> byTag(String tag) async {
    final trimmed = tag.trim();
    if (trimmed.isEmpty) {
      return const [];
    }
    final db = await _metaDatabase.database;
    final rows = await db.rawQuery(
      '''
      SELECT i.date_key, i.page_id, i.title, i.status, i.created_at
      FROM page_index i
      JOIN page_tags t
        ON t.date_key = i.date_key AND t.page_id = i.page_id
      WHERE LOWER(t.tag) = LOWER(?)
      ORDER BY i.date_key DESC, i.created_at ASC, i.page_id ASC
      ''',
      [trimmed],
    );
    final tagsByKey = <String, List<String>>{};
    for (final row in rows) {
      final key = '${row['date_key']}|${row['page_id']}';
      tagsByKey.putIfAbsent(key, () => <String>[]).add(trimmed);
    }
    return [
      for (final row in rows)
        IndexedPage(
          dateKey: row['date_key'] as String,
          pageId: row['page_id'] as String,
          title: (row['title'] as String?) ?? '',
          status: (row['status'] as String?) ?? '',
          tags: tagsByKey['${row['date_key']}|${row['page_id']}'] ?? const [],
          createdAt: row['created_at'] is int
              ? DateTime.fromMillisecondsSinceEpoch(row['created_at'] as int)
              : null,
        ),
    ];
  }

  Future<int> count() async {
    final db = await _metaDatabase.database;
    final rows = await db.rawQuery('SELECT COUNT(*) AS c FROM page_index');
    return (rows.first['c'] as int?) ?? 0;
  }

  Future<Map<String, List<String>>> _tagsForDay(String dateKey) async {
    final db = await _metaDatabase.database;
    final rows = await db.query(
      'page_tags',
      where: 'date_key = ?',
      whereArgs: [dateKey],
    );
    final result = <String, List<String>>{};
    for (final row in rows) {
      final pageId = row['page_id'] as String;
      result.putIfAbsent(pageId, () => <String>[]).add(row['tag'] as String);
    }
    return result;
  }
}
