import 'package:flutter/material.dart';

import '../core/design_tokens.dart';
import '../data/diary_pages.dart';

/// 日记页签条：显示当天所有页，提供切换、新增与页面级操作。
///
/// 实际滑动翻页由编辑区的 PageController 承担；这里同时提供左右按钮和页签，
/// 让鼠标用户与键盘用户可以不依赖手势切页。
class DiaryPageTabs extends StatelessWidget {
  const DiaryPageTabs({
    super.key,
    required this.pages,
    required this.activeIndex,
    required this.onSelect,
    required this.onAdd,
    required this.onRename,
    required this.onDelete,
    required this.onMove,
    required this.onEditTags,
  });

  final List<DiaryPage> pages;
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
                  for (var i = 0; i < pages.length; i++) _pageChip(i, scheme),
                  const SizedBox(width: 4),
                  Tooltip(
                    message: '新增页',
                    child: TextButton.icon(
                      onPressed: onAdd,
                      style: TextButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                        minimumSize: const Size(0, 30),
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                      icon: const Icon(Icons.add_rounded, size: 16),
                      label: const Text('新增页'),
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

  Widget _pageChip(int index, ColorScheme scheme) {
    final active = index == activeIndex;
    final page = pages[index];
    final label = DiaryPages.titleFor(page, index);

    return Container(
      margin: const EdgeInsets.only(right: 4),
      decoration: BoxDecoration(
        color: active
            ? scheme.primary.withValues(alpha: 0.10)
            : scheme.surfaceContainerHighest.withValues(alpha: 0.45),
        borderRadius: BorderRadius.circular(AppRadii.md),
        border: Border.all(
          color: active
              ? scheme.primary.withValues(alpha: 0.55)
              : scheme.outlineVariant.withValues(alpha: 0.45),
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Tooltip(
            message: index == 0 ? '默认页，不可删除' : '切换到第 ${index + 1} 页',
            waitDuration: const Duration(milliseconds: 600),
            child: InkWell(
              onTap: () => onSelect(index),
              borderRadius: BorderRadius.circular(AppRadii.md),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(10, 6, 6, 6),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (page.tags.isNotEmpty) ...[
                      Icon(
                        Icons.label_rounded,
                        size: 12,
                        color: active
                            ? scheme.primary
                            : scheme.onSurfaceVariant,
                      ),
                      const SizedBox(width: 4),
                    ],
                    Text(
                      label,
                      style: TextStyle(
                        fontSize: AppTextSizes.small,
                        fontWeight: active ? FontWeight.w600 : FontWeight.w400,
                        color: active
                            ? scheme.primary
                            : scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          if (index > 0)
            IconButton(
              tooltip: '删除此页',
              onPressed: () => onDelete(index),
              icon: const Icon(Icons.close_rounded, size: 13),
              color: scheme.onSurfaceVariant.withValues(alpha: 0.8),
              visualDensity: VisualDensity.compact,
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints(minWidth: 22, minHeight: 22),
            ),
          PopupMenuButton<String>(
            tooltip: '页操作：$label',
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints(),
            icon: Icon(
              Icons.arrow_drop_down_rounded,
              size: 15,
              color: active ? scheme.primary : scheme.onSurfaceVariant,
            ),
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
                enabled: index > 0,
                child: const Text('向前移动'),
              ),
              PopupMenuItem(
                value: 'right',
                enabled: index < pages.length - 1,
                child: const Text('向后移动'),
              ),
              PopupMenuItem(
                value: 'delete',
                enabled: index > 0,
                child: const Text('删除此页'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
