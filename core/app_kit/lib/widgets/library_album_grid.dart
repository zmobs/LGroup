import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import '../core/design_tokens.dart';
import '../models/library_drag_payload.dart';
import '../models/library_item.dart';
import 'library_drag_feedback.dart';

enum _AlbumAction { open, reveal, delete }

/// 相册空间的网格视图。
///
/// 只负责把 [items] 画成缩略图网格并转发点击/长按/菜单动作，
/// 导入、删除、分组等编排都在 `LibraryPage`。
class LibraryAlbumGrid extends StatelessWidget {
  const LibraryAlbumGrid({
    super.key,
    required this.items,
    required this.pathOf,
    required this.selectedIds,
    required this.selectionMode,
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
  final String Function(LibraryItem item) pathOf;
  final Set<String> selectedIds;
  final bool selectionMode;
  final ValueChanged<LibraryItem> onOpen;
  final ValueChanged<LibraryItem> onReveal;
  final ValueChanged<LibraryItem> onDelete;
  final void Function(LibraryItem item, Offset position) onContextMenu;
  final bool Function(LibraryItem item) canDeleteOf;
  final ValueChanged<LibraryItem> onToggleSelection;
  final ValueChanged<LibraryItem> onLongPressItem;

  /// 拖拽该项时应携带的条目 id：命中多选则整批，否则只有自己。
  final Set<String> Function(LibraryItem item) dragIdsOf;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return GridView.builder(
      padding: const EdgeInsets.only(bottom: AppSpacing.sm),
      gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
        maxCrossAxisExtent: 200,
        mainAxisSpacing: AppSpacing.md,
        crossAxisSpacing: AppSpacing.md,
        childAspectRatio: 1,
      ),
      itemCount: items.length,
      itemBuilder: (context, index) =>
          _buildTile(context, items[index], scheme),
    );
  }

  Widget _buildTile(
    BuildContext context,
    LibraryItem item,
    ColorScheme scheme,
  ) {
    final dragIds = dragIdsOf(item);
    return Draggable<LibraryDragPayload>(
      data: LibraryDragPayload(dragIds),
      feedback: LibraryDragFeedback(count: dragIds.length),
      childWhenDragging: Opacity(
        opacity: 0.35,
        child: _tileContent(context, item, scheme),
      ),
      child: _tileContent(context, item, scheme),
    );
  }

  Widget _tileContent(
    BuildContext context,
    LibraryItem item,
    ColorScheme scheme,
  ) {
    final path = pathOf(item);
    final selected = selectedIds.contains(item.id);
    return GestureDetector(
      onLongPress: () => onLongPressItem(item),
      onSecondaryTapDown: (details) =>
          onContextMenu(item, details.globalPosition),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(AppRadii.md),
        child: Material(
          color: scheme.surfaceContainerHighest,
          child: InkWell(
            onTap: () {
              if (selectionMode) {
                onToggleSelection(item);
              } else {
                onOpen(item);
              }
            },
            child: Stack(
              fit: StackFit.expand,
              children: [
                Image.file(
                  File(path),
                  fit: BoxFit.cover,
                  cacheWidth: 360,
                  errorBuilder: (context, error, stackTrace) =>
                      _buildUnsupported(item, scheme),
                ),
                if (selectionMode)
                  Positioned(
                    left: 6,
                    top: 6,
                    child: Checkbox(
                      value: selected,
                      onChanged: (_) => onToggleSelection(item),
                    ),
                  ),
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 0,
                  child: Container(
                    padding: const EdgeInsets.fromLTRB(
                      AppSpacing.sm,
                      AppSpacing.xs,
                      AppSpacing.xxs,
                      AppSpacing.xs,
                    ),
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [
                          Colors.transparent,
                          Colors.black.withValues(alpha: 0.55),
                        ],
                      ),
                    ),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            item.fileName,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: AppTextSizes.caption,
                              color: Colors.white,
                            ),
                          ),
                        ),
                        if (!selectionMode) _buildTileMenu(item),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildUnsupported(LibraryItem item, ColorScheme scheme) {
    final extension = p.extension(item.fileName).toUpperCase();
    return ColoredBox(
      color: scheme.surfaceContainerHighest,
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.image_not_supported_outlined,
              size: 30,
              color: scheme.onSurfaceVariant.withValues(alpha: 0.7),
            ),
            const SizedBox(height: AppSpacing.xs),
            Text(
              extension.isEmpty ? '无法预览' : '无法预览 $extension',
              style: TextStyle(
                fontSize: AppTextSizes.small,
                color: scheme.onSurfaceVariant.withValues(alpha: 0.8),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildTileMenu(LibraryItem item) {
    return PopupMenuButton<_AlbumAction>(
      tooltip: '更多操作',
      padding: EdgeInsets.zero,
      iconSize: 16,
      icon: const Icon(Icons.more_horiz_rounded, color: Colors.white),
      onSelected: (action) {
        switch (action) {
          case _AlbumAction.open:
            onOpen(item);
          case _AlbumAction.reveal:
            onReveal(item);
          case _AlbumAction.delete:
            onDelete(item);
        }
      },
      itemBuilder: (context) {
        final canDelete = canDeleteOf(item);
        return [
          const PopupMenuItem<_AlbumAction>(
            value: _AlbumAction.open,
            child: Text('打开'),
          ),
          const PopupMenuItem<_AlbumAction>(
            value: _AlbumAction.reveal,
            child: Text('打开所在位置'),
          ),
          PopupMenuItem<_AlbumAction>(
            value: _AlbumAction.delete,
            enabled: canDelete,
            child: Text(canDelete ? '删除' : '删除（被日记引用）'),
          ),
        ];
      },
    );
  }
}
