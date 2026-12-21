import 'package:flutter/material.dart';

import '../core/design_tokens.dart';
import '../core/file_icons.dart';
import '../models/library_drag_payload.dart';
import '../models/library_item.dart';
import '../services/library/library_reference_index.dart';
import 'library_drag_feedback.dart';

/// 「日记引用」视图：跨四个分类桶，按最近一次被引用的日期分组。
///
/// 同一条目只出现一次（归到最近引用日），避免多选时同一文件重复出现。
class LibraryDiaryReferenceList extends StatelessWidget {
  const LibraryDiaryReferenceList({
    super.key,
    required this.items,
    required this.references,
    required this.selectedIds,
    required this.selectionMode,
    required this.onOpen,
    required this.onReveal,
    required this.onContextMenu,
    required this.onToggleSelection,
    required this.onLongPressItem,
    required this.dragIdsOf,
  });

  final List<LibraryItem> items;
  final LibraryReferenceIndex references;
  final Set<String> selectedIds;
  final bool selectionMode;
  final ValueChanged<LibraryItem> onOpen;
  final ValueChanged<LibraryItem> onReveal;
  final void Function(LibraryItem item, Offset position) onContextMenu;
  final ValueChanged<LibraryItem> onToggleSelection;
  final ValueChanged<LibraryItem> onLongPressItem;

  /// 拖拽该项时应携带的条目 id：命中多选则整批，否则只有自己。
  final Set<String> Function(LibraryItem item) dragIdsOf;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final sections = _groupByLatestDate(items);
    final keys = sections.keys.toList()..sort((a, b) => b.compareTo(a));

    return ListView.builder(
      padding: const EdgeInsets.only(bottom: AppSpacing.md),
      itemCount: keys.length,
      itemBuilder: (context, sectionIndex) {
        final key = keys[sectionIndex];
        final sectionItems = sections[key]!;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(vertical: AppSpacing.sm),
              child: Text(
                _formatDateKey(key),
                style: TextStyle(
                  fontSize: AppTextSizes.bodyLarge,
                  fontWeight: FontWeight.w700,
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ),
            for (final item in sectionItems)
              _ReferenceRow(
                item: item,
                referenceCount: references.countFor(item.id),
                selected: selectedIds.contains(item.id),
                selectionMode: selectionMode,
                dragIds: dragIdsOf(item),
                onOpen: () => onOpen(item),
                onReveal: () => onReveal(item),
                onContextMenu: (position) => onContextMenu(item, position),
                onToggle: () => onToggleSelection(item),
                onLongPress: () => onLongPressItem(item),
              ),
          ],
        );
      },
    );
  }

  Map<String, List<LibraryItem>> _groupByLatestDate(List<LibraryItem> items) {
    final result = <String, List<LibraryItem>>{};
    for (final item in items) {
      final key = references.latestDateKey(item.id) ?? '';
      result.putIfAbsent(key, () => <LibraryItem>[]).add(item);
    }
    for (final list in result.values) {
      list.sort((a, b) => b.importedAt.compareTo(a.importedAt));
    }
    return result;
  }

  String _formatDateKey(String key) {
    final date = DateTime.tryParse(key);
    if (date == null) {
      return '未知日期';
    }
    return '${date.year} 年 ${date.month} 月 ${date.day} 日';
  }
}

class _ReferenceRow extends StatelessWidget {
  const _ReferenceRow({
    required this.item,
    required this.referenceCount,
    required this.selected,
    required this.selectionMode,
    required this.dragIds,
    required this.onOpen,
    required this.onReveal,
    required this.onContextMenu,
    required this.onToggle,
    required this.onLongPress,
  });

  final LibraryItem item;
  final int referenceCount;
  final bool selected;
  final bool selectionMode;
  final Set<String> dragIds;
  final VoidCallback onOpen;
  final VoidCallback onReveal;
  final ValueChanged<Offset> onContextMenu;
  final VoidCallback onToggle;
  final VoidCallback onLongPress;

  @override
  Widget build(BuildContext context) {
    return Draggable<LibraryDragPayload>(
      data: LibraryDragPayload(dragIds),
      feedback: LibraryDragFeedback(count: dragIds.length),
      childWhenDragging: Opacity(opacity: 0.35, child: _rowContent(context)),
      child: _rowContent(context),
    );
  }

  Widget _rowContent(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 2),
      child: GestureDetector(
        onSecondaryTapDown: (details) => onContextMenu(details.globalPosition),
        child: Material(
          color: selected
              ? scheme.secondaryContainer.withValues(alpha: 0.5)
              : Colors.transparent,
          borderRadius: BorderRadius.circular(AppRadii.sm),
          child: InkWell(
            onTap: selectionMode ? onToggle : onOpen,
            onLongPress: onLongPress,
            borderRadius: BorderRadius.circular(AppRadii.sm),
            child: Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: AppSpacing.sm,
                vertical: AppSpacing.xs,
              ),
              child: Row(
                children: [
                  if (selectionMode)
                    Padding(
                      padding: const EdgeInsets.only(right: AppSpacing.sm),
                      child: Icon(
                        selected
                            ? Icons.check_box_rounded
                            : Icons.check_box_outline_blank_rounded,
                        size: 18,
                        color: selected
                            ? scheme.primary
                            : scheme.onSurfaceVariant,
                      ),
                    ),
                  Icon(
                    attachmentIconFor(item.fileName),
                    size: 18,
                    color: scheme.onSurfaceVariant,
                  ),
                  const SizedBox(width: AppSpacing.md),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          item.fileName,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: AppTextSizes.body,
                            color: scheme.onSurface,
                          ),
                        ),
                        Text(
                          '${item.bucket.label} · 引用 $referenceCount 篇',
                          style: TextStyle(
                            fontSize: AppTextSizes.caption,
                            color: scheme.onSurfaceVariant.withValues(
                              alpha: 0.7,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    tooltip: '打开所在位置',
                    onPressed: onReveal,
                    icon: const Icon(Icons.folder_open_outlined, size: 16),
                    visualDensity: VisualDensity.compact,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
