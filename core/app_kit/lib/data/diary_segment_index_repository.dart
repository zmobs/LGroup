import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'diary_meta_database.dart';
import 'diary_segment_markdown.dart';
import 'diary_topic_repository.dart';
import 'diary_topic_variables.dart';

/// Segment 索引里的一条记录。
class IndexedSegment {
  const IndexedSegment({
    required this.dateKey,
    required this.fileName,
    required this.segmentId,
    required this.title,
    required this.status,
    required this.topic,
    required this.tags,
    this.topicId = '',
    this.isGlobal = false,
    this.createdAt,
  });

  final String dateKey;

  /// 碎片的标识文件名（由碎片 id 推出，与平铺/目录形态无关）。
  ///
  /// 它是索引内部的连接键（`segment_tags`、`segment_deltas` 都按它关联），
  /// 不是磁盘路径：碎片升级成目录形态后真实路径会变，这个键保持稳定。
  final String fileName;
  final String segmentId;
  final String title;
  final String status;
  final String topic;

  /// 归属主题的稳定 id；空串表示未归属或主题在库里查不到。
  ///
  /// 旧文件只有名字时，[replaceDay] 会按名查 `topics` 补齐；这是跨天查询
  /// 的推荐键，[topic] 只是名称快照，用于展示与按名兼容查询。
  final String topicId;
  final List<String> tags;

  /// 是否全局 Segment（可跨日期查看与编辑）。
  final bool isGlobal;

  /// Segment 的创建时间（可能为空：旧数据没有记录）。
  final DateTime? createdAt;

  bool get hasStatus => DiarySegmentStatus.hasStatus(status);
  bool get hasTopic => topic.trim().isNotEmpty;
}

/// Segment 的派生索引：标题、状态、话题、标签按天落库。
///
/// Markdown 文件是唯一真相，这张表**随时可以清空重建**。它只回答两类问题：
/// "这个话题下有哪些 Segment"、"哪些 Segment 打了这个标签"，避免逐日回读文件。
/// 索引与文件不一致时以文件为准，重建即可。
class DiarySegmentIndexRepository {
  DiarySegmentIndexRepository(this._metaDatabase);

  final DiaryMetaDatabase _metaDatabase;

  /// 整体替换某一天的索引（先删后插，单事务）。
  Future<void> replaceDay(
    String dateKey,
    Map<String, DiarySegmentBlock> segments,
  ) async {
    final db = await _metaDatabase.database;
    final now = DateTime.now().millisecondsSinceEpoch;
    await db.transaction((txn) async {
      await txn.delete(
        'segment_index',
        where: 'date_key = ?',
        whereArgs: [dateKey],
      );
      await txn.delete(
        'segment_tags',
        where: 'date_key = ?',
        whereArgs: [dateKey],
      );
      await txn.delete(
        'segment_deltas',
        where: 'date_key = ?',
        whereArgs: [dateKey],
      );
      // 主题 id/名称一次取出：本批碎片可能还写着旧式名字，要按名补上 id。
      final topicRows = await txn.query('topics', columns: ['id', 'name']);
      final topicIdByName = <String, String>{};
      final topicNameById = <String, String>{};
      for (final row in topicRows) {
        final id = row['id'] as String;
        final name = row['name'] as String;
        topicIdByName[name.toLowerCase()] = id;
        topicNameById[id] = name;
      }
      for (final entry in segments.entries) {
        final block = entry.value;
        final topic = _resolveTopic(block, topicIdByName, topicNameById);
        await txn.insert('segment_index', {
          'date_key': dateKey,
          'file_name': entry.key,
          'segment_id': block.id,
          'title': block.title,
          'status': block.status,
          'topic': topic.name,
          'topic_id': topic.id,
          'is_global': block.isGlobal ? 1 : 0,
          'created_at': block.createdAt?.millisecondsSinceEpoch,
          'updated_at': now,
        }, conflictAlgorithm: ConflictAlgorithm.replace);
        for (final tag in block.tags) {
          await txn.insert('segment_tags', {
            'date_key': dateKey,
            'file_name': entry.key,
            'tag': tag,
          }, conflictAlgorithm: ConflictAlgorithm.replace);
        }
        // 增量按固定精度落索引，展示时再按变量定义的 scale 转换。
        if (block.hasDeltas) {
          for (final part in block.deltas.split(',')) {
            final pieces = part.split(':');
            if (pieces.length != 2) {
              continue;
            }
            final micros = TopicVariables.parseToMicros(pieces[1].trim());
            if (micros == null) {
              continue;
            }
            await txn.insert('segment_deltas', {
              'date_key': dateKey,
              'file_name': entry.key,
              'var_name': pieces[0].trim(),
              'value': micros,
            }, conflictAlgorithm: ConflictAlgorithm.replace);
          }
        }
      }
    });
  }

  /// 主题改名后刷新派生索引里的展示名。
  ///
  /// 只改 `segment_index.topic`（展示用名称快照），不动碎片文件与 `topic_id`；
  /// 旧式按名字归属、`topic_id` 为空的行按 [previousName] 兜底一起改。
  /// 返回受影响行数。
  Future<int> refreshTopicName(
    String topicId,
    String name, {
    String? previousName,
  }) async {
    final trimmed = name.trim();
    if (topicId.isEmpty || trimmed.isEmpty) {
      return 0;
    }
    final db = await _metaDatabase.database;
    final now = DateTime.now().millisecondsSinceEpoch;
    var changed = await db.rawUpdate(
      'UPDATE segment_index SET topic = ?, updated_at = ? WHERE topic_id = ?',
      [trimmed, now, topicId],
    );
    final old = previousName?.trim() ?? '';
    if (old.isNotEmpty && old.toLowerCase() != trimmed.toLowerCase()) {
      changed += await db.rawUpdate(
        'UPDATE segment_index SET topic = ?, updated_at = ? '
        "WHERE topic_id = '' AND topic = ? COLLATE NOCASE",
        [trimmed, now, old],
      );
    }
    return changed;
  }

  Future<void> deleteDay(String dateKey) async {
    final db = await _metaDatabase.database;
    await db.transaction((txn) async {
      await txn.delete(
        'segment_index',
        where: 'date_key = ?',
        whereArgs: [dateKey],
      );
      await txn.delete(
        'segment_tags',
        where: 'date_key = ?',
        whereArgs: [dateKey],
      );
      await txn.delete(
        'segment_deltas',
        where: 'date_key = ?',
        whereArgs: [dateKey],
      );
    });
  }

  /// 清空整张索引。重建前调用，或在检测到索引不可信时使用。
  ///
  /// 只清三张**派生**表。`topics` / `topic_variables` 是主题的唯一真相
  /// （见 doc/diary-topic-entity.md），绝不能跟着索引一起清。
  Future<void> clear() async {
    final db = await _metaDatabase.database;
    await db.transaction((txn) async {
      await txn.delete('segment_index');
      await txn.delete('segment_tags');
      await txn.delete('segment_deltas');
    });
  }

  Future<int> count() async {
    final db = await _metaDatabase.database;
    final rows = await db.rawQuery('SELECT count(*) AS c FROM segment_index');
    return (rows.first['c'] as int?) ?? 0;
  }

  /// 某一天的索引记录，按文件名排序。
  Future<List<IndexedSegment>> forDay(String dateKey) async {
    final db = await _metaDatabase.database;
    final rows = await db.query(
      'segment_index',
      where: 'date_key = ?',
      whereArgs: [dateKey],
      orderBy: 'file_name ASC',
    );
    return _withTags(rows);
  }

  /// 打了某个标签的 Segment，按日期倒序。
  Future<List<IndexedSegment>> byTag(String tagName) async {
    final db = await _metaDatabase.database;
    final rows = await db.rawQuery(
      'SELECT i.* FROM segment_index i '
      'JOIN segment_tags t ON t.date_key = i.date_key '
      'AND t.file_name = i.file_name '
      'WHERE t.tag = ? COLLATE NOCASE '
      'ORDER BY i.date_key DESC, i.file_name ASC',
      [tagName],
    );
    return _withTags(rows);
  }

  /// 归属某主题的 Segment（主题时间线）。
  ///
  /// [topicKey] 用主题 id（`tp_xxx`）按 `topic_id` 查；传旧式名字时退回按
  /// `topic` 名称查（大小写不敏感），兼容迁移前的文件与未建主题的孤儿归属。
  ///
  /// 排序键是「日期 + 当天创建时刻」：`created_at` 记录到毫秒，同一天里的
  /// 多个 Segment 才能按创建先后排列，而不是退化成按文件名（随机 id）排序。
  /// 旧数据没有 `created` 时按 SQLite 默认的 NULL 顺序排，视为当天最早。
  Future<List<IndexedSegment>> byTopic(
    String topicKey, {
    bool newestFirst = true,
  }) async {
    final key = topicKey.trim();
    if (key.isEmpty) {
      return const [];
    }
    final db = await _metaDatabase.database;
    final direction = newestFirst ? 'DESC' : 'ASC';
    final byId = key.startsWith(DiaryTopicRepository.idPrefix);
    final rows = await db.query(
      'segment_index',
      where: byId ? 'topic_id = ?' : 'topic = ? COLLATE NOCASE',
      whereArgs: [key],
      orderBy: 'date_key $direction, created_at $direction, file_name ASC',
    );
    return _withTags(rows);
  }

  /// 某主题下各变量的累计值，键是变量名，值是固定精度的 micros（×10^4）。
  ///
  /// [topicKey] 为 id 时按 `topic_id` 关联；为旧式名字时按名称快照关联，
  /// 与 [byTopic] 的兼容口径一致。
  /// 展示时用 TopicVariables.formatMicros 按变量 scale 转换。
  /// 索引缺失时返回空 map，调用方回退到逐文件读取。
  Future<Map<String, int>> sumForTopic(String topicKey) async {
    final key = topicKey.trim();
    if (key.isEmpty) {
      return const {};
    }
    final db = await _metaDatabase.database;
    final byId = key.startsWith(DiaryTopicRepository.idPrefix);
    final rows = await db.rawQuery(
      'SELECT d.var_name AS name, SUM(d.value) AS total '
      'FROM segment_deltas d '
      'JOIN segment_index i '
      'ON i.date_key = d.date_key AND i.file_name = d.file_name '
      'WHERE ${byId ? 'i.topic_id = ?' : 'i.topic = ? COLLATE NOCASE'} '
      'GROUP BY d.var_name',
      [key],
    );
    return {
      for (final row in rows)
        row['name'] as String: (row['total'] as int?) ?? 0,
    };
  }

  /// 把碎片的归属解析成 `(id, 名称)`。
  ///
  /// - 已经是 id 且主题存在：取库里的规范名称；
  /// - 已经是 id 但库里没有：保留快照名（没有就保留原文），id 留空；
  /// - 旧式名字：按名查 id，查不到就只留名字，保证 `byTopic(名字)` 仍可用。
  static ({String id, String name}) _resolveTopic(
    DiarySegmentBlock block,
    Map<String, String> idByName,
    Map<String, String> nameById,
  ) {
    final raw = block.topic.trim();
    if (raw.isEmpty) {
      return (id: '', name: '');
    }
    if (raw.startsWith(DiaryTopicRepository.idPrefix)) {
      final name = nameById[raw];
      if (name != null) {
        return (id: raw, name: name);
      }
      final snapshot = block.topicName.trim();
      return (id: '', name: snapshot.isEmpty ? raw : snapshot);
    }
    final id = idByName[raw.toLowerCase()];
    if (id != null) {
      return (id: id, name: nameById[id] ?? raw);
    }
    return (id: '', name: raw);
  }

  Future<List<IndexedSegment>> _withTags(
    List<Map<String, Object?>> rows,
  ) async {
    if (rows.isEmpty) {
      return const [];
    }
    final db = await _metaDatabase.database;
    final tagRows = await db.query('segment_tags');
    final tags = <String, List<String>>{};
    for (final row in tagRows) {
      final key = '${row['date_key']}|${row['file_name']}';
      tags.putIfAbsent(key, () => <String>[]).add(row['tag'] as String);
    }
    return [
      for (final row in rows)
        IndexedSegment(
          dateKey: row['date_key'] as String,
          fileName: row['file_name'] as String,
          segmentId: row['segment_id'] as String,
          title: (row['title'] as String?) ?? '',
          status: (row['status'] as String?) ?? '',
          topic: (row['topic'] as String?) ?? '',
          topicId: (row['topic_id'] as String?) ?? '',
          tags: tags['${row['date_key']}|${row['file_name']}'] ?? const [],
          isGlobal: (row['is_global'] as int?) == 1,
          createdAt: row['created_at'] is int
              ? DateTime.fromMillisecondsSinceEpoch(row['created_at'] as int)
              : null,
        ),
    ];
  }
}
