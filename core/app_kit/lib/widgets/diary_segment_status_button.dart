import 'package:flutter/material.dart';

import '../core/design_tokens.dart';
import '../data/diary_segment_markdown.dart';

/// Segment 状态徽标，点击后从 未完成 / 进行中 / 已完成 中选择。
///
/// 已经设置过状态的 Segment 多一项「清除状态」，回到默认的无状态；
/// 状态只是给人看的标记，与到点提醒（`reminders`）无关。
class DiarySegmentStatusButton extends StatelessWidget {
  const DiarySegmentStatusButton({
    super.key,
    required this.status,
    required this.onChanged,
    this.compact = false,
  });

  final String status;
  final ValueChanged<String> onChanged;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final color = _colorFor(scheme, status);
    final badge = Container(
      padding: EdgeInsets.symmetric(
        horizontal: compact ? 6 : 8,
        vertical: compact ? 2 : 4,
      ),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(AppRadii.xs),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(_iconFor(status), size: compact ? 13 : 15, color: color),
          if (!compact) ...[
            const SizedBox(width: 4),
            Text(
              DiarySegmentStatus.label(status),
              style: TextStyle(
                fontSize: AppTextSizes.caption,
                fontWeight: FontWeight.w700,
                color: color,
              ),
            ),
          ],
        ],
      ),
    );
    return PopupMenuButton<String>(
      tooltip: '更新状态',
      onSelected: onChanged,
      padding: EdgeInsets.zero,
      itemBuilder: (context) => [
        for (final value in DiarySegmentStatus.values)
          PopupMenuItem<String>(
            value: value,
            child: Row(
              children: [
                Icon(
                  _iconFor(value),
                  size: 16,
                  color: _colorFor(scheme, value),
                ),
                const SizedBox(width: 8),
                Text(DiarySegmentStatus.label(value)),
                if (value == status) ...[
                  const Spacer(),
                  Icon(Icons.check_rounded, size: 15, color: scheme.primary),
                ],
              ],
            ),
          ),
        if (status.isNotEmpty)
          const PopupMenuItem<String>(
            value: DiarySegmentStatus.none,
            child: Row(
              children: [
                Icon(Icons.remove_circle_outline_rounded, size: 16),
                SizedBox(width: 8),
                Text('清除状态'),
              ],
            ),
          ),
      ],
      child: badge,
    );
  }

  static IconData _iconFor(String status) {
    return switch (status) {
      DiarySegmentStatus.todo => Icons.radio_button_unchecked_rounded,
      DiarySegmentStatus.doing => Icons.timelapse_rounded,
      DiarySegmentStatus.done => Icons.check_circle_rounded,
      _ => Icons.notes_rounded,
    };
  }

  static Color _colorFor(ColorScheme scheme, String status) {
    return switch (status) {
      DiarySegmentStatus.doing => scheme.tertiary,
      DiarySegmentStatus.done => scheme.primary,
      _ => scheme.onSurfaceVariant,
    };
  }
}
