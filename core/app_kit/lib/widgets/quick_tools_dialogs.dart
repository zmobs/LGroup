import 'dart:async';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../core/app_confirm.dart';
import '../core/app_feedback.dart';
import '../core/app_logger.dart';
import '../composition/app_scope.dart';
import '../core/quick_tool_icons.dart';
import '../models/quick_tool.dart';
import '../models/web_bookmark.dart';
import '../services/plugins/bookmark_service.dart';
import '../services/quick_tool_registry.dart';
import '../services/quick_tools_service.dart';
import '../services/script_runner.dart';
import '../core/design_tokens.dart';
import 'bookmark_editor_dialog.dart';
import 'bookmark_icon_avatar.dart';

Future<void> showQuickToolRunDialog(
  BuildContext context,
  QuickToolsService service,
  ScriptRun run,
) {
  return showDialog<void>(
    context: context,
    builder: (_) => QuickToolRunDialog(service: service, run: run),
  );
}

Future<void> showQuickToolRunsDialog(
  BuildContext context,
  QuickToolsService service,
) {
  return showDialog<void>(
    context: context,
    builder: (_) => QuickToolRunsDialog(service: service),
  );
}

Future<void> showQuickToolsManagerDialog(
  BuildContext context,
  QuickToolsService service,
) {
  return showDialog<void>(
    context: context,
    builder: (_) => QuickToolsManagerDialog(service: service),
  );
}

Future<WebBookmark?> showBookmarkPickerDialog(
  BuildContext context,
  BookmarkService service,
) {
  return showDialog<WebBookmark?>(
    context: context,
    builder: (_) => BookmarkPickerDialog(service: service),
  );
}

/// 快捷入口点击后弹出的书签列表；选中一条即返回给调用方用系统浏览器打开。
class BookmarkPickerDialog extends StatefulWidget {
  const BookmarkPickerDialog({super.key, required this.service});

  final BookmarkService service;

  @override
  State<BookmarkPickerDialog> createState() => _BookmarkPickerDialogState();
}

class _BookmarkPickerDialogState extends State<BookmarkPickerDialog> {
  final TextEditingController _searchController = TextEditingController();
  String _query = '';

  @override
  void initState() {
    super.initState();
    unawaited(widget.service.load());
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _addBookmark() async {
    if (widget.service.bookmarks.length >= BookmarkService.maxBookmarks) {
      context.showAppError('最多保存 ${BookmarkService.maxBookmarks} 条网址收藏');
      return;
    }
    final created = await showBookmarkEditorDialog(context);
    if (created == null || !mounted) {
      return;
    }
    try {
      await widget.service.save(<WebBookmark>[
        ...widget.service.bookmarks,
        created,
      ]);
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Bookmark',
        '保存网址收藏失败：${created.url}',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        context.showAppError('保存失败：$error');
      }
      return;
    }
    if (!mounted) {
      return;
    }
    AppScope.maybeOf(context)?.backupService?.markDirty();
    // 新增的书签追加在列表末尾，清掉筛选保证它一定可见。
    _searchController.clear();
    setState(() => _query = '');
    context.showAppMessage('已添加：${created.title}，点击即可打开');
  }

  Future<void> _editBookmark(WebBookmark bookmark) async {
    final updated = await showBookmarkEditorDialog(context, initial: bookmark);
    if (updated == null || !mounted) {
      return;
    }
    final next = <WebBookmark>[
      for (final item in widget.service.bookmarks)
        item.id == updated.id ? updated : item,
    ];
    try {
      await widget.service.save(next);
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Bookmark',
        '保存网址收藏修改失败：${updated.url}',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        context.showAppError('保存修改失败：$error');
      }
      return;
    }
    if (!mounted) {
      return;
    }
    AppScope.maybeOf(context)?.backupService?.markDirty();
    context.showAppMessage('已保存修改：${updated.title}');
  }

  Future<void> _deleteBookmark(WebBookmark bookmark) async {
    final confirmed = await showAppConfirm(
      context,
      title: '删除这条网址收藏？',
      message: '会删除「${bookmark.title}」这条收藏及其本地图标缓存，删除后无法恢复。',
      actionLabel: '删除',
      destructive: true,
    );
    if (!confirmed || !mounted) {
      return;
    }
    final next = widget.service.bookmarks
        .where((item) => item.id != bookmark.id)
        .toList();
    try {
      await widget.service.save(next);
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Bookmark',
        '删除网址收藏失败：${bookmark.url}',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        context.showAppError('删除失败：$error');
      }
      return;
    }
    if (!mounted) {
      return;
    }
    AppScope.maybeOf(context)?.backupService?.markDirty();
    context.showAppMessage('已删除：${bookmark.title}');
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return AlertDialog(
      title: const Row(
        children: [
          Icon(Icons.bookmarks_outlined, size: 22),
          SizedBox(width: 8),
          Text('网址收藏'),
        ],
      ),
      content: SizedBox(
        width: 520,
        height: 460,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TextField(
              controller: _searchController,
              decoration: const InputDecoration(
                labelText: '搜索',
                hintText: '按名称或网址筛选',
                prefixIcon: Icon(Icons.search_rounded, size: 18),
              ),
              onChanged: (value) =>
                  setState(() => _query = value.trim().toLowerCase()),
            ),
            const SizedBox(height: 12),
            Expanded(
              child: ListenableBuilder(
                listenable: widget.service,
                builder: (context, _) {
                  final all = widget.service.bookmarks;
                  if (all.isEmpty) {
                    return Center(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.bookmark_border_rounded,
                            size: 40,
                            color: scheme.onSurfaceVariant,
                          ),
                          const SizedBox(height: 10),
                          Text(
                            '还没有收藏的网址',
                            style: TextStyle(color: scheme.onSurfaceVariant),
                          ),
                          const SizedBox(height: 6),
                          Text(
                            '可点击「添加网址」新建收藏',
                            style: TextStyle(
                              fontSize: AppTextSizes.small,
                              color: scheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                    );
                  }
                  final bookmarks = all
                      .where(
                        (bookmark) =>
                            bookmark.title.toLowerCase().contains(_query) ||
                            bookmark.url.toLowerCase().contains(_query),
                      )
                      .toList();
                  if (bookmarks.isEmpty) {
                    return Center(
                      child: Text(
                        '没有匹配的网址',
                        style: TextStyle(color: scheme.onSurfaceVariant),
                      ),
                    );
                  }
                  return ListView.separated(
                    itemCount: bookmarks.length,
                    separatorBuilder: (_, _) => const SizedBox(height: 6),
                    itemBuilder: (context, index) {
                      final bookmark = bookmarks[index];
                      return ListTile(
                        dense: true,
                        leading: BookmarkIconAvatar(
                          key: ValueKey<String>(
                            '${bookmark.id}:${bookmark.iconFileName}',
                          ),
                          bookmark: bookmark,
                          service: widget.service,
                          size: 24,
                        ),
                        title: Text(
                          bookmark.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        subtitle: Text(
                          bookmark.url,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        trailing: PopupMenuButton<String>(
                          tooltip: '更多操作',
                          onSelected: (value) {
                            switch (value) {
                              case 'edit':
                                unawaited(_editBookmark(bookmark));
                              case 'delete':
                                unawaited(_deleteBookmark(bookmark));
                            }
                          },
                          itemBuilder: (_) => const <PopupMenuEntry<String>>[
                            PopupMenuItem<String>(
                              value: 'edit',
                              child: Row(
                                children: [
                                  Icon(Icons.edit_outlined, size: 18),
                                  SizedBox(width: 8),
                                  Text('编辑'),
                                ],
                              ),
                            ),
                            PopupMenuItem<String>(
                              value: 'delete',
                              child: Row(
                                children: [
                                  Icon(Icons.delete_outline_rounded, size: 18),
                                  SizedBox(width: 8),
                                  Text('删除'),
                                ],
                              ),
                            ),
                          ],
                        ),
                        onTap: () => Navigator.of(context).pop(bookmark),
                      );
                    },
                  );
                },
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
        FilledButton.tonalIcon(
          onPressed: () => unawaited(_addBookmark()),
          icon: const Icon(Icons.add_link_rounded, size: 18),
          label: const Text('添加网址'),
        ),
      ],
    );
  }
}

class QuickToolRunDialog extends StatelessWidget {
  const QuickToolRunDialog({
    super.key,
    required this.service,
    required this.run,
  });

  final QuickToolsService service;
  final ScriptRun run;

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: ListenableBuilder(
        listenable: service,
        builder: (context, _) {
          return Row(
            children: [
              const Icon(Icons.terminal_rounded, size: 22),
              const SizedBox(width: 8),
              Expanded(child: Text(run.label)),
              _RunStatusChip(run: run),
            ],
          );
        },
      ),
      content: SizedBox(
        width: 680,
        height: 440,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              run.scriptPath,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: AppTextSizes.body,
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 10),
            Expanded(
              child: ListenableBuilder(
                listenable: service,
                builder: (context, _) => _ScriptOutputView(run: run),
              ),
            ),
          ],
        ),
      ),
      actions: [
        ListenableBuilder(
          listenable: service,
          builder: (context, _) {
            if (!run.isRunning) {
              return const SizedBox.shrink();
            }
            return TextButton.icon(
              onPressed: () => unawaited(service.cancelRun(run)),
              icon: const Icon(Icons.stop_circle_outlined, size: 18),
              label: const Text('停止运行'),
            );
          },
        ),
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(run.isRunning ? '转入后台' : '关闭'),
        ),
      ],
    );
  }
}

class QuickToolRunsDialog extends StatefulWidget {
  const QuickToolRunsDialog({super.key, required this.service});

  final QuickToolsService service;

  @override
  State<QuickToolRunsDialog> createState() => _QuickToolRunsDialogState();
}

class _QuickToolRunsDialogState extends State<QuickToolRunsDialog> {
  String? _selectedRunId;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return AlertDialog(
      title: const Row(
        children: [
          Icon(Icons.history_rounded, size: 22),
          SizedBox(width: 8),
          Text('运行记录'),
        ],
      ),
      content: SizedBox(
        width: 820,
        height: 480,
        child: ListenableBuilder(
          listenable: widget.service,
          builder: (context, _) {
            final runs = widget.service.runs;
            if (runs.isEmpty) {
              return Center(
                child: Text(
                  '还没有运行记录',
                  style: TextStyle(color: scheme.onSurfaceVariant),
                ),
              );
            }
            final selected = _resolveSelected(runs);
            return Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SizedBox(
                  width: 250,
                  child: ListView.builder(
                    itemCount: runs.length,
                    itemBuilder: (context, index) {
                      final run = runs[index];
                      final active = run.id == selected.id;
                      return ListTile(
                        dense: true,
                        selected: active,
                        leading: run.isRunning
                            ? const SizedBox(
                                width: 18,
                                height: 18,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              )
                            : Icon(
                                run.succeeded
                                    ? Icons.check_circle_outline_rounded
                                    : Icons.error_outline_rounded,
                                size: 18,
                                color: run.succeeded
                                    ? scheme.primary
                                    : scheme.error,
                              ),
                        title: Text(
                          run.label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        subtitle: Text(
                          '${_formatTime(run.startedAt)} · ${run.statusText}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        onTap: () => setState(() => _selectedRunId = run.id),
                      );
                    },
                  ),
                ),
                const VerticalDivider(width: 1),
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.only(left: 16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                selected.label,
                                style: const TextStyle(
                                  fontSize: AppTextSizes.titleLarge,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                            if (selected.isRunning)
                              TextButton.icon(
                                onPressed: () => unawaited(
                                  widget.service.cancelRun(selected),
                                ),
                                icon: const Icon(
                                  Icons.stop_circle_outlined,
                                  size: 18,
                                ),
                                label: const Text('停止'),
                              ),
                          ],
                        ),
                        Text(
                          selected.scriptPath,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: AppTextSizes.body,
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                        const SizedBox(height: 10),
                        Expanded(child: _ScriptOutputView(run: selected)),
                      ],
                    ),
                  ),
                ),
              ],
            );
          },
        ),
      ),
      actions: [
        ListenableBuilder(
          listenable: widget.service,
          builder: (context, _) {
            final finished = widget.service.runs.any((run) => !run.isRunning);
            return TextButton(
              onPressed: finished ? widget.service.clearFinishedRuns : null,
              child: const Text('清空已结束'),
            );
          },
        ),
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('关闭'),
        ),
      ],
    );
  }

  ScriptRun _resolveSelected(List<ScriptRun> runs) {
    final selectedId = _selectedRunId;
    if (selectedId != null) {
      for (final run in runs) {
        if (run.id == selectedId) {
          return run;
        }
      }
    }
    return runs.first;
  }
}

class QuickToolsManagerDialog extends StatelessWidget {
  const QuickToolsManagerDialog({super.key, required this.service});

  final QuickToolsService service;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return AlertDialog(
      title: const Row(
        children: [
          Icon(Icons.tune_rounded, size: 22),
          SizedBox(width: 8),
          Text('管理快捷入口'),
        ],
      ),
      content: SizedBox(
        width: 600,
        height: 480,
        child: ListenableBuilder(
          listenable: service,
          builder: (context, _) {
            final tools = service.tools;
            final candidates = service.availableProviders;
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  '内置入口可以打开或关闭，脚本入口可以调整脚本路径、参数、工作目录、'
                  '运行方式和完成后可打开的产物。',
                  style: TextStyle(
                    fontSize: AppTextSizes.body,
                    height: 1.5,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 12),
                Expanded(
                  child: ListView(
                    children: [
                      for (final tool in tools)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 6),
                          child: _QuickToolTile(
                            tool: tool,
                            onEdit: tool.builtIn
                                ? null
                                : () => unawaited(_editTool(context, tool)),
                            onDelete: () =>
                                unawaited(_deleteTool(context, tool)),
                          ),
                        ),
                      if (candidates.isNotEmpty) ...[
                        const SizedBox(height: 10),
                        Text(
                          '可添加的内置入口',
                          style: TextStyle(
                            fontSize: AppTextSizes.small,
                            fontWeight: FontWeight.w600,
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                        const SizedBox(height: 6),
                        for (final provider in candidates)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 6),
                            child: _QuickToolCandidateTile(
                              provider: provider,
                              onAdd: () => unawaited(
                                service.setBuiltInEnabled(
                                  provider.tool.id,
                                  true,
                                ),
                              ),
                            ),
                          ),
                      ],
                    ],
                  ),
                ),
                const SizedBox(height: 12),
                Align(
                  alignment: Alignment.centerLeft,
                  child: FilledButton.tonalIcon(
                    onPressed: () => unawaited(_addTool(context)),
                    icon: const Icon(Icons.add_rounded, size: 18),
                    label: const Text('新增脚本入口'),
                  ),
                ),
              ],
            );
          },
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('完成'),
        ),
      ],
    );
  }

  Future<void> _addTool(BuildContext context) async {
    final tool = await showQuickToolEditorDialog(context);
    if (tool == null) {
      return;
    }
    await service.addTool(tool);
  }

  Future<void> _editTool(BuildContext context, QuickTool tool) async {
    final updated = await showQuickToolEditorDialog(context, initial: tool);
    if (updated == null) {
      return;
    }
    await service.updateTool(updated);
  }

  Future<void> _deleteTool(BuildContext context, QuickTool tool) async {
    final message = tool.builtIn
        ? '会把「${tool.label}」从顶部快捷栏移除，之后可以在「可添加的内置入口」里重新加回来。'
        : '会删除「${tool.label}」这条脚本入口，脚本文件本身不会被删除。';
    final confirmed = await showAppConfirm(
      context,
      title: tool.builtIn ? '移除这个快捷入口？' : '删除这个快捷入口？',
      message: message,
      actionLabel: tool.builtIn ? '移除' : '删除',
      destructive: true,
    );
    if (!confirmed || !context.mounted) {
      return;
    }
    try {
      await service.removeTool(tool.id);
      if (context.mounted) {
        context.showAppMessage(
          tool.builtIn ? '已移除「${tool.label}」' : '已删除「${tool.label}」',
        );
      }
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Home',
        '删除快捷入口失败：${tool.label}',
        error: error,
        stackTrace: stackTrace,
      );
      if (context.mounted) {
        context.showAppError('删除失败：$error');
      }
    }
  }
}

class _QuickToolTile extends StatelessWidget {
  const _QuickToolTile({
    required this.tool,
    required this.onEdit,
    required this.onDelete,
  });

  final QuickTool tool;
  final VoidCallback? onEdit;
  final VoidCallback? onDelete;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final subtitle = tool.builtIn ? '内置入口，可关闭' : tool.scriptPath;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: scheme.outlineVariant.withValues(alpha: 0.4)),
      ),
      child: Row(
        children: [
          Icon(quickToolIconFor(tool.iconKey), size: 20, color: scheme.primary),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  tool.label,
                  style: const TextStyle(
                    fontSize: AppTextSizes.bodyLarge,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  subtitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: AppTextSizes.small,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
          if (!tool.builtIn)
            IconButton(
              tooltip: '编辑',
              onPressed: onEdit,
              icon: const Icon(Icons.edit_outlined, size: 18),
            ),
          IconButton(
            tooltip: tool.builtIn ? '移除' : '删除',
            onPressed: onDelete,
            icon: Icon(
              tool.builtIn
                  ? Icons.remove_circle_outline_rounded
                  : Icons.delete_outline_rounded,
              size: 18,
              color: scheme.error,
            ),
          ),
        ],
      ),
    );
  }
}

/// 还没启用的内置入口：只展示名称与「添加」按钮。
class _QuickToolCandidateTile extends StatelessWidget {
  const _QuickToolCandidateTile({required this.provider, required this.onAdd});

  final QuickToolProvider provider;
  final VoidCallback onAdd;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final tool = provider.tool;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: scheme.outlineVariant.withValues(alpha: 0.4)),
      ),
      child: Row(
        children: [
          Icon(
            quickToolIconFor(tool.iconKey),
            size: 20,
            color: scheme.onSurfaceVariant,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              tool.label,
              style: const TextStyle(fontSize: AppTextSizes.body),
            ),
          ),
          TextButton(onPressed: onAdd, child: const Text('添加')),
        ],
      ),
    );
  }
}

Future<QuickTool?> showQuickToolEditorDialog(
  BuildContext context, {
  QuickTool? initial,
}) {
  return showDialog<QuickTool>(
    context: context,
    builder: (_) => QuickToolEditorDialog(initial: initial),
  );
}

class QuickToolEditorDialog extends StatefulWidget {
  const QuickToolEditorDialog({super.key, this.initial});

  final QuickTool? initial;

  @override
  State<QuickToolEditorDialog> createState() => _QuickToolEditorDialogState();
}

class _QuickToolEditorDialogState extends State<QuickToolEditorDialog> {
  late final TextEditingController _labelController = TextEditingController(
    text: widget.initial?.label ?? '',
  );
  late final TextEditingController _scriptPathController =
      TextEditingController(text: widget.initial?.scriptPath ?? '');
  late final TextEditingController _argumentsController = TextEditingController(
    text: widget.initial?.argumentsLine ?? '',
  );
  late final TextEditingController _workingDirectoryController =
      TextEditingController(text: widget.initial?.workingDirectory ?? '');
  late final TextEditingController _artifactPatternController =
      TextEditingController(text: widget.initial?.artifactPattern ?? '');

  late String _iconKey = widget.initial?.iconKey ?? 'play';
  late bool _runInBackground = widget.initial?.runInBackground ?? true;
  String? _error;

  @override
  void dispose() {
    _labelController.dispose();
    _scriptPathController.dispose();
    _argumentsController.dispose();
    _workingDirectoryController.dispose();
    _artifactPatternController.dispose();
    super.dispose();
  }

  Future<void> _pickScript() async {
    final result = await FilePicker.platform.pickFiles(
      dialogTitle: '选择脚本',
      type: FileType.custom,
      allowedExtensions: const ['bat', 'cmd', 'ps1', 'exe'],
    );
    final path = result?.files.single.path;
    if (path == null || path.isEmpty) {
      return;
    }
    _scriptPathController.text = path;
  }

  Future<void> _pickWorkingDirectory() async {
    final path = await FilePicker.platform.getDirectoryPath(
      dialogTitle: '选择工作目录',
    );
    if (path == null || path.isEmpty) {
      return;
    }
    _workingDirectoryController.text = path;
  }

  void _save() {
    final label = _labelController.text.trim();
    final scriptPath = _scriptPathController.text.trim();
    if (label.isEmpty) {
      setState(() => _error = '请填写入口名称');
      return;
    }
    if (scriptPath.isEmpty) {
      setState(() => _error = '请填写脚本路径');
      return;
    }
    final workingDirectory = _workingDirectoryController.text.trim();
    final tool = QuickTool(
      id: widget.initial?.id ?? QuickToolsService.newToolId(),
      iconKey: _iconKey,
      label: label,
      kind: QuickToolKind.script,
      scriptPath: scriptPath,
      arguments: splitArguments(_argumentsController.text),
      workingDirectory: workingDirectory.isEmpty ? null : workingDirectory,
      runInBackground: _runInBackground,
      artifactPattern: _artifactPatternController.text.trim(),
    );
    Navigator.of(context).pop(tool);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return AlertDialog(
      title: Text(widget.initial == null ? '新增脚本入口' : '编辑脚本入口'),
      content: SizedBox(
        width: 560,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextField(
                controller: _labelController,
                decoration: const InputDecoration(
                  labelText: '入口名称',
                  hintText: '例如：打包调试',
                ),
              ),
              const SizedBox(height: 12),
              DropdownButtonFormField<String>(
                initialValue: _iconKey,
                decoration: const InputDecoration(labelText: '图标'),
                items: [
                  for (final option in quickToolIconOptions)
                    DropdownMenuItem(
                      value: option.key,
                      child: Row(
                        children: [
                          Icon(option.icon, size: 18),
                          const SizedBox(width: 8),
                          Text(option.label),
                        ],
                      ),
                    ),
                ],
                onChanged: (value) {
                  if (value == null) {
                    return;
                  }
                  setState(() => _iconKey = value);
                },
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _scriptPathController,
                decoration: InputDecoration(
                  labelText: '脚本路径',
                  hintText: r'D:\path\to\script.bat',
                  suffixIcon: IconButton(
                    tooltip: '选择脚本',
                    onPressed: () => unawaited(_pickScript()),
                    icon: const Icon(Icons.folder_open_rounded, size: 18),
                  ),
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _argumentsController,
                decoration: const InputDecoration(
                  labelText: '参数（可选）',
                  hintText: '--out=dist --verbose',
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _workingDirectoryController,
                decoration: InputDecoration(
                  labelText: '工作目录（可选）',
                  hintText: '留空时使用脚本所在目录',
                  suffixIcon: IconButton(
                    tooltip: '选择工作目录',
                    onPressed: () => unawaited(_pickWorkingDirectory()),
                    icon: const Icon(
                      Icons.drive_folder_upload_outlined,
                      size: 18,
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _artifactPatternController,
                decoration: const InputDecoration(
                  labelText: '完成后可打开的产物（可选）',
                  hintText: r'D:\proj\dist\debug\admin\*\geo_client_admin.exe',
                  helperText: '支持 *、? 与 ** 通配符；运行成功后取最新的那个文件，在「任务」里可一键打开。',
                  helperMaxLines: 2,
                ),
              ),
              const SizedBox(height: 8),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                value: _runInBackground,
                onChanged: (value) => setState(() => _runInBackground = value),
                title: const Text('后台运行'),
                subtitle: const Text(
                  '开启后点击入口只提示已开始，不自动弹出输出窗口；可在左侧「任务」或设置的「运行记录」中查看。',
                ),
                secondary: const Icon(Icons.layers_outlined, size: 20),
              ),
              if (_error != null) ...[
                const SizedBox(height: 4),
                Text(
                  _error!,
                  style: TextStyle(
                    fontSize: AppTextSizes.body,
                    color: scheme.error,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(onPressed: _save, child: const Text('保存')),
      ],
    );
  }
}

class _ScriptOutputView extends StatelessWidget {
  const _ScriptOutputView({required this.run});

  final ScriptRun run;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final output = run.output;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest.withValues(alpha: 0.5),
        borderRadius: BorderRadius.circular(8),
      ),
      child: SingleChildScrollView(
        child: SelectableText(
          output.isEmpty ? '等待输出…' : output,
          style: const TextStyle(
            fontFamily: 'Consolas',
            fontSize: AppTextSizes.body,
          ),
        ),
      ),
    );
  }
}

class _RunStatusChip extends StatelessWidget {
  const _RunStatusChip({required this.run});

  final ScriptRun run;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final color = run.isRunning
        ? scheme.primary
        : run.succeeded
        ? scheme.primary
        : scheme.error;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Text(
        run.statusText,
        style: TextStyle(
          fontSize: AppTextSizes.small,
          fontWeight: FontWeight.w600,
          color: color,
        ),
      ),
    );
  }
}

String _formatTime(DateTime time) {
  String two(int value) => value.toString().padLeft(2, '0');
  return '${two(time.hour)}:${two(time.minute)}:${two(time.second)}';
}
