import 'package:flutter/material.dart';

import '../core/design_tokens.dart';
import '../core/file_icons.dart';
import '../core/formatters.dart';
import '../models/library_drag_payload.dart';
import '../models/library_item.dart';
import 'library_drag_feedback.dart';

enum _FileAction { open, reveal, delete }

/// 资料库的列表视图（视频 / 文档 / 其他文件共用）。
///
/// 只负责把 [items] 画成行并转发点击/长按/菜单动作，
/// 导入、删除、移动等编排都在 `LibraryPage`。
class LibraryFileList extends StatelessWidget {
  const LibraryFileList({
    super.key,
    required this.items,
    required this.selectedIds,
    required this.selectionMode,
    required this.subtitleOf,
    required this.onOpen,
    required this.onReveal,
    required this.onDelete,
    required this.onContextMenu,
    required this.canDeleteOf,
    required this.onToggleSelection,
    required this.onLongPressItem,
    required this.dragIdsOf,
  });

  final List<LibraryItem> items;
  final Set<String> selectedIds;
  final bool selectionMode;

  /// 行副标题：文件夹路径、来源、「引用 N 篇」等由页面决定。
  final String Function(LibraryItem item) subtitleOf;
  final ValueChanged<LibraryItem> onOpen;
  final ValueChanged<LibraryItem> onReveal;
  final ValueChanged<LibraryItem> onDelete;
  final void Function(LibraryItem item, Offset position) onContextMenu;

  /// 被日记引用的条目不能删除，菜单里置灰而不是点完才报错。
  final bool Function(LibraryItem item) canDeleteOf;
  final ValueChanged<LibraryItem> onToggleSelection;
  final ValueChanged<LibraryItem> onLongPressItem;

  /// 拖拽该项时应携带的条目 id：命中多选则整批，否则只有自己。
  final Set<String> Function(LibraryItem item) dragIdsOf;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return ListView.separated(
      padding: const EdgeInsets.only(bottom: AppSpacing.sm),
      itemCount: items.length,
      separatorBuilder: (context, index) => Divider(
        height: 1,
        color: scheme.outlineVariant.withValues(alpha: 0.35),
      ),
      itemBuilder: (context, index) => _buildRow(items[index], scheme),
    );
  }

  Widget _buildRow(LibraryItem item, ColorScheme scheme) {
    final dragIds = dragIdsOf(item);
    return Draggable<LibraryDragPayload>(
      data: LibraryDragPayload(dragIds),
      feedback: LibraryDragFeedback(count: dragIds.length),
      childWhenDragging: Opacity(
        opacity: 0.35,
        child: _rowContent(item, scheme),
      ),
      child: _rowContent(item, scheme),
    );
  }

  Widget _rowContent(LibraryItem item, ColorScheme scheme) {
    final selected = selectedIds.contains(item.id);
    final subtitle = subtitleOf(item);
    return GestureDetector(
      onSecondaryTapDown: (details) =>
          onContextMenu(item, details.globalPosition),
      child: InkWell(
        onTap: () {
          if (selectionMode) {
            onToggleSelection(item);
          } else {
            onOpen(item);
          }
        },
        onLongPress: () => onLongPressItem(item),
        child: Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.sm,
            vertical: AppSpacing.sm,
          ),
          child: Row(
            children: [
              if (selectionMode)
                Checkbox(
                  value: selected,
                  onChanged: (_) => onToggleSelection(item),
                )
              else
                SizedBox(
                  width: 36,
                  child: Icon(
                    attachmentIconFor(item.fileName),
                    size: 21,
                    color: scheme.primary.withValues(alpha: 0.8),
                  ),
                ),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            item.fileName,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: AppTextSizes.body,
                              fontWeight: FontWeight.w600,
                              color: scheme.onSurface,
                            ),
                          ),
                        ),
                      ],
                    ),
                    if (subtitle.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(
                        subtitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: AppTextSizes.caption,
                          color: scheme.onSurfaceVariant.withValues(alpha: 0.7),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: AppSpacing.sm),
              SizedBox(
                width: 82,
                child: Text(
                  formatBytes(item.sizeBytes),
                  textAlign: TextAlign.right,
                  style: TextStyle(
                    fontSize: AppTextSizes.small,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ),
              const SizedBox(width: AppSpacing.sm),
              SizedBox(
                width: 130,
                child: Text(
                  formatDateTime(item.importedTime),
                  textAlign: TextAlign.right,
                  style: TextStyle(
                    fontSize: AppTextSizes.caption,
                    color: scheme.onSurfaceVariant.withValues(alpha: 0.75),
                  ),
                ),
              ),
              if (!selectionMode) _buildRowMenu(item),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildRowMenu(LibraryItem item) {
    return PopupMenuButton<_FileAction>(
      tooltip: '更多操作',
      iconSize: 18,
      padding: EdgeInsets.zero,
      onSelected: (action) {
        switch (action) {
          case _FileAction.open:
            onOpen(item);
          case _FileAction.reveal:
            onReveal(item);
          case _FileAction.delete:
            onDelete(item);
        }
      },
      itemBuilder: (context) {
        final canDelete = canDeleteOf(item);
        return [
          const PopupMenuItem(value: _FileAction.open, child: Text('打开')),
          const PopupMenuItem(value: _FileAction.reveal, child: Text('打开所在位置')),
          PopupMenuItem(
            value: _FileAction.delete,
            enabled: canDelete,
            child: Text(canDelete ? '删除' : '删除（被日记引用）'),
          ),
        ];
      },
    );
  }
}
