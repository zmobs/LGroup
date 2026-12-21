import '../core/app_logger.dart';
import '../core/formatters.dart';
import 'diary_meta_database.dart';
import 'diary_repository.dart';
import 'diary_segment_markdown.dart';

/// 把历史"全局 Segment 内嵌的 logs"拆成独立的进展 Segment。
///
/// 这是 doc/diary-topic-progress-model.md Phase 2 的一次性迁移，时序上必须在
/// DiaryGlobalMigration（历史话题 → 带 logs 的全局 Segment）之后跑。
///
/// - 每个主题（global）Segment 的每条 log → 一条独立进展 Segment；
///   `topic` = 主题标题，`created` = log 时间，正文 = log 文本；
///   id 由 log.id 确定性派生，重跑不产生重复文件。
/// - 进展落盘到 log 时间所属的日期（当天日记里多一条引用行，双归属）。
/// - 全部拆完后清空主题 Segment 的 logs，主题只保留标题/正文/变量定义。
///
/// 用 app_meta 一次性标记；中途失败不写标记，下次启动继续。
class DiaryTopicProgressMigration {
  DiaryTopicProgressMigration({
    required this.repository,
    required this.metaDatabase,
    this.onDayChanged,
  });

  static const String markerKey = 'logs_to_topic_progress_v1';

  final DiaryRepository repository;
  final DiaryMetaDatabase metaDatabase;

  /// 某天内容被改写后的回调，用于刷新派生索引。
  final Future<void> Function(String dateKey, String content)? onDayChanged;

  /// 迁移报告：拆出的进展数、清空的主题数、涉及的日期。
  DiaryTopicProgressMigrationReport lastReport =
      const DiaryTopicProgressMigrationReport();

  Future<int> run() async {
    if (await metaDatabase.readMeta(markerKey) == '1') {
      return 0;
    }

    final dates = await repository.entryDates();
    // 一次性读入所有日期，避免每条 log 都重扫磁盘；同时作为幂等去重的基础。
    final dayContents = <String, String>{};
    final existingIds = <String>{};
    for (final dateKey in dates) {
      final content = await repository.contentFor(dateKey);
      dayContents[dateKey] = content;
      for (final block in DiarySegmentMarkdown.splitBlocks(content)) {
        if (block is DiarySegmentBlock) {
          existingIds.add(block.id);
        }
      }
    }

    var progressed = 0;
    var topicsCleared = 0;
    final touchedDates = <String>{};

    for (final dateKey in dates) {
      final blocks = DiarySegmentMarkdown.splitBlocks(dayContents[dateKey]!);
      var clearedThisDay = 0;

      for (final block in blocks) {
        if (block is! DiarySegmentBlock ||
            !block.isGlobal ||
            block.logs.isEmpty) {
          continue;
        }

        final topicTitle = block.title.trim();
        for (final log in block.logs) {
          final text = log.text.trim();
          if (text.isEmpty) {
            continue;
          }
          final derivedId = _idForLog(log.id);
          if (existingIds.contains(derivedId)) {
            // 已迁移过：上一次中途失败留下的进展，跳过即可。
            continue;
          }
          final progress = _progressFromLog(log, derivedId, topicTitle);
          final targetDate = _dateForLog(log, block, dateKey);
          await _appendToDay(targetDate, progress, dayContents);
          existingIds.add(derivedId);
          touchedDates.add(targetDate);
          progressed++;
        }

        clearedThisDay++;
        topicsCleared++;
      }

      if (clearedThisDay > 0) {
        // 进展可能被追加回同一天（例如 log 时间无效、回落到主题创建日期），
        // 所以这里必须基于**最新**内容清空主题 logs；用循环开始时缓存的块列表
        // 写回会把刚追加的进展覆盖掉。
        final latest = DiarySegmentMarkdown.splitBlocks(dayContents[dateKey]!);
        for (final item in latest) {
          if (item is DiarySegmentBlock && item.isGlobal) {
            item.logs.clear();
          }
        }
        final updated = DiarySegmentMarkdown.joinBlocks(latest);
        dayContents[dateKey] = updated;
        await _saveDay(dateKey, updated);
        touchedDates.add(dateKey);
      }
    }

    lastReport = DiaryTopicProgressMigrationReport(
      progressCount: progressed,
      topicCount: topicsCleared,
      dates: touchedDates.toList()..sort(),
    );
    await metaDatabase.writeMeta(markerKey, '1');
    AppLogger.instance.info(
      'Diary',
      '主题进展迁移完成：$topicsCleared 个主题、$progressed 条进展已拆出',
    );
    return progressed;
  }

  /// 往目标日期追加一条进展，并同步内存中的 dayContents（供后续幂等扫描）。
  Future<void> _appendToDay(
    String dateKey,
    DiarySegmentBlock progress,
    Map<String, String> dayContents,
  ) async {
    var current = dayContents[dateKey];
    current ??= (await repository.entryDates()).contains(dateKey)
        ? await repository.contentFor(dateKey)
        : '';
    final blocks = current.trim().isEmpty
        ? <DiaryBlock>[]
        : DiarySegmentMarkdown.splitBlocks(current);
    final updated = DiarySegmentMarkdown.joinBlocks([...blocks, progress]);
    dayContents[dateKey] = updated;
    await _saveDay(dateKey, updated);
  }

  Future<void> _saveDay(String dateKey, String content) async {
    await repository.save(dateKey, content);
    final callback = onDayChanged;
    if (callback != null) {
      await callback(dateKey, content);
    }
  }

  /// 把进展拆成独立 Segment：标题取 log 文本首行，其余为正文。
  DiarySegmentBlock _progressFromLog(
    DiarySegmentLog log,
    String derivedId,
    String topicTitle,
  ) {
    final text = log.text.trim();
    final lines = text.split('\n');
    final rawTitle = lines.first.trim();
    final title = rawTitle.length > 40
        ? '${rawTitle.substring(0, 40)}…'
        : rawTitle;
    final body = lines.length > 1 ? lines.skip(1).join('\n') : '';
    return DiarySegmentBlock(
      id: derivedId,
      title: title,
      body: body,
      topic: topicTitle,
      created: log.time,
    );
  }

  /// 落盘日期：优先 log 时间的日期部分，失败则用主题创建日期，再失败用今天。
  String _dateForLog(
    DiarySegmentLog log,
    DiarySegmentBlock topic,
    String fallbackDate,
  ) {
    final time = log.time;
    final parsed = DateTime.tryParse(time);
    if (parsed != null) {
      return formatDateKey(parsed);
    }
    final createdAt = topic.createdAt;
    if (createdAt != null) {
      return formatDateKey(createdAt);
    }
    return fallbackDate;
  }

  /// 由 log id 派生稳定的 Segment id，保证迁移可重跑不重复。
  static String _idForLog(String logId) {
    final trimmed = logId.trim();
    return trimmed.startsWith('seg_') ? trimmed : 'seg_log_$trimmed';
  }
}

/// 一次迁移的报告，供 UI 提示用户核对。
class DiaryTopicProgressMigrationReport {
  const DiaryTopicProgressMigrationReport({
    this.progressCount = 0,
    this.topicCount = 0,
    this.dates = const [],
  });

  final int progressCount;
  final int topicCount;
  final List<String> dates;

  bool get isEmpty => progressCount == 0 && topicCount == 0;
}
