import 'diary_segment_markdown.dart';

/// 标签名与正文里 Segment 块之间的同步工具。
///
/// 两个用途：
/// - 把数据库里的标签合并进文件（过渡期迁移）；
/// - 标签改名或删除后，跟着改文件头部里的标签名——文件里存的是**名字**
///   （见方案文档 D4），不改文件就会出现"文件里还是旧名字、目录里已经没有它"。
class DiarySegmentTags {
  DiarySegmentTags._();

  /// 合并两份标签名（忽略大小写去重），先出现的写法优先。
  static List<String> mergeNames(List<String> first, List<String> second) {
    final merged = <String>[];
    final seen = <String>{};
    for (final name in [...first, ...second]) {
      final trimmed = name.trim();
      if (trimmed.isEmpty || !seen.add(trimmed.toLowerCase())) {
        continue;
      }
      merged.add(trimmed);
    }
    return merged;
  }

  /// 标签改名：把所有 Segment 里等于 [oldName] 的标签换成 [newName]。
  ///
  /// 比较忽略大小写（标签目录是 NOCASE），写入统一用 [newName] 的写法。
  static ({String content, bool changed}) renameTag(
    String content,
    String oldName,
    String newName,
  ) {
    final target = oldName.trim();
    final replacement = newName.trim();
    if (target.isEmpty || replacement.isEmpty) {
      return (content: content, changed: false);
    }
    return _rewrite(content, (tags) {
      var changed = false;
      final next = <String>[];
      for (final tag in tags) {
        final mapped = tag.toLowerCase() == target.toLowerCase()
            ? replacement
            : tag;
        if (mapped != tag) {
          changed = true;
        }
        // 改名撞上已有标签时合并成一条，避免出现重复项。
        if (next.any((item) => item.toLowerCase() == mapped.toLowerCase())) {
          changed = true;
          continue;
        }
        next.add(mapped);
      }
      return (tags: next, changed: changed);
    });
  }

  /// 标签被删除：把所有 Segment 里等于 [name] 的标签去掉。
  static ({String content, bool changed}) removeTag(
    String content,
    String name,
  ) {
    final target = name.trim();
    if (target.isEmpty) {
      return (content: content, changed: false);
    }
    return _rewrite(content, (tags) {
      final next = [
        for (final tag in tags)
          if (tag.toLowerCase() != target.toLowerCase()) tag,
      ];
      return (tags: next, changed: next.length != tags.length);
    });
  }

  static ({String content, bool changed}) _rewrite(
    String content,
    ({List<String> tags, bool changed}) Function(List<String> tags) transform,
  ) {
    if (!content.contains('segment:start')) {
      return (content: content, changed: false);
    }
    final blocks = DiarySegmentMarkdown.splitBlocks(content);
    var changed = false;
    for (final block in blocks) {
      if (block is! DiarySegmentBlock || block.tags.isEmpty) {
        continue;
      }
      final result = transform(block.tags);
      if (!result.changed) {
        continue;
      }
      block.tags = result.tags;
      changed = true;
    }
    if (!changed) {
      return (content: content, changed: false);
    }
    return (content: DiarySegmentMarkdown.joinBlocks(blocks), changed: true);
  }

  /// [stored] 是 `segment id → 标签名列表`。
  ///
  /// 返回合并后的正文，以及是否真的发生了改动（没有改动时调用方不必写盘）。
  static ({String content, bool changed}) mergeIntoContent(
    String content,
    Map<String, List<String>> stored,
  ) {
    if (stored.isEmpty || !content.contains('segment:start')) {
      return (content: content, changed: false);
    }

    final blocks = DiarySegmentMarkdown.splitBlocks(content);
    var changed = false;
    for (final block in blocks) {
      if (block is! DiarySegmentBlock) {
        continue;
      }
      final tags = stored[block.id];
      if (tags == null || tags.isEmpty) {
        continue;
      }
      final merged = <String>[...block.tags];
      for (final tag in tags) {
        if (!merged.contains(tag)) {
          merged.add(tag);
          changed = true;
        }
      }
      if (merged.length != block.tags.length) {
        block.tags = merged;
      }
    }
    if (!changed) {
      return (content: content, changed: false);
    }
    return (content: DiarySegmentMarkdown.joinBlocks(blocks), changed: true);
  }
}
