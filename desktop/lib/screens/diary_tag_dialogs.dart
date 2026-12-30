import 'dart:async';

import 'package:flutter/material.dart';

import 'package:lgroup_app_kit/core/app_confirm.dart';
import 'package:lgroup_app_kit/core/app_colors.dart';
import 'package:lgroup_app_kit/core/app_feedback.dart';
import 'package:lgroup_app_kit/core/design_tokens.dart';
import 'package:lgroup_app_kit/widgets/app_loading.dart';
import 'package:lgroup_app_kit/core/app_logger.dart';
import 'package:lgroup_app_kit/core/formatters.dart';
import 'package:lgroup_app_kit/data/diary_tag_repository.dart';
import 'package:lgroup_app_kit/data/diary_tag_search.dart';
import 'package:lgroup_app_kit/models/diary_tag_catalog.dart';
import 'package:lgroup_app_kit/widgets/diary_tag_editor.dart';

class _TagEditResult {
  const _TagEditResult({required this.name, required this.color});

  final String name;
  final Color color;
}

/// 标签工作区：左边是标签目录（搜索、改名、改色、删除），右边是选中标签
/// 命中的页。
///
/// 过去「标签搜索」和「标签管理」是两个入口、两套弹窗，内容却是同一份标签
/// 目录；合并后只保留右上角一个入口，搜到标签就能顺手改它。
class TagWorkspaceDialog extends StatefulWidget {
  const TagWorkspaceDialog({
    super.key,
    required this.tagRepository,
    required this.searchService,
    required this.onOpenDate,
    this.onOpenPageId,
    this.onRenamed,
    this.onDeleted,
  });

  final DiaryTagRepository tagRepository;
  final DiaryTagSearchService searchService;
  final ValueChanged<String> onOpenDate;

  /// 跳到某天后再定位到具体页；不传时只切日期。
  final ValueChanged<String>? onOpenPageId;

  /// 标签改名后回调：页文件里存的是标签名，需要跟着重写。
  final Future<void> Function(String oldName, String newName)? onRenamed;

  /// 标签删除后回调：把文件头部里的同名标签去掉。
  final Future<void> Function(String name)? onDeleted;

  @override
  State<TagWorkspaceDialog> createState() => TagWorkspaceDialogState();
}

class TagWorkspaceDialogState extends State<TagWorkspaceDialog> {
  final TextEditingController _filterController = TextEditingController();
  List<DiaryTagCatalogItem> _tags = const [];
  DiaryTagCatalogItem? _selected;
  List<DiaryTagSearchHit> _results = const [];
  bool _loadingTags = true;
  bool _searching = false;
  int _searchToken = 0;

  @override
  void initState() {
    super.initState();
    _loadTags();
  }

  @override
  void dispose() {
    _filterController.dispose();
    super.dispose();
  }

  Future<void> _loadTags() async {
    try {
      final tags = await widget.tagRepository.listTags();
      if (!mounted) {
        return;
      }
      setState(() {
        _tags = tags;
        _loadingTags = false;
        // 选中的标签跟着目录刷新：改名/改色后标题与色点不会停留在旧值。
        final selected = _selected;
        if (selected != null) {
          final index = tags.indexWhere((tag) => tag.id == selected.id);
          if (index < 0) {
            // 选中的标签已被删除：清空右侧结果。
            _selected = null;
            _results = const [];
          } else {
            _selected = tags[index];
          }
        }
      });
    } catch (_) {
      if (!mounted) {
        return;
      }
      setState(() => _loadingTags = false);
    }
  }

  List<DiaryTagCatalogItem> get _filteredTags {
    final keyword = _filterController.text.trim().toLowerCase();
    if (keyword.isEmpty) {
      return _tags;
    }
    return [
      for (final tag in _tags)
        if (tag.name.toLowerCase().contains(keyword)) tag,
    ];
  }

  Future<void> _select(DiaryTagCatalogItem tag) async {
    final token = ++_searchToken;
    setState(() {
      _selected = tag;
      _results = const [];
      _searching = true;
    });
    try {
      final hits = await widget.searchService.search(tag.name);
      if (!mounted || token != _searchToken) {
        return;
      }
      setState(() {
        _results = hits;
        _searching = false;
      });
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Diary',
        '搜索标签关联失败',
        error: error,
        stackTrace: stackTrace,
      );
      if (!mounted || token != _searchToken) {
        return;
      }
      setState(() => _searching = false);
      context.showAppError('标签搜索失败：$error');
    }
  }

  Future<void> _editTag(DiaryTagCatalogItem tag) async {
    final result = await showDialog<_TagEditResult>(
      context: context,
      builder: (_) =>
          _TagEditDialog(initialName: tag.name, initialColor: tag.color),
    );
    if (result == null || !mounted) {
      return;
    }
    try {
      final renamed = result.name != tag.name;
      if (renamed) {
        await widget.tagRepository.renameTag(tag.name, result.name);
        final onRenamed = widget.onRenamed;
        if (onRenamed != null) {
          unawaited(onRenamed(tag.name, result.name));
        }
      }
      await widget.tagRepository.updateTagColor(
        result.name,
        result.color.toARGB32(),
      );
      await _loadTags();
      if (!mounted) {
        return;
      }
      final selected = _selected;
      if (renamed && selected != null && selected.id == tag.id) {
        // 改名后右侧结果按新名字重查，避免标题与结果对不上。
        await _select(selected);
      }
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Diary',
        '保存标签失败',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        context.showAppError('保存标签失败：$error');
      }
    }
  }

  /// 新建一个还没有任何页使用的标签。名字重复时复用已有目录记录。
  Future<void> _createTag() async {
    final result = await showDialog<_TagEditResult>(
      context: context,
      builder: (_) => _TagEditDialog(
        initialName: '',
        initialColor: AppColors.tagPalette.first,
        title: '新建标签',
        confirmLabel: '创建',
      ),
    );
    if (result == null || !mounted) {
      return;
    }
    try {
      final existing = await widget.tagRepository.getTagByName(result.name);
      final created = await widget.tagRepository.ensureTag(
        result.name,
        colorArgb: existing == null ? result.color.toARGB32() : null,
      );
      if (existing != null && mounted) {
        context.showAppMessage('标签「${created.name}」已存在，已选中');
      }
      await _loadTags();
      if (!mounted) {
        return;
      }
      final index = _tags.indexWhere((tag) => tag.id == created.id);
      if (index >= 0) {
        await _select(_tags[index]);
      }
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Diary',
        '新建标签失败',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        context.showAppError('新建标签失败：$error');
      }
    }
  }

  Future<void> _deleteTag(DiaryTagCatalogItem tag) async {
    final confirmed = await showAppConfirm(
      context,
      title: '删除标签？',
      message:
          '删除「${tag.name}」会移除所有日记页上的该标签；'
          '页正文不受影响。',
      actionLabel: '删除',
      destructive: true,
    );
    if (!confirmed || !mounted) {
      return;
    }
    try {
      await widget.tagRepository.deleteTag(tag.name);
      final deleted = widget.onDeleted;
      if (deleted != null) {
        unawaited(deleted(tag.name));
      }
      await _loadTags();
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Diary',
        '删除标签失败',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        context.showAppError('删除标签失败：$error');
      }
    }
  }

  void _openHit(DiaryTagSearchHit hit) {
    Navigator.of(context).pop();
    final dateKey = hit.dateKey;
    if (dateKey != null) {
      widget.onOpenDate(dateKey);
      widget.onOpenPageId?.call(hit.pageId);
    }
  }

  @override
  Widget build(BuildContext context) {
    // 桌面窗口可能被拉得很小：固定尺寸的弹窗内容会溢出，这里按窗口收窄。
    final screen = MediaQuery.sizeOf(context);
    final width = (screen.width - 120).clamp(320.0, 700.0);
    final height = (screen.height - 220).clamp(260.0, 440.0);
    return AlertDialog(
      title: const Text('标签'),
      contentPadding: const EdgeInsets.fromLTRB(20, 8, 20, 0),
      content: SizedBox(
        width: width,
        height: height,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(
              width: (width * 0.36).clamp(180.0, 250.0),
              child: _buildTagPane(context),
            ),
            const Padding(
              padding: EdgeInsets.symmetric(horizontal: 14),
              child: VerticalDivider(width: 1),
            ),
            Expanded(child: _buildResultPane(context)),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('关闭'),
        ),
      ],
    );
  }

  Widget _buildTagPane(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final tags = _filteredTags;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        TextField(
          controller: _filterController,
          onChanged: (_) => setState(() {}),
          decoration: InputDecoration(
            isDense: true,
            hintText: '搜索标签',
            prefixIcon: const Icon(Icons.search_rounded, size: 18),
            suffixIcon: _filterController.text.isEmpty
                ? null
                : IconButton(
                    tooltip: '清除搜索',
                    icon: const Icon(Icons.close_rounded, size: 16),
                    onPressed: () {
                      _filterController.clear();
                      setState(() {});
                    },
                  ),
            border: const OutlineInputBorder(),
          ),
        ),
        const SizedBox(height: 8),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  '共 ${_tags.length} 个标签',
                  style: TextStyle(
                    fontSize: AppTextSizes.small,
                    color: scheme.onSurfaceVariant.withValues(alpha: 0.7),
                  ),
                ),
              ),
              IconButton(
                tooltip: '新建标签',
                visualDensity: VisualDensity.compact,
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(minWidth: 30, minHeight: 30),
                icon: const Icon(Icons.add_rounded, size: 18),
                color: scheme.primary,
                onPressed: () => unawaited(_createTag()),
              ),
            ],
          ),
        ),
        const SizedBox(height: 4),
        Expanded(
          child: _loadingTags
              ? const Center(
                  child: AppLoadingIndicator(size: AppLoadingSize.md),
                )
              : tags.isEmpty
              ? Center(
                  child: Text(
                    _tags.isEmpty ? '暂无标签' : '没有匹配的标签',
                    style: TextStyle(
                      fontSize: AppTextSizes.bodyLarge,
                      color: scheme.onSurfaceVariant.withValues(alpha: 0.7),
                    ),
                  ),
                )
              : ListView.builder(
                  itemCount: tags.length,
                  itemBuilder: (context, index) {
                    final tag = tags[index];
                    final selected = _selected?.id == tag.id;
                    return ListTile(
                      dense: true,
                      selected: selected,
                      contentPadding: const EdgeInsets.only(left: 4),
                      leading: Container(
                        width: 10,
                        height: 10,
                        decoration: BoxDecoration(
                          color: tag.color,
                          shape: BoxShape.circle,
                        ),
                      ),
                      title: Text(
                        tag.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      onTap: () => unawaited(_select(tag)),
                      trailing: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          IconButton(
                            tooltip: '编辑标签',
                            visualDensity: VisualDensity.compact,
                            icon: const Icon(Icons.edit_outlined, size: 17),
                            onPressed: () => unawaited(_editTag(tag)),
                          ),
                          IconButton(
                            tooltip: '删除标签',
                            visualDensity: VisualDensity.compact,
                            icon: const Icon(
                              Icons.delete_outline_rounded,
                              size: 17,
                            ),
                            onPressed: () => unawaited(_deleteTag(tag)),
                          ),
                        ],
                      ),
                    );
                  },
                ),
        ),
      ],
    );
  }

  Widget _buildResultPane(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final selected = _selected;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(
          height: 36,
          child: selected == null
              ? Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    '选择标签查看关联记录',
                    style: TextStyle(
                      fontSize: AppTextSizes.bodyLarge,
                      color: scheme.onSurfaceVariant.withValues(alpha: 0.7),
                    ),
                  ),
                )
              : Row(
                  children: [
                    Icon(Icons.label_rounded, size: 18, color: selected.color),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        selected.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: AppTextSizes.title,
                          fontWeight: FontWeight.w600,
                          color: scheme.onSurface,
                        ),
                      ),
                    ),
                    Text(
                      '${_results.length} 条',
                      style: TextStyle(
                        fontSize: AppTextSizes.small,
                        color: scheme.onSurfaceVariant.withValues(alpha: 0.7),
                      ),
                    ),
                  ],
                ),
        ),
        Divider(height: 1, color: scheme.outlineVariant),
        Expanded(
          child: _searching
              ? const Center(
                  child: AppLoadingIndicator(size: AppLoadingSize.md),
                )
              : selected == null
              ? Center(
                  child: Text(
                    '搜到标签后，这里会列出打过它的碎片',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: AppTextSizes.body,
                      color: scheme.onSurfaceVariant.withValues(alpha: 0.6),
                    ),
                  ),
                )
              : _results.isEmpty
              ? Center(
                  child: Text(
                    '这个标签还没有关联记录',
                    style: TextStyle(
                      fontSize: AppTextSizes.bodyLarge,
                      color: scheme.onSurfaceVariant.withValues(alpha: 0.7),
                    ),
                  ),
                )
              : ListView.builder(
                  itemCount: _results.length,
                  itemBuilder: (context, index) {
                    final hit = _results[index];
                    return ListTile(
                      dense: true,
                      leading: Icon(
                        Icons.description_outlined,
                        size: 18,
                        color: scheme.primary,
                      ),
                      title: Text(
                        hit.label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      subtitle: Text(_subtitleFor(hit)),
                      onTap: () => _openHit(hit),
                    );
                  },
                ),
        ),
      ],
    );
  }

  String _subtitleFor(DiaryTagSearchHit hit) {
    final dateKey = hit.dateKey;
    if (dateKey == null) {
      return '页';
    }
    final date = DateTime.tryParse(dateKey);
    return date == null ? '页' : '页 · ${formatDateKey(date)}';
  }
}

class _TagEditDialog extends StatefulWidget {
  const _TagEditDialog({
    required this.initialName,
    required this.initialColor,
    this.title = '编辑标签',
    this.confirmLabel = '保存',
  });

  final String initialName;
  final Color initialColor;
  final String title;
  final String confirmLabel;

  @override
  State<_TagEditDialog> createState() => _TagEditDialogState();
}

class _TagEditDialogState extends State<_TagEditDialog> {
  late final TextEditingController _controller;
  late Color _color;
  String? _error;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.initialName);
    _color = widget.initialColor;
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    final name = _controller.text.trim();
    if (name.isEmpty) {
      setState(() => _error = '标签名不能为空');
      return;
    }
    Navigator.of(context).pop(_TagEditResult(name: name, color: _color));
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.title),
      content: SizedBox(
        width: 340,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TextField(
              controller: _controller,
              autofocus: true,
              decoration: InputDecoration(
                labelText: '标签名',
                errorText: _error,
                border: const OutlineInputBorder(),
                isDense: true,
              ),
              onSubmitted: (_) => _submit(),
            ),
            const SizedBox(height: 14),
            const Text('颜色', style: TextStyle(fontSize: AppTextSizes.body)),
            const SizedBox(height: 6),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final color in AppColors.tagPalette)
                  InkWell(
                    onTap: () => setState(() => _color = color),
                    child: Container(
                      width: 24,
                      height: 24,
                      decoration: BoxDecoration(
                        color: color,
                        shape: BoxShape.circle,
                        border: Border.all(
                          color: _color == color
                              ? Theme.of(context).colorScheme.onSurface
                              : Colors.transparent,
                          width: 2,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(onPressed: _submit, child: Text(widget.confirmLabel)),
      ],
    );
  }
}

/// 编辑某一页的标签：返回新的标签名列表，取消返回 null。
///
/// 与标签工作区（目录管理）不同，这里只负责「把这一页挂到哪些标签上」；
/// 输入的新名字由调用方写入页文件并登记到标签目录。
Future<List<String>?> showPageTagEditorDialog({
  required BuildContext context,
  required List<String> initialTags,
  required List<DiaryTagCatalogItem> availableTags,
}) {
  return showDialog<List<String>>(
    context: context,
    builder: (_) => _PageTagEditorDialog(
      initialTags: initialTags,
      availableTags: availableTags,
    ),
  );
}

class _PageTagEditorDialog extends StatefulWidget {
  const _PageTagEditorDialog({
    required this.initialTags,
    required this.availableTags,
  });

  final List<String> initialTags;
  final List<DiaryTagCatalogItem> availableTags;

  @override
  State<_PageTagEditorDialog> createState() => _PageTagEditorDialogState();
}

class _PageTagEditorDialogState extends State<_PageTagEditorDialog> {
  late List<String> _tags = [...widget.initialTags];

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('编辑标签'),
      content: SizedBox(
        width: 360,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxHeight: 320),
          child: SingleChildScrollView(
            child: DiaryTagEditor(
              tags: _tags,
              availableTags: widget.availableTags,
              onChanged: (tags) => setState(() => _tags = [...tags]),
            ),
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(_tags),
          child: const Text('保存'),
        ),
      ],
    );
  }
}
