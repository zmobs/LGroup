import 'diary_repository.dart';
import 'diary_segment_markdown.dart';
import 'diary_topic_repository.dart';

/// 变量改名：把归属某主题的进展里 `deltas` 的键换成新名字。
///
/// 变量定义本身在 `topic_variables` 表，改名由调用方用
/// [DiaryTopicRepository.setVariables] 落库；这个类只负责文件：
/// 逐日扫描归属该主题的碎片，把 `deltas="旧名:值"` 改成 `新名:值`。
///
/// 值为原文照搬，不重新缩放，所以改名不会引入精度损失。支持批量映射
/// （含互换），一次读入、一次写回，不会出现"改到一半撞名"的中间态。
class DiaryTopicVariableRenamer {
  DiaryTopicVariableRenamer({required this.repository, this.onDayChanged});

  final DiaryRepository repository;

  /// 某天内容被改写后的回调，用于刷新派生索引。
  final Future<void> Function(String dateKey, String content)? onDayChanged;

  /// [renames] 是 `旧名 → 新名`。归属判定用 [topicId]；旧式名字归属
  /// （迁移前）用 [topicName] 兜底。
  Future<DiaryVariableRenameReport> renameVariables({
    required String topicId,
    required String topicName,
    required Map<String, String> renames,
  }) async {
    final mapping = {
      for (final entry in renames.entries)
        if (entry.key != entry.value) entry.key: entry.value,
    };
    if (mapping.isEmpty) {
      return const DiaryVariableRenameReport();
    }

    var daysChanged = 0;
    var segmentsChanged = 0;
    var keysRenamed = 0;
    var conflicts = 0;

    for (final dateKey in await repository.entryDates()) {
      final blocks = DiarySegmentMarkdown.splitBlocks(
        await repository.contentFor(dateKey),
      );
      var changed = false;
      for (final block in blocks) {
        if (block is! DiarySegmentBlock ||
            !block.hasDeltas ||
            !_belongsTo(block, topicId, topicName)) {
          continue;
        }
        final result = _rewriteDeltas(block.deltas, mapping);
        if (!result.changed) {
          continue;
        }
        block.deltas = result.value;
        segmentsChanged++;
        keysRenamed += result.renamed;
        conflicts += result.conflicts;
        changed = true;
      }
      if (!changed) {
        continue;
      }
      final updated = DiarySegmentMarkdown.joinBlocks(blocks);
      await repository.save(dateKey, updated);
      daysChanged++;
      final callback = onDayChanged;
      if (callback != null) {
        await callback(dateKey, updated);
      }
    }

    return DiaryVariableRenameReport(
      daysChanged: daysChanged,
      segmentsChanged: segmentsChanged,
      keysRenamed: keysRenamed,
      conflicts: conflicts,
    );
  }

  /// 归属判定：新格式比 id；旧格式（只有名字）忽略大小写比名字。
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

  /// 改写一条 `deltas`。非法片段原样保留；映射后撞名的后者覆盖前者并计数。
  static _RewrittenDeltas _rewriteDeltas(
    String raw,
    Map<String, String> renames,
  ) {
    final entries = <String>[];
    final indexByName = <String, int>{};
    var changed = false;
    var renamed = 0;
    var conflicts = 0;

    for (final part in raw.split(',')) {
      final trimmed = part.trim();
      if (trimmed.isEmpty) {
        continue;
      }
      final pieces = trimmed.split(':');
      if (pieces.length != 2) {
        entries.add(trimmed);
        continue;
      }
      final name = pieces[0].trim();
      final target = renames[name] ?? name;
      if (target != name) {
        changed = true;
        renamed++;
      }
      final entry = '$target:${pieces[1].trim()}';
      final existing = indexByName[target];
      if (existing != null) {
        // 两个旧键映射到同一个新键：保留最后一条，避免出现重复键。
        entries[existing] = entry;
        conflicts++;
        changed = true;
        continue;
      }
      indexByName[target] = entries.length;
      entries.add(entry);
    }

    return _RewrittenDeltas(
      value: entries.join(','),
      changed: changed,
      renamed: renamed,
      conflicts: conflicts,
    );
  }
}

class _RewrittenDeltas {
  const _RewrittenDeltas({
    required this.value,
    required this.changed,
    required this.renamed,
    required this.conflicts,
  });

  final String value;
  final bool changed;
  final int renamed;
  final int conflicts;
}

/// 一次变量改名的结果，供 UI 提示与测试断言。
class DiaryVariableRenameReport {
  const DiaryVariableRenameReport({
    this.daysChanged = 0,
    this.segmentsChanged = 0,
    this.keysRenamed = 0,
    this.conflicts = 0,
  });

  final int daysChanged;
  final int segmentsChanged;
  final int keysRenamed;

  /// 两个旧键映射到同一个新键、发生覆盖的次数。
  final int conflicts;

  bool get isEmpty =>
      daysChanged == 0 && segmentsChanged == 0 && keysRenamed == 0;
}
