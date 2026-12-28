import 'package:flutter/material.dart';

import '../core/app_colors.dart';
import '../core/design_tokens.dart';
import '../models/diary_tag_catalog.dart';

/// 标签在目录里登记的颜色；目录里没有的用默认标签色。
Color diaryTagColorFor(String name, List<DiaryTagCatalogItem> availableTags) {
  final lower = name.toLowerCase();
  for (final tag in availableTags) {
    if (tag.name.toLowerCase() == lower) {
      return tag.color;
    }
  }
  return AppColors.tagDefault;
}

/// 可复用的标签编辑区：把当前标签显示成可删除的 chip，并提供「添加标签」入口。
///
/// 只维护标签名列表，不直接读写数据库；持久化由调用方通过 [onChanged] 负责，
/// 因此既能用于本地副本式编辑（Segment 弹窗），也能用于即时落库（Topic 弹窗）。
class DiaryTagEditor extends StatelessWidget {
  const DiaryTagEditor({
    super.key,
    required this.tags,
    required this.availableTags,
    required this.onChanged,
    this.label = '标签',
  });

  final List<String> tags;
  final List<DiaryTagCatalogItem> availableTags;
  final ValueChanged<List<String>> onChanged;
  final String label;

  Color _colorFor(String name) => diaryTagColorFor(name, availableTags);

  bool _contains(String name) {
    final lower = name.toLowerCase();
    return tags.any((tag) => tag.toLowerCase() == lower);
  }

  void _remove(String name) {
    final lower = name.toLowerCase();
    onChanged([
      for (final tag in tags)
        if (tag.toLowerCase() != lower) tag,
    ]);
  }

  Future<void> _add(BuildContext context) async {
    final name = await showDialog<String>(
      context: context,
      builder: (_) =>
          _TagAddDialog(availableTags: availableTags, selected: tags),
    );
    final trimmed = name?.trim() ?? '';
    if (trimmed.isEmpty || _contains(trimmed)) {
      return;
    }
    onChanged([...tags, trimmed]);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: TextStyle(
            fontSize: AppTextSizes.small,
            fontWeight: FontWeight.w600,
            color: scheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 6),
        Wrap(
          spacing: 10,
          runSpacing: 10,
          children: [
            for (final name in tags)
              InputChip(
                label: Text(name),
                backgroundColor: _colorFor(name).withValues(alpha: 0.16),
                side: BorderSide(
                  color: _colorFor(name).withValues(alpha: 0.45),
                ),
                labelStyle: TextStyle(
                  fontSize: AppTextSizes.body,
                  fontWeight: FontWeight.w600,
                ),
                // 多个标签并排时给 chip 留出内边距，避免文字挤在一起。
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 7,
                ),
                labelPadding: const EdgeInsets.symmetric(horizontal: 2),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(AppRadii.lg),
                ),
                deleteIcon: const Icon(Icons.close_rounded, size: 15),
                deleteIconColor: _colorFor(name),
                onDeleted: () => _remove(name),
              ),
            ActionChip(
              avatar: const Icon(Icons.add_rounded, size: 16),
              label: const Text('添加标签'),
              labelStyle: const TextStyle(
                fontSize: AppTextSizes.body,
                fontWeight: FontWeight.w600,
              ),
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(AppRadii.lg),
              ),
              onPressed: () => _add(context),
            ),
          ],
        ),
      ],
    );
  }
}

/// 页标签摘要：单行彩色小标签，超出 [maxVisible] 收成 `+N`。
///
/// 只读展示，编辑统一走弹层，避免常驻编辑区占掉正文高度。
class DiaryPageTagSummary extends StatelessWidget {
  const DiaryPageTagSummary({
    super.key,
    required this.tags,
    required this.availableTags,
    this.maxVisible = 2,
  });

  final List<String> tags;
  final List<DiaryTagCatalogItem> availableTags;
  final int maxVisible;

  @override
  Widget build(BuildContext context) {
    if (tags.isEmpty) {
      return const SizedBox.shrink();
    }
    final scheme = Theme.of(context).colorScheme;
    final visible = tags.take(maxVisible).toList(growable: false);
    final hiddenCount = tags.length - visible.length;
    return Tooltip(
      message: tags.join('、'),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final name in visible) ...[
            _pill(name, scheme),
            const SizedBox(width: AppSpacing.xs),
          ],
          if (hiddenCount > 0)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
              decoration: BoxDecoration(
                color: scheme.surfaceContainerHighest,
                borderRadius: BorderRadius.circular(AppRadii.pill),
              ),
              child: Text(
                '+$hiddenCount',
                style: TextStyle(
                  fontSize: AppTextSizes.small,
                  fontWeight: FontWeight.w600,
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _pill(String name, ColorScheme scheme) {
    final color = diaryTagColorFor(name, availableTags);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.13),
        borderRadius: BorderRadius.circular(AppRadii.pill),
      ),
      child: Text(
        name,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          fontSize: AppTextSizes.small,
          fontWeight: FontWeight.w600,
          color: color,
        ),
      ),
    );
  }
}

/// 选已有标签或输入新标签名，返回选中的名字（取消返回 null）。
class _TagAddDialog extends StatefulWidget {
  const _TagAddDialog({required this.availableTags, required this.selected});

  final List<DiaryTagCatalogItem> availableTags;
  final List<String> selected;

  @override
  State<_TagAddDialog> createState() => _TagAddDialogState();
}

class _TagAddDialogState extends State<_TagAddDialog> {
  final _controller = TextEditingController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  bool _isSelected(String name) {
    final lower = name.toLowerCase();
    return widget.selected.any((tag) => tag.toLowerCase() == lower);
  }

  void _submit() {
    final name = _controller.text.trim();
    if (name.isEmpty) {
      return;
    }
    Navigator.of(context).pop(name);
  }

  @override
  Widget build(BuildContext context) {
    final query = _controller.text.trim().toLowerCase();
    final filtered = widget.availableTags.where((tag) {
      if (_isSelected(tag.name)) {
        return false;
      }
      return query.isEmpty || tag.name.toLowerCase().contains(query);
    }).toList();

    return AlertDialog(
      title: const Text('添加标签'),
      content: SizedBox(
        width: 320,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TextField(
              controller: _controller,
              autofocus: true,
              maxLines: 1,
              decoration: const InputDecoration(
                hintText: '输入标签名，回车新建',
                border: OutlineInputBorder(),
                isDense: true,
              ),
              onChanged: (_) => setState(() {}),
              onSubmitted: (_) => _submit(),
            ),
            if (filtered.isNotEmpty) ...[
              const SizedBox(height: 12),
              Wrap(
                spacing: 10,
                runSpacing: 10,
                children: [
                  for (final tag in filtered)
                    ActionChip(
                      label: Text(tag.name),
                      backgroundColor: tag.color.withValues(alpha: 0.16),
                      side: BorderSide(
                        color: tag.color.withValues(alpha: 0.45),
                      ),
                      labelStyle: const TextStyle(
                        fontSize: AppTextSizes.body,
                        fontWeight: FontWeight.w600,
                      ),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 7,
                      ),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(AppRadii.lg),
                      ),
                      onPressed: () => Navigator.of(context).pop(tag.name),
                    ),
                ],
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(onPressed: _submit, child: const Text('添加')),
      ],
    );
  }
}
