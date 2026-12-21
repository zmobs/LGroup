import 'package:flutter/material.dart';

import '../core/design_tokens.dart';
import '../models/library_drag_payload.dart';
import '../models/library_group.dart';
import '../models/library_node.dart';

/// 资料库左侧栏：一棵统一的节点树。
///
/// 顶部是三个派生视图（全部 / 日记引用 / 默认文件夹），分隔线下方才是用户文件夹。
/// 视图节点只切换范围，不能重命名/删除；实体文件夹才带操作菜单。
class LibraryFolderRail extends StatelessWidget {
  const LibraryFolderRail({
    super.key,
    required this.nodes,
    required this.selectedNodeId,
    required this.onSelect,
    required this.onCreate,
    required this.onEdit,
    required this.onDelete,
    this.onDropItems,
    this.width = 230,
  });

  final List<LibraryNode> nodes;
  final String selectedNodeId;
  final ValueChanged<LibraryNode> onSelect;
  final VoidCallback onCreate;
  final ValueChanged<LibraryGroup> onEdit;
  final ValueChanged<LibraryGroup> onDelete;

  /// 把拖来的条目移动到该节点对应的文件夹。
  ///
  /// 第二个参数是目标文件夹 id；`null` 表示默认文件夹。为 null 时本栏不接受拖拽。
  final void Function(String? folderId, Set<String> itemIds)? onDropItems;

  final double width;

  /// 只有实体文件夹与默认文件夹能接收文件；派生视图是只读范围。
  bool _canDrop(LibraryNode node) =>
      onDropItems != null && (node.isRealFolder || node.isDefaultFolder);

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    // 分隔线只在第一个实体文件夹前出现一次；没有实体文件夹时不画。
    final folderNodes = nodes
        .where((node) => node.kind == LibraryNodeKind.folder)
        .toList();
    final firstFolderId = folderNodes.isEmpty ? null : folderNodes.first.id;

    return SizedBox(
      width: width,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: ListView(
              padding: const EdgeInsets.only(bottom: AppSpacing.md),
              children: [
                for (final node in nodes) ...[
                  if (node.id == firstFolderId) ...[
                    const SizedBox(height: AppSpacing.sm),
                    Divider(
                      height: 1,
                      color: scheme.outlineVariant.withValues(alpha: 0.4),
                    ),
                    const SizedBox(height: AppSpacing.sm),
                  ],
                  _dropTargetFor(context, node),
                ],
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 0, 4, AppSpacing.xs),
            child: Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: onCreate,
                icon: const Icon(Icons.create_new_folder_outlined, size: 16),
                label: const Text('新建文件夹'),
                style: TextButton.styleFrom(
                  foregroundColor: scheme.primary,
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(
                    horizontal: AppSpacing.sm,
                    vertical: AppSpacing.xs,
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _dropTargetFor(BuildContext context, LibraryNode node) {
    final row = _RailRow(
      icon: _iconFor(node.kind),
      title: node.name,
      subtitle: node.subtitle.isEmpty ? null : node.subtitle,
      badge: node.kind == LibraryNodeKind.diaryView ? '只读' : null,
      count: node.count,
      selected: node.id == selectedNodeId,
      depth: node.depth,
      menu: node.isRealFolder ? _buildFolderMenu(node) : null,
      onTap: () => onSelect(node),
    );
    if (!_canDrop(node)) {
      return row;
    }
    final scheme = Theme.of(context).colorScheme;
    final folderId = node.isDefaultFolder ? null : node.id;
    return DragTarget<LibraryDragPayload>(
      onWillAcceptWithDetails: (details) => details.data.ids.isNotEmpty,
      onAcceptWithDetails: (details) =>
          onDropItems!(folderId, details.data.ids),
      builder: (context, candidate, rejected) {
        final hovering = candidate.isNotEmpty;
        return AnimatedContainer(
          duration: const Duration(milliseconds: 120),
          decoration: hovering
              ? BoxDecoration(
                  color: scheme.primary.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(AppRadii.sm),
                  border: Border.all(color: scheme.primary, width: 1.2),
                )
              : null,
          child: row,
        );
      },
    );
  }

  Widget _buildFolderMenu(LibraryNode node) {
    final folder = node.group;
    if (folder == null) {
      return const SizedBox.shrink();
    }
    return PopupMenuButton<String>(
      tooltip: '文件夹操作',
      padding: EdgeInsets.zero,
      iconSize: 16,
      onSelected: (value) {
        if (value == 'edit') {
          onEdit(folder);
        } else if (value == 'delete') {
          onDelete(folder);
        }
      },
      itemBuilder: (context) => const [
        PopupMenuItem(value: 'edit', child: Text('编辑文件夹')),
        PopupMenuItem(value: 'delete', child: Text('删除文件夹')),
      ],
    );
  }

  IconData _iconFor(LibraryNodeKind kind) {
    return switch (kind) {
      LibraryNodeKind.bucketAll => Icons.inbox_outlined,
      LibraryNodeKind.diaryView => Icons.calendar_month_outlined,
      LibraryNodeKind.defaultFolder => Icons.folder_special_outlined,
      LibraryNodeKind.folder => Icons.folder_outlined,
    };
  }
}

class _RailRow extends StatelessWidget {
  const _RailRow({
    required this.icon,
    required this.title,
    required this.count,
    required this.selected,
    required this.onTap,
    this.subtitle,
    this.badge,
    this.depth = 0,
    this.menu,
  });

  final IconData icon;
  final String title;
  final String? subtitle;
  final String? badge;
  final int count;
  final bool selected;
  final int depth;
  final Widget? menu;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final foreground = selected
        ? scheme.onSecondaryContainer
        : scheme.onSurface;
    return Padding(
      padding: EdgeInsets.only(bottom: 2, left: depth * 12.0),
      child: Material(
        color: selected
            ? scheme.secondaryContainer.withValues(alpha: 0.55)
            : Colors.transparent,
        borderRadius: BorderRadius.circular(AppRadii.sm),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(AppRadii.sm),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(8, 7, 4, 7),
            child: Row(
              children: [
                Icon(
                  icon,
                  size: 16,
                  color: selected ? scheme.primary : scheme.onSurfaceVariant,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Flexible(
                            child: Text(
                              title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: AppTextSizes.body,
                                fontWeight: selected
                                    ? FontWeight.w700
                                    : FontWeight.w500,
                                color: foreground,
                              ),
                            ),
                          ),
                          if (badge != null) ...[
                            const SizedBox(width: 4),
                            _Badge(text: badge!),
                          ],
                        ],
                      ),
                      if (subtitle != null && subtitle!.isNotEmpty)
                        Text(
                          subtitle!,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: AppTextSizes.caption,
                            color: scheme.onSurfaceVariant.withValues(
                              alpha: 0.65,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
                Text(
                  '$count',
                  style: TextStyle(
                    fontSize: AppTextSizes.caption,
                    color: scheme.onSurfaceVariant.withValues(alpha: 0.8),
                  ),
                ),
                ?menu,
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _Badge extends StatelessWidget {
  const _Badge({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest.withValues(alpha: 0.9),
        borderRadius: BorderRadius.circular(AppRadii.xs),
      ),
      child: Text(
        text,
        style: TextStyle(
          fontSize: AppTextSizes.small,
          fontWeight: FontWeight.w600,
          color: scheme.onSurfaceVariant.withValues(alpha: 0.9),
        ),
      ),
    );
  }
}
