import 'dart:async';

import 'package:flutter/material.dart';

import '../core/app_confirm.dart';
import '../core/app_feedback.dart';
import '../core/app_logger.dart';
import '../core/app_text_styles.dart';
import '../core/design_tokens.dart';
import 'app_loading.dart';
import '../data/project_memory_store.dart';
import '../models/project_memory.dart';
import '../services/projects/project_memory_sync.dart';

/// 工程工作区里的「记忆」面板：查看 / 手动新增 / 删除 / 刷新同步。
///
/// 记忆本身由规则派生与用户手写产生；这里只做展示与维护，不触发大模型。
class ProjectMemoryPanel extends StatefulWidget {
  const ProjectMemoryPanel({
    super.key,
    required this.projectId,
    required this.store,
    this.sync,
    this.localId,
    this.onChanged,
  });

  /// 云端工程 id（`pj_xxx`）；未登录时为本地 id。
  final String projectId;

  /// 登录前的本地 id，用于把离线记下的条目录入账号记忆。
  final String? localId;

  final ProjectMemoryStore store;
  final ProjectMemorySync? sync;
  final VoidCallback? onChanged;

  @override
  State<ProjectMemoryPanel> createState() => _ProjectMemoryPanelState();
}

class _ProjectMemoryPanelState extends State<ProjectMemoryPanel> {
  ProjectMemoryDoc? _doc;
  bool _loading = true;
  bool _busy = false;
  String _error = '';

  bool get _isLocalOnly =>
      widget.sync == null || widget.projectId.startsWith('local_');

  @override
  void initState() {
    super.initState();
    unawaited(_load(remote: true));
  }

  @override
  void didUpdateWidget(ProjectMemoryPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.projectId != widget.projectId) {
      unawaited(_load(remote: true));
    }
  }

  Future<void> _load({required bool remote}) async {
    setState(() {
      _loading = true;
      _error = '';
    });
    try {
      final localId = widget.localId;
      if (localId != null && localId != widget.projectId) {
        await widget.store.migrateLocal(localId, widget.projectId);
      }
      final sync = widget.sync;
      if (remote && sync != null && !_isLocalOnly) {
        await sync.sync(widget.projectId);
      }
      final doc = await widget.store.load(widget.projectId);
      if (!mounted) {
        return;
      }
      setState(() {
        _doc = doc;
        _loading = false;
      });
    } catch (error, stackTrace) {
      AppLogger.instance.warn(
        'ProjectMemory',
        '加载工程记忆失败：${widget.projectId}',
        error: error,
        stackTrace: stackTrace,
      );
      if (!mounted) {
        return;
      }
      setState(() {
        _loading = false;
        _error = '加载工程记忆失败：$error';
      });
    }
  }

  Future<void> _addEntry() async {
    final text = await showDialog<String?>(
      context: context,
      builder: (dialogContext) => const _AddMemoryDialog(),
    );
    if (text == null || text.trim().isEmpty) {
      return;
    }
    await _runMutation(() async {
      final deviceId = await widget.store.deviceId();
      await widget.store.remember(
        widget.projectId,
        text: text,
        deviceId: deviceId,
        platform: _platform,
      );
    });
  }

  Future<void> _deleteEntry(ProjectMemoryEntry entry) async {
    final confirmed = await showAppConfirm(
      context,
      title: '删除这条工程记忆？',
      message: entry.text,
      actionLabel: '删除',
      destructive: true,
    );
    if (!confirmed) {
      return;
    }
    await _runMutation(() async {
      final deviceId = await widget.store.deviceId();
      await widget.store.forget(widget.projectId, entry.id, deviceId: deviceId);
    });
  }

  Future<void> _runMutation(Future<void> Function() action) async {
    setState(() => _busy = true);
    try {
      await action();
      final sync = widget.sync;
      if (sync != null && !_isLocalOnly) {
        await sync.sync(widget.projectId);
      }
      final doc = await widget.store.load(widget.projectId);
      if (!mounted) {
        return;
      }
      setState(() {
        _doc = doc;
        _busy = false;
      });
      widget.onChanged?.call();
    } catch (error) {
      AppLogger.instance.warn('ProjectMemory', '更新工程记忆失败', error: error);
      if (mounted) {
        setState(() => _busy = false);
        context.showAppError('更新工程记忆失败：$error');
      }
    }
  }

  String get _platform {
    if (Theme.of(context).platform == TargetPlatform.windows) {
      return 'windows';
    }
    if (Theme.of(context).platform == TargetPlatform.macOS) {
      return 'macos';
    }
    if (Theme.of(context).platform == TargetPlatform.linux) {
      return 'linux';
    }
    return 'unknown';
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final doc = _doc;
    if (_loading && doc == null) {
      return const Center(child: AppLoadingIndicator(size: AppLoadingSize.md));
    }
    final visible = doc?.visible ?? const <ProjectMemoryEntry>[];
    return Container(
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(AppRadii.lg),
        border: Border.all(color: scheme.outlineVariant),
      ),
      padding: const EdgeInsets.all(AppSpacing.lg),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(
                Icons.psychology_alt_outlined,
                size: AppSpacing.xl,
                color: scheme.primary,
              ),
              const AppGap.sm(),
              Text('工程记忆', style: AppTextStyles.sectionTitle(scheme)),
              const AppGap.sm(),
              Text('${visible.length} 条', style: AppTextStyles.small(scheme)),
              const Spacer(),
              if (_busy) ...[
                const AppLoadingIndicator(
                  size: AppLoadingSize.md,
                  strokeWidth: 2,
                ),
                const AppGap.md(),
              ],
              TextButton.icon(
                onPressed: _busy ? null : () => unawaited(_load(remote: true)),
                icon: const Icon(Icons.refresh_rounded, size: 18),
                label: const Text('刷新'),
              ),
              const AppGap.xs(),
              FilledButton.tonalIcon(
                onPressed: _busy ? null : _addEntry,
                icon: const Icon(Icons.add_rounded, size: 18),
                label: const Text('新增'),
              ),
            ],
          ),
          if (_isLocalOnly) ...[
            const AppGap.md(),
            _HintBar(text: '该工程没有远程地址或尚未登录，记忆只保存在本机，不会同步到其它设备。'),
          ],
          if (_error.isNotEmpty) ...[
            const AppGap.md(),
            _HintBar(text: _error, error: true),
          ],
          const AppGap.md(),
          Expanded(
            child: visible.isEmpty
                ? Center(
                    child: Text(
                      '还没有工程记忆。\n执行构建 / 运行后会自动生成步骤，也可以手动新增。',
                      textAlign: TextAlign.center,
                      style: AppTextStyles.bodyMuted(scheme),
                    ),
                  )
                : ListView.separated(
                    itemCount: visible.length,
                    separatorBuilder: (context, index) => const AppGap.sm(),
                    itemBuilder: (context, index) => _MemoryTile(
                      entry: visible[index],
                      onDelete: _busy
                          ? null
                          : () => unawaited(_deleteEntry(visible[index])),
                    ),
                  ),
          ),
        ],
      ),
    );
  }
}

class _AddMemoryDialog extends StatefulWidget {
  const _AddMemoryDialog();

  @override
  State<_AddMemoryDialog> createState() => _AddMemoryDialogState();
}

class _AddMemoryDialogState extends State<_AddMemoryDialog> {
  final TextEditingController _controller = TextEditingController();
  ProjectMemoryKind _kind = ProjectMemoryKind.fact;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('新增工程记忆'),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            DropdownButtonFormField<ProjectMemoryKind>(
              initialValue: _kind,
              decoration: const InputDecoration(labelText: '类型'),
              items: <DropdownMenuItem<ProjectMemoryKind>>[
                for (final item in ProjectMemoryKind.values)
                  DropdownMenuItem<ProjectMemoryKind>(
                    value: item,
                    child: Text(item.label),
                  ),
              ],
              onChanged: (value) {
                if (value != null) {
                  setState(() => _kind = value);
                }
              },
            ),
            const AppGap.md(),
            TextField(
              controller: _controller,
              autofocus: true,
              maxLength: ProjectMemoryEntry.maxTextLength,
              maxLines: 3,
              minLines: 1,
              decoration: const InputDecoration(
                labelText: '内容',
                hintText: '例如：默认用 release 构建，产物在 build/release',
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
          onPressed: () => Navigator.of(context).pop(_controller.text),
          child: const Text('保存'),
        ),
      ],
    );
  }
}

class _MemoryTile extends StatelessWidget {
  const _MemoryTile({required this.entry, this.onDelete});

  final ProjectMemoryEntry entry;
  final VoidCallback? onDelete;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final meta = <String>[
      entry.source.label,
      if (entry.platform.trim().isNotEmpty) entry.platform,
      _formatDate(entry.updatedAt),
    ].join(' · ');
    return Container(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.md,
        AppSpacing.sm,
        AppSpacing.xs,
        AppSpacing.sm,
      ),
      decoration: BoxDecoration(
        color: scheme.surface,
        borderRadius: BorderRadius.circular(AppRadii.md),
        border: Border.all(color: scheme.outlineVariant),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: AppSpacing.xxs),
            child: _KindChip(kind: entry.kind),
          ),
          const AppGap.sm(),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(entry.text, style: AppTextStyles.body(scheme)),
                const AppGap.xs(),
                Text(meta, style: AppTextStyles.small(scheme)),
              ],
            ),
          ),
          IconButton(
            onPressed: onDelete,
            icon: const Icon(Icons.delete_outline_rounded, size: 18),
            tooltip: '删除这条记忆',
            visualDensity: VisualDensity.compact,
          ),
        ],
      ),
    );
  }

  static String _formatDate(DateTime value) {
    String two(int number) => number.toString().padLeft(2, '0');
    return '${value.year}-${two(value.month)}-${two(value.day)}';
  }
}

class _KindChip extends StatelessWidget {
  const _KindChip({required this.kind});

  final ProjectMemoryKind kind;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final color = switch (kind) {
      ProjectMemoryKind.preference => scheme.primary,
      ProjectMemoryKind.step => scheme.tertiary,
      ProjectMemoryKind.fact => scheme.secondary,
    };
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.sm,
        vertical: AppSpacing.xxs,
      ),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(AppRadii.pill),
      ),
      child: Text(
        kind.label,
        style: AppTextStyles.caption(scheme).copyWith(color: color),
      ),
    );
  }
}

class _HintBar extends StatelessWidget {
  const _HintBar({required this.text, this.error = false});

  final String text;
  final bool error;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final color = error ? scheme.error : scheme.onSurfaceVariant;
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.md,
        vertical: AppSpacing.sm,
      ),
      decoration: BoxDecoration(
        color: (error ? scheme.errorContainer : scheme.surfaceContainerHighest)
            .withValues(alpha: 0.5),
        borderRadius: BorderRadius.circular(AppRadii.md),
      ),
      child: Text(
        text,
        style: AppTextStyles.small(scheme).copyWith(color: color),
      ),
    );
  }
}
