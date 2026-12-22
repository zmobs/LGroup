import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../core/design_tokens.dart';
import '../core/file_icons.dart';
import '../core/formatters.dart';
import '../models/library_bucket.dart';
import '../models/library_drag_payload.dart';
import '../models/library_item.dart';
import 'library_drag_feedback.dart';

enum _GridAction { open, reveal, delete }

/// 资料库的网格视图（所有分类共用）。
///
/// 图片直接解码原文件；视频通过 [thumbnailOf] 取系统缩略图，取不到时回退成
/// 类型图标，避免网格里出现空白块。文档 / 附件等非媒体条目显示图标 + 文件名。
/// 导入、删除、移动等编排仍然都在 `LibraryPage`。
class LibraryGrid extends StatelessWidget {
  const LibraryGrid({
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
    this.showBucket = false,
    this.thumbnailOf,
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

  /// 混合视图下在缩略图角上标出所属桶。
  final bool showBucket;

  /// 视频缩略图；为空表示不生成，视频只显示类型图标。
  final Future<Uint8List?> Function(LibraryItem item)? thumbnailOf;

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
    final content = _tileContent(context, item, scheme);
    return Draggable<LibraryDragPayload>(
      data: LibraryDragPayload(dragIds),
      feedback: LibraryDragFeedback(count: dragIds.length),
      childWhenDragging: Opacity(opacity: 0.35, child: content),
      child: content,
    );
  }

  Widget _tileContent(
    BuildContext context,
    LibraryItem item,
    ColorScheme scheme,
  ) {
    final selected = selectedIds.contains(item.id);
    final media = item.isImage || item.isVideo;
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
                media ? _buildMedia(item, scheme) : _buildFile(item, scheme),
                if (selectionMode)
                  Positioned(
                    left: 6,
                    top: 6,
                    child: Checkbox(
                      value: selected,
                      onChanged: (_) => onToggleSelection(item),
                    ),
                  ),
                if (showBucket && media)
                  Positioned(
                    right: 6,
                    top: 6,
                    child: _BucketChip(label: _bucketLabel(item.bucket)),
                  ),
                if (media)
                  Positioned(
                    left: 0,
                    right: 0,
                    bottom: 0,
                    child: _buildMediaCaption(item),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// 媒体块：图片直接解码，视频用系统缩略图，取不到时回退图标。
  Widget _buildMedia(LibraryItem item, ColorScheme scheme) {
    if (item.isImage) {
      return Image.file(
        File(pathOf(item)),
        fit: BoxFit.cover,
        cacheWidth: 480,
        errorBuilder: (context, error, stackTrace) =>
            _buildMediaFallback(item, scheme),
      );
    }
    final loader = thumbnailOf;
    if (item.isVideo && loader != null) {
      return _VideoThumbnail(
        key: ValueKey<String>(item.id),
        item: item,
        loader: loader,
      );
    }
    return _buildMediaFallback(item, scheme);
  }

  Widget _buildMediaFallback(LibraryItem item, ColorScheme scheme) {
    final extension = _extensionLabel(item);
    return ColoredBox(
      color: scheme.surfaceContainerHighest,
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              attachmentIconFor(item.fileName),
              size: 34,
              color: scheme.onSurfaceVariant.withValues(alpha: 0.75),
            ),
            if (extension.isNotEmpty) ...[
              const SizedBox(height: AppSpacing.xs),
              Text(
                extension,
                style: TextStyle(
                  fontSize: AppTextSizes.small,
                  color: scheme.onSurfaceVariant.withValues(alpha: 0.8),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  /// 媒体条目底部：文件名 + 更多操作，叠在一层渐变上保证可读。
  Widget _buildMediaCaption(LibraryItem item) {
    return Container(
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
          colors: [Colors.transparent, Colors.black.withValues(alpha: 0.55)],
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
    );
  }

  /// 非媒体块：图标 + 文件名，不叠渐变，保持浅色底一致。
  Widget _buildFile(LibraryItem item, ColorScheme scheme) {
    return Padding(
      padding: const EdgeInsets.all(AppSpacing.sm),
      child: Column(
        children: [
          Expanded(
            child: Center(
              child: Icon(
                attachmentIconFor(item.fileName),
                size: 34,
                color: scheme.primary.withValues(alpha: 0.8),
              ),
            ),
          ),
          Row(
            children: [
              Expanded(
                child: Text(
                  item.fileName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: AppTextSizes.caption,
                    fontWeight: FontWeight.w600,
                    color: scheme.onSurface,
                  ),
                ),
              ),
              if (showBucket)
                _BucketChip(label: _bucketLabel(item.bucket), compact: true),
              if (!selectionMode)
                _buildTileMenu(item, color: scheme.onSurfaceVariant),
            ],
          ),
          const SizedBox(height: 2),
          Align(
            alignment: Alignment.centerLeft,
            child: Text(
              formatBytes(item.sizeBytes),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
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

  Widget _buildTileMenu(LibraryItem item, {Color? color}) {
    return PopupMenuButton<_GridAction>(
      tooltip: '更多操作',
      padding: EdgeInsets.zero,
      iconSize: 16,
      icon: Icon(Icons.more_horiz_rounded, color: color ?? Colors.white),
      onSelected: (action) {
        switch (action) {
          case _GridAction.open:
            onOpen(item);
          case _GridAction.reveal:
            onReveal(item);
          case _GridAction.delete:
            onDelete(item);
        }
      },
      itemBuilder: (context) {
        final canDelete = canDeleteOf(item);
        return [
          const PopupMenuItem<_GridAction>(
            value: _GridAction.open,
            child: Text('打开'),
          ),
          const PopupMenuItem<_GridAction>(
            value: _GridAction.reveal,
            child: Text('打开所在位置'),
          ),
          PopupMenuItem<_GridAction>(
            value: _GridAction.delete,
            enabled: canDelete,
            child: Text(canDelete ? '删除' : '删除（被日记引用）'),
          ),
        ];
      },
    );
  }
}

String _extensionLabel(LibraryItem item) {
  final extension = item.extension;
  return extension.isEmpty ? '' : extension.toUpperCase();
}

String _bucketLabel(LibraryBucket bucket) => switch (bucket) {
  LibraryBucket.photo => '相册',
  LibraryBucket.video => '视频',
  LibraryBucket.document => '文档',
  LibraryBucket.attachment => '附件',
};

String _durationLabel(int durationMs) {
  final totalSeconds = (durationMs / 1000).round();
  final minutes = totalSeconds ~/ 60;
  final seconds = totalSeconds % 60;
  if (minutes >= 60) {
    final hours = minutes ~/ 60;
    return '$hours:${(minutes % 60).toString().padLeft(2, '0')}:'
        '${seconds.toString().padLeft(2, '0')}';
  }
  return '$minutes:${seconds.toString().padLeft(2, '0')}';
}

/// 视频缩略图：加载中显示占位，失败回退成类型图标；成功后叠一个播放角标。
class _VideoThumbnail extends StatefulWidget {
  const _VideoThumbnail({super.key, required this.item, required this.loader});

  final LibraryItem item;
  final Future<Uint8List?> Function(LibraryItem item) loader;

  @override
  State<_VideoThumbnail> createState() => _VideoThumbnailState();
}

class _VideoThumbnailState extends State<_VideoThumbnail> {
  late Future<Uint8List?> _future;

  @override
  void initState() {
    super.initState();
    _future = widget.loader(widget.item);
  }

  @override
  void didUpdateWidget(covariant _VideoThumbnail oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.item.id != widget.item.id) {
      _future = widget.loader(widget.item);
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return FutureBuilder<Uint8List?>(
      future: _future,
      builder: (context, snapshot) {
        final bytes = snapshot.data;
        return Stack(
          fit: StackFit.expand,
          children: [
            if (bytes != null && bytes.isNotEmpty)
              Image.memory(
                bytes,
                fit: BoxFit.cover,
                gaplessPlayback: true,
                errorBuilder: (context, error, stackTrace) =>
                    _placeholder(scheme),
              )
            else
              _placeholder(scheme),
            const Center(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: Colors.black45,
                  shape: BoxShape.circle,
                ),
                child: Padding(
                  padding: EdgeInsets.all(6),
                  child: Icon(
                    Icons.play_arrow_rounded,
                    size: 22,
                    color: Colors.white,
                  ),
                ),
              ),
            ),
            if (widget.item.durationMs > 0)
              Positioned(
                right: 6,
                bottom: 24,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 5,
                    vertical: 1,
                  ),
                  decoration: BoxDecoration(
                    color: Colors.black54,
                    borderRadius: BorderRadius.circular(AppRadii.xs),
                  ),
                  child: Text(
                    _durationLabel(widget.item.durationMs),
                    style: const TextStyle(
                      fontSize: AppTextSizes.small,
                      color: Colors.white,
                    ),
                  ),
                ),
              ),
          ],
        );
      },
    );
  }

  Widget _placeholder(ColorScheme scheme) {
    return ColoredBox(
      color: scheme.surfaceContainerHighest,
      child: Center(
        child: Icon(
          attachmentIconFor(widget.item.fileName),
          size: 34,
          color: scheme.onSurfaceVariant.withValues(alpha: 0.75),
        ),
      ),
    );
  }
}

class _BucketChip extends StatelessWidget {
  const _BucketChip({required this.label, this.compact = false});

  final String label;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: EdgeInsets.symmetric(horizontal: compact ? 4 : 6, vertical: 1),
      decoration: BoxDecoration(
        color: compact
            ? scheme.secondaryContainer.withValues(alpha: 0.6)
            : Colors.black54,
        borderRadius: BorderRadius.circular(AppRadii.xs),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: AppTextSizes.small,
          color: compact ? scheme.onSecondaryContainer : Colors.white,
        ),
      ),
    );
  }
}
