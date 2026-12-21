import 'package:flutter/material.dart';

import '../data/diary_segment_markdown.dart';
import '../core/design_tokens.dart';
import 'segment_chips.dart';

/// 只读预览：文本块与 JSON 块按 Markdown 渲染，segment 只显示一行标题。
class DiaryPreview extends StatefulWidget {
  const DiaryPreview({
    super.key,
    required this.text,
    required this.scheme,
    required this.buildMarkdown,
    this.onOpenTopic,
  });

  final String text;
  final ColorScheme scheme;
  final Widget Function(String data) buildMarkdown;

  /// 点击话题卡片标题时回调话题 id，由页面打开话题详情。
  final ValueChanged<String>? onOpenTopic;

  @override
  State<DiaryPreview> createState() => _DiaryPreviewState();
}

class _DiaryPreviewState extends State<DiaryPreview> {
  /// Segment 的展开状态，按 id 记忆；默认沿用 Markdown 里的折叠标记。
  final Map<String, bool> _segmentExpanded = {};

  @override
  Widget build(BuildContext context) {
    final blocks = DiarySegmentMarkdown.splitBlocks(widget.text);
    final children = <Widget>[];
    for (final block in blocks) {
      if (block is DiaryTextBlock) {
        if (block.text.trim().isEmpty) {
          continue;
        }
        children.add(widget.buildMarkdown(block.text));
      } else if (block is DiaryJsonBlock) {
        // 复用序列化逻辑还原围栏（代码含反引号行时围栏会自动加长）。
        children.add(
          widget.buildMarkdown(DiarySegmentMarkdown.joinBlocks([block])),
        );
      } else if (block is DiarySegmentBlock) {
        children.add(_buildSegmentTitle(block));
      }
    }

    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(22, 16, 22, 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: children,
      ),
    );
  }

  /// Segment 卡片：标题行 + 可展开的正文与进展，让预览也能看到完整内容。
  Widget _buildSegmentTitle(DiarySegmentBlock segment) {
    final scheme = widget.scheme;
    final color = switch (segment.status) {
      DiarySegmentStatus.doing => scheme.tertiary,
      DiarySegmentStatus.done => scheme.primary,
      _ => scheme.onSurfaceVariant,
    };
    final icon = switch (segment.status) {
      DiarySegmentStatus.todo => Icons.radio_button_unchecked_rounded,
      DiarySegmentStatus.doing => Icons.timelapse_rounded,
      DiarySegmentStatus.done => Icons.check_circle_rounded,
      _ => Icons.notes_rounded,
    };
    final title = segment.title.trim().isEmpty ? '未命名碎片' : segment.title;
    final meta = [
      if (segment.hasStatus) DiarySegmentStatus.label(segment.status),
    ].join(' · ');
    final expanded = _segmentExpanded[segment.id] ?? !segment.collapsed;

    return Container(
      margin: const EdgeInsets.symmetric(vertical: 6),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHigh.withValues(alpha: 0.35),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: scheme.outlineVariant.withValues(alpha: 0.5)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 4, 4, 4),
            child: Row(
              children: [
                Icon(icon, size: 16, color: color),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: AppTextSizes.bodyLarge,
                      fontWeight: FontWeight.w600,
                      color: scheme.onSurface,
                      decoration: segment.done
                          ? TextDecoration.lineThrough
                          : TextDecoration.none,
                    ),
                  ),
                ),
                if (meta.isNotEmpty)
                  Text(
                    meta,
                    style: TextStyle(
                      fontSize: AppTextSizes.caption,
                      color: scheme.onSurfaceVariant.withValues(alpha: 0.7),
                    ),
                  ),
                IconButton(
                  tooltip: expanded ? '折叠' : '展开',
                  visualDensity: VisualDensity.compact,
                  icon: Icon(
                    expanded
                        ? Icons.expand_more_rounded
                        : Icons.chevron_right_rounded,
                    size: 18,
                    color: scheme.onSurfaceVariant.withValues(alpha: 0.7),
                  ),
                  onPressed: () {
                    setState(() {
                      _segmentExpanded[segment.id] = !expanded;
                    });
                  },
                ),
              ],
            ),
          ),
          if (expanded && segment.body.trim().isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 4),
              child: widget.buildMarkdown(segment.body),
            ),
          if (expanded && segment.hasDeltas)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 4, 12, 6),
              child: SegmentDeltaChips(segment: segment),
            ),
          if (expanded) const SizedBox(height: 6),
        ],
      ),
    );
  }
}
