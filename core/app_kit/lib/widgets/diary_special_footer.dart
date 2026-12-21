import 'package:flutter/material.dart';

import '../core/file_icons.dart';
import '../core/formatters.dart';
import '../data/diary_attachment_markdown.dart';
import '../models/diary_reminder.dart';
import '../core/design_tokens.dart';

/// 编辑区底部的只读区：提醒和资料库引用固定在这里，不参与正文编辑。
class DiarySpecialFooter extends StatelessWidget {
  const DiarySpecialFooter({
    super.key,
    required this.dateKey,
    this.createdReminders = const [],
    required this.referenceLines,
    required this.onOpenTarget,
  });

  final String dateKey;

  /// 当天创建、触发日在其它日期的提醒，作为只读记录展示。
  final List<DiaryReminder> createdReminders;
  final List<String> referenceLines;
  final ValueChanged<String> onOpenTarget;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final references = <AttachmentReferenceLine>[];
    for (final line in referenceLines) {
      final reference = DiaryAttachmentMarkdown.parseReferenceLine(line);
      if (reference != null) {
        references.add(reference);
      }
    }

    return Container(
      color: scheme.surfaceContainerHigh.withValues(alpha: 0.35),
      padding: const EdgeInsets.fromLTRB(20, 10, 20, 10),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(Icons.push_pin_outlined, size: 15, color: scheme.tertiary),
              const SizedBox(width: 6),
              Text(
                '提醒与引用',
                style: TextStyle(
                  fontSize: AppTextSizes.body,
                  fontWeight: FontWeight.w700,
                  color: scheme.onSurface,
                ),
              ),
              const SizedBox(width: 6),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                decoration: BoxDecoration(
                  color: scheme.tertiary.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(3),
                ),
                child: Text(
                  '只读',
                  style: TextStyle(
                    fontSize: AppTextSizes.caption,
                    fontWeight: FontWeight.w700,
                    color: scheme.tertiary,
                  ),
                ),
              ),
              const Spacer(),
              Text(
                '在右侧面板中管理',
                style: TextStyle(
                  fontSize: AppTextSizes.caption,
                  color: scheme.onSurfaceVariant.withValues(alpha: 0.6),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 150),
            child: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (final reminder in createdReminders)
                    _buildCreatedReminderRow(reminder, scheme),
                  if (createdReminders.isNotEmpty && references.isNotEmpty)
                    const SizedBox(height: 6),
                  for (final reference in references)
                    _buildReferenceRow(reference, scheme),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildCreatedReminderRow(DiaryReminder reminder, ColorScheme scheme) {
    final scheduled = reminder.scheduledAt;
    final scheduledText =
        '${scheduled.month}月${scheduled.day}日 '
        '${twoDigits(scheduled.hour)}:${twoDigits(scheduled.minute)}';
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.add_alarm_outlined, size: 15, color: scheme.tertiary),
          const SizedBox(width: 8),
          Text(
            '已添加提醒',
            style: TextStyle(
              fontSize: AppTextSizes.small,
              fontWeight: FontWeight.w700,
              color: scheme.tertiary,
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              reminder.message,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: AppTextSizes.small,
                color: scheme.onSurface,
              ),
            ),
          ),
          const SizedBox(width: 8),
          Tooltip(
            message: '提醒将于 $scheduledText 触发',
            child: Text(
              scheduledText,
              style: TextStyle(
                fontSize: AppTextSizes.small,
                color: scheme.onSurfaceVariant.withValues(alpha: 0.7),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildReferenceRow(
    AttachmentReferenceLine reference,
    ColorScheme scheme,
  ) {
    return Align(
      alignment: Alignment.centerLeft,
      child: TextButton.icon(
        onPressed: () => onOpenTarget(reference.target),
        style: TextButton.styleFrom(
          padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 2),
          minimumSize: const Size(0, 28),
          visualDensity: VisualDensity.compact,
          alignment: Alignment.centerLeft,
        ),
        icon: Icon(
          attachmentIconFor(reference.label),
          size: 15,
          color: scheme.primary,
        ),
        label: Text(
          reference.label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontSize: AppTextSizes.small),
        ),
      ),
    );
  }
}
