import 'package:flutter/material.dart';

import '../core/design_tokens.dart';

/// 资料库条目拖拽时跟随指针的反馈卡片。
///
/// 显示「移动 N 项」，多文件拖拽时给出明确数量，避免用户不确定拖了几个。
class LibraryDragFeedback extends StatelessWidget {
  const LibraryDragFeedback({super.key, required this.count});

  final int count;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: scheme.primaryContainer,
      borderRadius: BorderRadius.circular(AppRadii.sm),
      elevation: 3,
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.md,
          vertical: AppSpacing.sm,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.drive_file_move_rounded,
              size: 16,
              color: scheme.onPrimaryContainer,
            ),
            const SizedBox(width: AppSpacing.sm),
            Text(
              '移动 $count 项',
              style: TextStyle(
                fontSize: AppTextSizes.body,
                fontWeight: FontWeight.w600,
                color: scheme.onPrimaryContainer,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
