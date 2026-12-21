import 'package:flutter/material.dart';

import '../core/app_colors.dart';
import '../core/design_tokens.dart';
import '../data/diary_segment_markdown.dart';

/// 由标签名稳定映射到调色板颜色，让同一个标签在不同地方颜色一致，
/// 且不需要持有标签目录（segment 只存名字，详情页才存颜色）。
Color segmentTagColor(String name) {
  final trimmed = name.trim();
  if (trimmed.isEmpty) {
    return AppColors.tagDefault;
  }
  var hash = 0;
  for (final unit in trimmed.toLowerCase().codeUnits) {
    hash = (hash * 31 + unit) & 0x7fffffff;
  }
  return AppColors.tagPalette[hash % AppColors.tagPalette.length];
}

/// 主题归属 chip：展示一条进展挂在哪个主题下（纯展示）。
class SegmentTopicChip extends StatelessWidget {
  const SegmentTopicChip({super.key, required this.topic});

  final String topic;

  @override
  Widget build(BuildContext context) {
    final name = topic.trim();
    if (name.isEmpty) {
      return const SizedBox.shrink();
    }
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(
        color: scheme.tertiary.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: scheme.tertiary.withValues(alpha: 0.35)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.bookmark_rounded, size: 12, color: scheme.tertiary),
          const SizedBox(width: 4),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 120),
            child: Text(
              name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: AppTextSizes.caption,
                fontWeight: FontWeight.w500,
                color: scheme.tertiary,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// 变量增量 chips：展示一条进展对每个变量贡献的数值。
///
/// 卡片层拿不到主题的变量定义（单位/小数位），所以这里只显示"变量名 数值"，
/// 数值按原文的正负号着色（正=主色，负=错误色）。精确的带单位展示在主题详情里。
class SegmentDeltaChips extends StatelessWidget {
  const SegmentDeltaChips({super.key, required this.segment});

  final DiarySegmentBlock segment;

  @override
  Widget build(BuildContext context) {
    if (!segment.hasDeltas) {
      return const SizedBox.shrink();
    }
    final scheme = Theme.of(context).colorScheme;
    final chips = <Widget>[];
    for (final part in segment.deltas.split(',')) {
      final pieces = part.split(':');
      if (pieces.length != 2) {
        continue;
      }
      final name = pieces[0].trim();
      final raw = pieces[1].trim();
      if (name.isEmpty || raw.isEmpty) {
        continue;
      }
      final negative = raw.startsWith('-');
      final color = negative ? scheme.error : scheme.primary;
      chips.add(
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
          decoration: BoxDecoration(
            color: color.withValues(alpha: 0.1),
            borderRadius: BorderRadius.circular(20),
            border: Border.all(color: color.withValues(alpha: 0.35)),
          ),
          child: Text(
            '$name $raw',
            style: TextStyle(
              fontSize: AppTextSizes.caption,
              fontWeight: FontWeight.w500,
              color: color,
            ),
          ),
        ),
      );
    }
    if (chips.isEmpty) {
      return const SizedBox.shrink();
    }
    return Wrap(spacing: 6, runSpacing: 6, children: chips);
  }
}

/// 标签 chips：展示在标题**下方**那一行，仅在确有标签时才渲染，避免空块也占一行。
///
/// 按名字哈希到调色板着色；纯展示、不可点击——编辑入口统一走 Segment 编辑弹窗。
class SegmentTagsChips extends StatelessWidget {
  const SegmentTagsChips({super.key, required this.segment});

  final DiarySegmentBlock segment;

  @override
  Widget build(BuildContext context) {
    final tags = segment.tags.where((tag) => tag.trim().isNotEmpty).toList();
    if (tags.isEmpty) {
      return const SizedBox.shrink();
    }
    return Wrap(
      spacing: 6,
      runSpacing: 6,
      children: [for (final tag in tags) SegmentTagChip(tag: tag.trim())],
    );
  }
}

/// 单个标签 chip：按名字哈希到调色板着色，保证同一标签在卡片和网格里颜色一致。
///
/// 纯展示、不可点击；放到紧凑容器里时外层可再包一层宽度约束。
class SegmentTagChip extends StatelessWidget {
  const SegmentTagChip({super.key, required this.tag});

  final String tag;

  @override
  Widget build(BuildContext context) {
    final color = segmentTagColor(tag);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.16),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: color.withValues(alpha: 0.45)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.label_rounded, size: 11, color: color),
          const SizedBox(width: 3),
          Flexible(
            child: Text(
              tag,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: AppTextSizes.caption,
                fontWeight: FontWeight.w500,
                color: color,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
