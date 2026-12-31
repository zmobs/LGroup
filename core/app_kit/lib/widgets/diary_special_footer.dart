import 'package:flutter/material.dart';

import '../core/file_icons.dart';
import '../data/diary_attachment_markdown.dart';
import '../core/design_tokens.dart';

/// 编辑区底部的只读区：资料库引用固定在这里，不参与正文编辑。
///
/// 提醒已迁到右侧面板（引用下方），一页可挂多条，由侧栏统一管理。
class DiarySpecialFooter extends StatelessWidget {
  const DiarySpecialFooter({
    super.key,
    required this.dateKey,
    required this.referenceLines,
    required this.onOpenTarget,
  });

  final String dateKey;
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
                '引用',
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
