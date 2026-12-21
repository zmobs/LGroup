import 'package:flutter/material.dart';

import '../core/design_tokens.dart';
import '../models/library_group.dart';
import '../models/library_node.dart';
import '../services/library/library_node_tree.dart';

/// 选择移动目标：返回文件夹 id，或 [libraryDefaultFolderId]；取消返回 null。
Future<String?> showLibraryFolderPicker(
  BuildContext context, {
  required List<LibraryGroup> folders,
  required int itemCount,
}) {
  final entries = LibraryNodeTree.orderedFolders(folders);
  return showDialog<String>(
    context: context,
    builder: (dialogContext) {
      return AlertDialog(
        title: Text(itemCount > 1 ? '移动 $itemCount 个文件到文件夹' : '移动到文件夹'),
        contentPadding: const EdgeInsets.fromLTRB(0, AppSpacing.md, 0, 0),
        content: SizedBox(
          width: 430,
          height: 420,
          child: ListView(
            children: [
              _FolderTargetRow(
                icon: Icons.folder_special_outlined,
                title: LibraryNodeTree.defaultFolderLabel,
                subtitle: '移出文件夹，回到默认文件夹',
                onTap: () =>
                    Navigator.of(dialogContext).pop(libraryDefaultFolderId),
              ),
              const Divider(height: 1),
              for (final entry in entries)
                _FolderTargetRow(
                  icon: Icons.folder_outlined,
                  title: entry.group.name,
                  subtitle: entry.path,
                  indent: entry.depth * 16.0,
                  onTap: () => Navigator.of(dialogContext).pop(entry.group.id),
                ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('取消'),
          ),
        ],
      );
    },
  );
}

class _FolderTargetRow extends StatelessWidget {
  const _FolderTargetRow({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.onTap,
    this.indent = 0,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final double indent;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return ListTile(
      dense: true,
      contentPadding: EdgeInsets.only(
        left: AppSpacing.md + indent,
        right: AppSpacing.md,
      ),
      leading: Icon(icon, size: 18, color: scheme.primary),
      title: Text(
        title,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(fontSize: AppTextSizes.body),
      ),
      subtitle: Text(
        subtitle,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          fontSize: AppTextSizes.small,
          color: scheme.onSurfaceVariant.withValues(alpha: 0.75),
        ),
      ),
      onTap: onTap,
    );
  }
}
