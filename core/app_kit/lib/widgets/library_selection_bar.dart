import 'package:flutter/material.dart';

import '../core/design_tokens.dart';

/// 资料库批量选择操作条。
class LibrarySelectionBar extends StatelessWidget {
  const LibrarySelectionBar({
    super.key,
    required this.selectedCount,
    required this.onMoveToFolder,
    required this.onDelete,
  });

  final int selectedCount;
  final VoidCallback onMoveToFolder;

  /// 日记引用是只读视图，不能删文件；为空时不显示删除按钮。
  final VoidCallback? onDelete;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      margin: const EdgeInsets.only(bottom: AppSpacing.sm),
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.sm,
        vertical: AppSpacing.xs,
      ),
      decoration: BoxDecoration(
        color: scheme.secondaryContainer.withValues(alpha: 0.45),
        borderRadius: BorderRadius.circular(AppRadii.sm),
      ),
      child: Row(
        children: [
          Text(
            '已选 $selectedCount 个',
            style: TextStyle(
              fontSize: AppTextSizes.small,
              fontWeight: FontWeight.w600,
              color: scheme.onSecondaryContainer,
            ),
          ),
          const Spacer(),
          TextButton.icon(
            onPressed: onMoveToFolder,
            icon: const Icon(Icons.drive_file_move_outline, size: 16),
            label: const Text('移动到文件夹'),
          ),
          if (onDelete != null)
            TextButton.icon(
              onPressed: onDelete,
              icon: const Icon(Icons.delete_outline, size: 16),
              label: const Text('删除'),
            ),
        ],
      ),
    );
  }
}
