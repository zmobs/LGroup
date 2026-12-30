import 'package:flutter/material.dart';

import 'app_loading.dart';

import '../core/design_tokens.dart';
import '../core/file_icons.dart';
import '../core/formatters.dart';
import '../models/library_bucket.dart';
import '../models/library_item.dart';
import '../services/library_service.dart';
import 'empty_state.dart';

/// 从资料库的四个分类桶里选择已有条目，供日记插入引用。
Future<List<LibraryItem>> showLibraryItemPicker(
  BuildContext context, {
  required LibraryService service,
  LibraryBucket initialBucket = LibraryBucket.photo,
}) async {
  final result = await showDialog<List<LibraryItem>>(
    context: context,
    builder: (dialogContext) => _LibraryItemPickerDialog(
      service: service,
      initialBucket: initialBucket,
    ),
  );
  return result ?? const <LibraryItem>[];
}

class _LibraryItemPickerDialog extends StatefulWidget {
  const _LibraryItemPickerDialog({
    required this.service,
    required this.initialBucket,
  });

  final LibraryService service;
  final LibraryBucket initialBucket;

  @override
  State<_LibraryItemPickerDialog> createState() =>
      _LibraryItemPickerDialogState();
}

class _LibraryItemPickerDialogState extends State<_LibraryItemPickerDialog> {
  final TextEditingController _searchController = TextEditingController();
  List<LibraryItem> _items = const <LibraryItem>[];
  final Set<String> _selectedIds = <String>{};
  late LibraryBucket _bucket;
  bool _loading = true;
  String? _error;
  String _query = '';

  @override
  void initState() {
    super.initState();
    _bucket = widget.initialBucket;
    _load();
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final items = await widget.service.allItems();
      if (!mounted) {
        return;
      }
      setState(() {
        _items = items;
        _loading = false;
        _error = null;
      });
    } catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _loading = false;
        _error = '$error';
      });
    }
  }

  List<LibraryItem> get _bucketItems {
    final query = _query.trim().toLowerCase();
    return [
      for (final item in _items)
        if (item.bucket == _bucket &&
            (query.isEmpty || item.fileName.toLowerCase().contains(query)))
          item,
    ];
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final items = _bucketItems;
    return AlertDialog(
      title: const Text('从资料库选择'),
      content: SizedBox(
        width: 760,
        height: 560,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Wrap(
              spacing: AppSpacing.sm,
              children: [
                for (final bucket in LibraryBucket.values)
                  ChoiceChip(
                    label: Text(
                      '${bucket.label} '
                      '${_items.where((item) => item.bucket == bucket).length}',
                    ),
                    selected: _bucket == bucket,
                    onSelected: (_) => setState(() => _bucket = bucket),
                    visualDensity: VisualDensity.compact,
                    labelStyle: TextStyle(
                      fontSize: AppTextSizes.small,
                      color: _bucket == bucket
                          ? scheme.onSecondaryContainer
                          : scheme.onSurfaceVariant,
                    ),
                  ),
              ],
            ),
            const SizedBox(height: AppSpacing.md),
            TextField(
              controller: _searchController,
              onChanged: (value) => setState(() => _query = value),
              decoration: const InputDecoration(
                hintText: '搜索文件名',
                prefixIcon: Icon(Icons.search_rounded, size: 18),
                isDense: true,
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: AppSpacing.md),
            Expanded(
              child: _loading
                  ? const Center(
                      child: AppLoadingIndicator(size: AppLoadingSize.md),
                    )
                  : _error != null
                  ? EmptyState(
                      icon: Icons.error_outline_rounded,
                      title: '读取失败',
                      message: _error!,
                      action: FilledButton(
                        onPressed: () {
                          setState(() => _loading = true);
                          _load();
                        },
                        child: const Text('重试'),
                      ),
                    )
                  : _items.isEmpty
                  ? const EmptyState(
                      icon: Icons.folder_open_outlined,
                      title: '资料库里还没有文件',
                      message: '先到资料库导入文件，再回来引用。',
                    )
                  : items.isEmpty
                  ? EmptyState(
                      icon: Icons.search_off_rounded,
                      title: '${_bucket.label}里没有匹配的文件',
                      message: '换个关键词或分类再试试。',
                    )
                  : ListView.separated(
                      itemCount: items.length,
                      separatorBuilder: (context, index) => Divider(
                        height: 1,
                        color: scheme.outlineVariant.withValues(alpha: 0.35),
                      ),
                      itemBuilder: (context, index) {
                        final item = items[index];
                        final selected = _selectedIds.contains(item.id);
                        return CheckboxListTile(
                          value: selected,
                          onChanged: (value) => setState(() {
                            if (value == true) {
                              _selectedIds.add(item.id);
                            } else {
                              _selectedIds.remove(item.id);
                            }
                          }),
                          dense: true,
                          secondary: Icon(
                            attachmentIconFor(item.fileName),
                            size: 19,
                            color: scheme.primary,
                          ),
                          title: Text(
                            item.fileName,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: AppTextSizes.body),
                          ),
                          subtitle: Text(
                            '${item.bucket.label} · '
                            '${formatBytes(item.sizeBytes)}',
                            style: TextStyle(
                              fontSize: AppTextSizes.caption,
                              color: scheme.onSurfaceVariant,
                            ),
                          ),
                        );
                      },
                    ),
            ),
            const SizedBox(height: AppSpacing.sm),
            Text(
              '已选 ${_selectedIds.length} 个',
              style: TextStyle(
                fontSize: AppTextSizes.small,
                color: scheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: _selectedIds.isEmpty
              ? null
              : () {
                  Navigator.of(context).pop([
                    for (final item in _items)
                      if (_selectedIds.contains(item.id)) item,
                  ]);
                },
          child: const Text('插入引用'),
        ),
      ],
    );
  }
}
