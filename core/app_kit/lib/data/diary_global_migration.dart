import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../core/app_logger.dart';
import '../core/formatters.dart';
import 'diary_meta_database.dart';
import 'diary_repository.dart';
import 'diary_segment_markdown.dart';
import 'diary_tag_repository.dart';

/// 把历史 Topic 折叠成全局 Segment：
/// 每个 Topic 生成一个全局 Segment，其下每个 Segment 的纯文字变成一条进展，
/// Topic 上的标签迁移到新 Segment，最后清掉 topics 表与旧关联。
///
/// 用 app_meta 打一次性标记；中途失败不写标记，下次启动继续。
class DiaryGlobalMigration {
  DiaryGlobalMigration({
    required this.repository,
    required this.metaDatabase,
    required this.tagRepository,
    this.onDayChanged,
  });

  static const String markerKey = 'topics_to_global_segments_v1';

  final DiaryRepository repository;
  final DiaryMetaDatabase metaDatabase;
  final DiaryTagRepository tagRepository;

  /// 某天内容被改写后的回调，用于刷新派生索引。
  final Future<void> Function(String dateKey, String content)? onDayChanged;

  Future<int> run() async {
    if (await metaDatabase.readMeta(markerKey) == '1') {
      return 0;
    }
    final db = await metaDatabase.database;
    final topicRows = await db.query('topics', orderBy: 'created_at ASC');
    if (topicRows.isEmpty) {
      await metaDatabase.writeMeta(markerKey, '1');
      return 0;
    }

    // 一次性读入所有日期，避免每个话题都重扫磁盘。
    final dayContents = <String, String>{};
    for (final dateKey in await repository.entryDates()) {
      dayContents[dateKey] = await repository.contentFor(dateKey);
    }
    final todayKey = formatDateKey(DateTime.now());
    var migrated = 0;

    for (final row in topicRows) {
      final topicId = row['id'] as String;
      final topicName = (row['name'] as String).trim();
      if (topicName.isEmpty) {
        continue;
      }
      final lowerName = topicName.toLowerCase();
      final tagNames = await _tagNamesForTopic(db, topicId);
      final logs = <DiarySegmentLog>[];
      final changedDays = <String>[];

      for (final entry in dayContents.entries) {
        final kept = <DiaryBlock>[];
        var changed = false;
        for (final block in DiarySegmentMarkdown.splitBlocks(entry.value)) {
          if (block is DiarySegmentBlock &&
              block.topic.trim().toLowerCase() == lowerName) {
            final text = <String>[
              if (block.title.trim().isNotEmpty) block.title.trim(),
              if (block.body.trim().isNotEmpty) block.body.trim(),
            ].join('\n');
            if (text.isNotEmpty) {
              final log = DiarySegmentMarkdown.newSegmentLog(
                time: block.createdAt ?? DateTime.now(),
              );
              log.text = text;
              logs.add(log);
            }
            changed = true;
          } else {
            kept.add(block);
          }
        }
        if (changed) {
          final updated = DiarySegmentMarkdown.joinBlocks(kept);
          dayContents[entry.key] = updated;
          changedDays.add(entry.key);
        }
      }

      // 先把被折叠的日期写回磁盘，再往今天追加新 Segment，避免读到旧内容。
      for (final dateKey in changedDays) {
        await repository.save(dateKey, dayContents[dateKey]!);
      }

      final createdAt = DateTime.fromMillisecondsSinceEpoch(
        (row['created_at'] as int?) ?? DateTime.now().millisecondsSinceEpoch,
      );
      final segment = DiarySegmentMarkdown.newSegment(
        title: topicName,
        global: true,
        tags: tagNames,
        created: createdAt,
      );
      segment.logs.addAll(logs);
      await repository.appendSegment(todayKey, segment);
      dayContents[todayKey] = await repository.contentFor(todayKey);

      // 标签写在 Segment 文件头部（见 newSegment 的 tags 参数），taggings 关联表
      // 已随页模型下线；标签目录由日记页在刷新派生索引时统一登记。
      await db.delete(
        'taggings',
        where: "target_type = 'topic' AND target_id = ?",
        whereArgs: [topicId],
      );
      await db.delete('topics', where: 'id = ?', whereArgs: [topicId]);

      for (final dateKey in changedDays) {
        await _notifyChanged(dateKey, dayContents[dateKey]!);
      }
      await _notifyChanged(todayKey, dayContents[todayKey]!);
      migrated++;
    }

    await db.delete('taggings', where: "target_type = 'topic'");
    await metaDatabase.writeMeta(markerKey, '1');
    AppLogger.instance.info(
      'Diary',
      '历史话题迁移完成：$migrated 个 Topic 已转为全局 Segment',
    );
    return migrated;
  }

  Future<void> _notifyChanged(String dateKey, String content) async {
    final callback = onDayChanged;
    if (callback != null) {
      await callback(dateKey, content);
    }
  }

  Future<List<String>> _tagNamesForTopic(Database db, String topicId) async {
    final rows = await db.rawQuery(
      'SELECT tc.name AS name FROM taggings tg '
      'JOIN tag_catalog tc ON tc.id = tg.tag_id '
      "WHERE tg.target_type = 'topic' AND tg.target_id = ? "
      'ORDER BY tc.name COLLATE NOCASE ASC',
      [topicId],
    );
    return [for (final row in rows) row['name'] as String];
  }
}
