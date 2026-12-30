import '../core/app_logger.dart';
import 'diary_repository.dart';
import 'diary_segment_markdown.dart';
import 'diary_topic_repository.dart';

/// 硬删主题：先解除归属，再删主题记录与变量定义，**碎片内容文件不删**。
///
/// 顺序不能反：如果先删主题行，碎片里的 `topic` 会变成指向不存在主题的 id，
/// 中途失败就留下悬空数据。先清归属则可以重跑——第二次扫描不再命中，
/// 数据库删除也是幂等的。
class DiaryTopicDeletion {
  DiaryTopicDeletion({
    required this.repository,
    required this.topicRepository,
    this.onDayChanged,
  });

  final DiaryRepository repository;
  final DiaryTopicRepository topicRepository;

  /// 某天内容被改写后的回调，用于刷新派生索引。
  final Future<void> Function(String dateKey, String content)? onDayChanged;

  Future<DiaryTopicDeletionReport> deleteTopic({
    required String topicId,
    required String topicName,
  }) async {
    var daysChanged = 0;
    var segmentsCleared = 0;

    try {
      for (final dateKey in await repository.entryDates()) {
        final blocks = DiarySegmentMarkdown.splitBlocks(
          await repository.contentFor(dateKey),
        );
        var changed = false;
        var daySegmentsCleared = 0;
        for (final block in blocks) {
          if (block is! DiarySegmentBlock ||
              !_belongsTo(block, topicId, topicName)) {
            continue;
          }
          if (block.topic.isEmpty && block.topicName.isEmpty) {
            continue;
          }
          block.topic = '';
          block.topicName = '';
          daySegmentsCleared++;
          changed = true;
        }
        if (!changed) {
          continue;
        }
        final updated = DiarySegmentMarkdown.joinBlocks(blocks);
        await repository.save(dateKey, updated);
        // 只有写盘成功才计入进度：失败的那一天不能算「已解除归属」。
        daysChanged++;
        segmentsCleared += daySegmentsCleared;
        final callback = onDayChanged;
        if (callback != null) {
          await callback(dateKey, updated);
        }
      }

      await topicRepository.delete(topicId);
    } on DiaryTopicDeletionException {
      rethrow;
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'DiaryTopicDeletion',
        '删除主题失败：$topicId',
        error: error,
        stackTrace: stackTrace,
      );
      // 中途失败时把已完成的进度带出去，调用方可以提示「已解除 N 条、可重试」，
      // 而不是只看到一句失败。顺序保证重跑时不会再命中已清空的归属。
      throw DiaryTopicDeletionException(
        report: DiaryTopicDeletionReport(
          daysChanged: daysChanged,
          segmentsCleared: segmentsCleared,
        ),
        cause: error,
      );
    }
    return DiaryTopicDeletionReport(
      daysChanged: daysChanged,
      segmentsCleared: segmentsCleared,
    );
  }

  /// 归属判定：优先比 id；迁移前的旧式名字按名字兜底（忽略大小写）。
  static bool _belongsTo(
    DiarySegmentBlock block,
    String topicId,
    String topicName,
  ) {
    final raw = block.topic.trim();
    if (raw.isEmpty) {
      return false;
    }
    if (raw == topicId) {
      return true;
    }
    if (raw.startsWith(DiaryTopicRepository.idPrefix)) {
      return false;
    }
    return raw.toLowerCase() == topicName.trim().toLowerCase();
  }
}

/// 一次硬删的结果，供 UI 提示与测试断言。
class DiaryTopicDeletionReport {
  const DiaryTopicDeletionReport({
    this.daysChanged = 0,
    this.segmentsCleared = 0,
  });

  final int daysChanged;
  final int segmentsCleared;

  bool get isEmpty => daysChanged == 0 && segmentsCleared == 0;
}

/// 硬删主题中途失败：带出已完成进度，界面据此提示「已解除 N 条、可重试」。
class DiaryTopicDeletionException implements Exception {
  const DiaryTopicDeletionException({
    required this.report,
    required this.cause,
  });

  final DiaryTopicDeletionReport report;
  final Object cause;

  @override
  String toString() => '删除主题中断：已解除 ${report.segmentsCleared} 条碎片的归属，主题未删除';
}
