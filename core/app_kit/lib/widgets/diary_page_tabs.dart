import 'package:flutter/material.dart';

import '../core/design_tokens.dart';
import '../data/diary_pages.dart';
import '../models/diary_tag_catalog.dart';
import 'diary_tag_editor.dart';

/// 日记页签条：显示当天所有页，提供切换、新增与页面级操作。
///
/// 视觉上是下划线式页签：去掉每页的删除按钮和描边框，页面级操作（标签、重命名、
/// 移动、删除）统一收进当前页的下拉菜单；调用方在只有一页时不渲染本组件。
class DiaryPageTabs extends StatelessWidget {
  const DiaryPageTabs({
    super.key,
    required this.pages,
    this.availableTags = const <DiaryTagCatalogItem>[],
    required this.activeIndex,
    required this.onSelect,
    required this.onAdd,
    required this.onRename,
    required this.onDelete,
    required this.onMove,
    required this.onEditTags,
  });

  final List<DiaryPage> pages;
  final List<DiaryTagCatalogItem> availableTags;
  final int activeIndex;
  final ValueChanged<int> onSelect;
  final VoidCallback onAdd;
  final ValueChanged<int> onRename;
  final ValueChanged<int> onDelete;
  final void Function(int index, int delta) onMove;
  final ValueChanged<int> onEditTags;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;

    return SizedBox(
      height: 34,
      child: Row(
        children: [
          _edgeButton(
            icon: Icons.chevron_left_rounded,
            tooltip: '上一页',
            enabled: activeIndex > 0,
            onPressed: () => onSelect(activeIndex - 1),
            scheme: scheme,
          ),
          const SizedBox(width: 2),
          Expanded(
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  for (var i = 0; i < pages.length; i++) _pageTab(i, scheme),
                  const SizedBox(width: 4),
                  Tooltip(
                    message: '新增页',
                    child: IconButton(
                      onPressed: onAdd,
                      icon: const Icon(Icons.add_rounded, size: 16),
                      color: scheme.onSurfaceVariant,
                      style: IconButton.styleFrom(
                        backgroundColor: scheme.surfaceContainerHighest,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(AppRadii.sm),
                        ),
                      ),
                      visualDensity: VisualDensity.compact,
                      padding: EdgeInsets.zero,
                      constraints: const BoxConstraints(
                        minWidth: 26,
                        minHeight: 26,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          Text(
            '${activeIndex + 1} / ${pages.length}',
            style: TextStyle(
              fontSize: AppTextSizes.small,
              color: scheme.onSurfaceVariant.withValues(alpha: 0.7),
            ),
          ),
          const SizedBox(width: 6),
          _edgeButton(
            icon: Icons.chevron_right_rounded,
            tooltip: '下一页',
            enabled: activeIndex < pages.length - 1,
            onPressed: () => onSelect(activeIndex + 1),
            scheme: scheme,
          ),
        ],
      ),
    );
  }

  Widget _edgeButton({
    required IconData icon,
    required String tooltip,
    required bool enabled,
    required VoidCallback onPressed,
    required ColorScheme scheme,
  }) {
    return Tooltip(
      message: tooltip,
      child: IconButton(
        onPressed: enabled ? onPressed : null,
        icon: Icon(icon, size: 17),
        color: scheme.onSurfaceVariant,
        disabledColor: scheme.outlineVariant,
        visualDensity: VisualDensity.compact,
        padding: EdgeInsets.zero,
        constraints: const BoxConstraints(minWidth: 26, minHeight: 30),
      ),
    );
  }

  Widget _pageTab(int index, ColorScheme scheme) {
    final active = index == activeIndex;
    final label = DiaryPages.titleFor(pages[index], index);
    final labelWidget = _tabLabel(
      index,
      label,
      active: active,
      scheme: scheme,
      withCaret: active,
    );
    if (!active) {
      return Tooltip(
        message: '切换到第 ${index + 1} 页',
        waitDuration: const Duration(milliseconds: 600),
        child: InkWell(
          onTap: () => onSelect(index),
          borderRadius: BorderRadius.circular(AppRadii.sm),
          child: labelWidget,
        ),
      );
    }
    return PopupMenuButton<String>(
      tooltip: '页操作：$label',
      padding: EdgeInsets.zero,
      constraints: const BoxConstraints(),
      position: PopupMenuPosition.under,
      onSelected: (action) {
        switch (action) {
          case 'tags':
            onEditTags(index);
          case 'rename':
            onRename(index);
          case 'left':
            onMove(index, -1);
          case 'right':
            onMove(index, 1);
          case 'delete':
            onDelete(index);
        }
      },
      itemBuilder: (context) => [
        const PopupMenuItem(value: 'tags', child: Text('标签…')),
        const PopupMenuItem(value: 'rename', child: Text('重命名')),
        PopupMenuItem(
          value: 'left',
          enabled: index > 1,
          child: const Text('向前移动'),
        ),
        PopupMenuItem(
          value: 'right',
          enabled: index > 0 && index < pages.length - 1,
          child: const Text('向后移动'),
        ),
        PopupMenuItem(
          value: 'delete',
          enabled: index > 0,
          child: const Text('删除此页'),
        ),
      ],
      child: labelWidget,
    );
  }

  Widget _tabLabel(
    int index,
    String label, {
    required bool active,
    required ColorScheme scheme,
    required bool withCaret,
  }) {
    final tags = pages[index].tags;
    final color = active ? scheme.primary : scheme.onSurfaceVariant;
    final visibleTags = tags.take(2).toList(growable: false);
    final hiddenCount = tags.length - visibleTags.length;
    return Container(
      padding: const EdgeInsets.fromLTRB(10, 7, 8, 7),
      decoration: BoxDecoration(
        border: Border(
          bottom: BorderSide(
            color: active ? scheme.primary : Colors.transparent,
            width: 2,
          ),
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (visibleTags.isNotEmpty) ...[
            for (final name in visibleTags) ...[
              Container(
                width: 6,
                height: 6,
                decoration: BoxDecoration(
                  color: diaryTagColorFor(name, availableTags),
                  shape: BoxShape.circle,
                ),
              ),
              const SizedBox(width: 3),
            ],
            if (hiddenCount > 0)
              Text(
                '+$hiddenCount',
                style: TextStyle(
                  fontSize: AppTextSizes.small,
                  fontWeight: FontWeight.w600,
                  color: color,
                ),
              ),
            const SizedBox(width: 4),
          ],
          Text(
            label,
            style: TextStyle(
              fontSize: AppTextSizes.small,
              fontWeight: active ? FontWeight.w700 : FontWeight.w400,
              color: color,
            ),
          ),
          if (withCaret) ...[
            const SizedBox(width: 2),
            Icon(Icons.arrow_drop_down_rounded, size: 15, color: color),
          ],
        ],
      ),
    );
  }
}
