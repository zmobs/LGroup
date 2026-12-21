import 'dart:async';

import 'package:flutter/material.dart';

import 'package:dobuilder_app_kit/core/app_confirm.dart';
import 'package:dobuilder_app_kit/core/app_feedback.dart';
import 'package:dobuilder_app_kit/core/app_logger.dart';
import 'package:dobuilder_app_kit/core/formatters.dart';
import 'package:dobuilder_app_kit/models/backup_models.dart';
import 'package:dobuilder_app_kit/services/backup/backup_service.dart';
import 'package:dobuilder_app_kit/widgets/empty_state.dart';
import 'package:dobuilder_app_kit/core/design_tokens.dart';

/// 回收站面板，嵌入「备份」页内显示（已从一级导航移除）。
///
/// 外层页头、页面留白与切换入口统一由 [BackupPage] 提供，本组件只渲染
/// 回收站列表本身。
class TrashPage extends StatefulWidget {
  const TrashPage({super.key, required this.service, this.isActive = true});

  final BackupService service;

  /// 是否处于前台。隐藏时不在挂载阶段拉取回收站列表，首次激活后再加载。
  final bool isActive;

  @override
  State<TrashPage> createState() => _TrashPageState();
}

class _TrashPageState extends State<TrashPage> {
  List<BackupTrashEntry> _entries = const [];
  bool _loading = false;
  bool _busy = false;
  String? _error;
  String? _activePath;
  bool _started = false;

  BackupService get _service => widget.service;

  @override
  void initState() {
    super.initState();
    if (widget.isActive) {
      _start();
    }
  }

  @override
  void didUpdateWidget(TrashPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.isActive && !_started) {
      _start();
    }
  }

  void _start() {
    if (_started) {
      return;
    }
    _started = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        unawaited(_load());
      }
    });
  }

  Future<void> _load() async {
    if (!_service.hasEnabledDestination) {
      setState(() {
        _entries = const [];
        _error = '请先在「备份」中启用至少一个备份位置';
      });
      return;
    }
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final entries = await _service.loadTrash();
      if (!mounted) {
        return;
      }
      setState(() {
        _entries = entries;
        _loading = false;
      });
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Backup',
        '加载回收站列表失败',
        error: error,
        stackTrace: stackTrace,
      );
      if (!mounted) {
        return;
      }
      setState(() {
        _loading = false;
        _error = error is BackupException ? error.message : '$error';
      });
    }
  }

  Future<void> _restore(BackupTrashEntry entry) async {
    if (_busy) {
      return;
    }
    setState(() {
      _busy = true;
      _activePath = _entryKey(entry);
    });
    try {
      final message = await _service.restoreTrashEntry(entry);
      if (!mounted) {
        return;
      }
      _showMessage(message);
      await _load();
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Backup',
        '从回收站恢复失败：${entry.name}',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        context.showAppError(
          error is BackupException ? error.message : '$error',
        );
      }
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _activePath = null;
        });
      }
    }
  }

  Future<void> _delete(BackupTrashEntry entry) async {
    final confirmed = await showAppConfirm(
      context,
      title: '彻底删除？',
      message: '该文件会从「${entry.destinationName}」的回收站中永久删除，无法再恢复。',
      actionLabel: '删除',
      destructive: true,
    );
    if (!confirmed) {
      return;
    }
    setState(() {
      _busy = true;
      _activePath = _entryKey(entry);
    });
    try {
      await _service.deleteTrashEntry(entry);
      if (!mounted) {
        return;
      }
      _showMessage('已彻底删除');
      await _load();
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Backup',
        '彻底删除回收站记录失败：${entry.name}',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        context.showAppError(
          error is BackupException ? error.message : '$error',
        );
      }
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _activePath = null;
        });
      }
    }
  }

  Future<void> _empty() async {
    final confirmed = await showAppConfirm(
      context,
      title: '清空回收站？',
      message: '所有已启用备份位置的回收站文件都会被永久删除，无法再恢复。',
      actionLabel: '清空',
      destructive: true,
    );
    if (!confirmed) {
      return;
    }
    setState(() => _busy = true);
    try {
      await _service.emptyTrash();
      if (!mounted) {
        return;
      }
      _showMessage('回收站已清空');
      await _load();
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Backup',
        '清空回收站失败',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        context.showAppError(
          error is BackupException ? error.message : '$error',
        );
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  void _showMessage(String message) => context.showAppMessage(message);

  @override
  Widget build(BuildContext context) {
    // 回收站不再占用一级导航，作为「备份」页内的视图渲染：外层页头、
    // 页面留白与切换入口统一由 BackupPage 提供，这里只输出回收站面板本身。
    final scheme = Theme.of(context).colorScheme;

    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 920),
        child: Container(
          decoration: BoxDecoration(
            color: scheme.surfaceContainerLow,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
              color: scheme.outlineVariant.withValues(alpha: 0.45),
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _buildToolbar(context),
              Divider(
                height: 1,
                color: scheme.outlineVariant.withValues(alpha: 0.4),
              ),
              Expanded(child: _buildBody(context)),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildToolbar(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 14, 14, 14),
      child: Row(
        children: [
          Icon(
            Icons.restore_from_trash_rounded,
            size: 18,
            color: scheme.onSurfaceVariant,
          ),
          const SizedBox(width: 8),
          Text(
            _entries.isEmpty ? '暂无已删除文件' : '共 ${_entries.length} 个已删除文件',
            style: TextStyle(
              fontSize: AppTextSizes.body,
              fontWeight: FontWeight.w600,
              color: scheme.onSurface,
            ),
          ),
          const Spacer(),
          IconButton(
            onPressed: _loading || _busy ? null : _load,
            icon: const Icon(Icons.refresh_rounded, size: 19),
            tooltip: '刷新',
            visualDensity: VisualDensity.compact,
          ),
          TextButton.icon(
            onPressed: _entries.isEmpty || _busy ? null : _empty,
            icon: const Icon(Icons.delete_sweep_outlined, size: 18),
            label: const Text('清空回收站'),
          ),
        ],
      ),
    );
  }

  Widget _buildBody(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;

    if (_loading && _entries.isEmpty) {
      return const Center(
        child: SizedBox(
          width: 24,
          height: 24,
          child: CircularProgressIndicator(strokeWidth: 2.4),
        ),
      );
    }

    final error = _error;
    if (error != null && error.isNotEmpty && _entries.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.cloud_off_rounded,
                size: 30,
                color: scheme.onSurfaceVariant.withValues(alpha: 0.5),
              ),
              const SizedBox(height: 10),
              Text(
                error,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: AppTextSizes.body,
                  color: scheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 12),
              OutlinedButton(onPressed: _load, child: const Text('重试')),
            ],
          ),
        ),
      );
    }

    if (_entries.isEmpty) {
      return const EmptyState(
        icon: Icons.delete_outline_rounded,
        title: '回收站是空的',
        message: '删除的日记和附件会先移动到对应备份位置的回收站，随时可以恢复。',
      );
    }

    return ListView.separated(
      padding: const EdgeInsets.symmetric(vertical: 6),
      itemCount: _entries.length,
      separatorBuilder: (_, _) => Divider(
        height: 1,
        indent: 16,
        endIndent: 16,
        color: scheme.outlineVariant.withValues(alpha: 0.3),
      ),
      itemBuilder: (context, index) {
        final entry = _entries[index];
        return _buildRow(context, entry);
      },
    );
  }

  Widget _buildRow(BuildContext context, BackupTrashEntry entry) {
    final scheme = Theme.of(context).colorScheme;
    final active = _activePath == _entryKey(entry);
    final isImage = RegExp(
      r'\.(png|jpe?g|gif|webp|bmp)$',
      caseSensitive: false,
    ).hasMatch(entry.name);

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 8, 10),
      child: Row(
        children: [
          Container(
            width: 32,
            height: 32,
            decoration: BoxDecoration(
              color: scheme.surfaceContainerHigh,
              borderRadius: BorderRadius.circular(6),
            ),
            child: Icon(
              entry.isDatabase
                  ? Icons.key_rounded
                  : isImage
                  ? Icons.image_outlined
                  : Icons.description_outlined,
              size: 17,
              color: scheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  entry.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: AppTextSizes.body,
                    fontWeight: FontWeight.w500,
                    color: scheme.onSurface,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  '${entry.destinationName} · '
                  '${_displayDirectory(entry.relativePath)} · '
                  '${formatBytes(entry.size)} · '
                  '${formatDateTime(entry.deletedAt)}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: AppTextSizes.caption,
                    color: scheme.onSurfaceVariant.withValues(alpha: 0.7),
                  ),
                ),
              ],
            ),
          ),
          if (active)
            const Padding(
              padding: EdgeInsets.symmetric(horizontal: 12),
              child: SizedBox(
                width: 16,
                height: 16,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            )
          else
            PopupMenuButton<String>(
              tooltip: '操作',
              enabled: !_busy,
              onSelected: (value) {
                if (value == 'restore') {
                  unawaited(_restore(entry));
                } else if (value == 'delete') {
                  unawaited(_delete(entry));
                }
              },
              itemBuilder: (context) => [
                PopupMenuItem(
                  value: 'restore',
                  child: Row(
                    children: [
                      const Icon(
                        Icons.settings_backup_restore_rounded,
                        size: 18,
                      ),
                      const SizedBox(width: 10),
                      Text(entry.isDatabase ? '下载密码库副本' : '恢复到本地'),
                    ],
                  ),
                ),
                const PopupMenuItem(
                  value: 'delete',
                  child: Row(
                    children: [
                      Icon(Icons.delete_forever_outlined, size: 18),
                      SizedBox(width: 10),
                      Text('彻底删除'),
                    ],
                  ),
                ),
              ],
              icon: const Icon(Icons.more_horiz_rounded, size: 19),
            ),
        ],
      ),
    );
  }

  String _entryKey(BackupTrashEntry entry) =>
      '${entry.destinationId}|${entry.remotePath}';

  String _displayDirectory(String relativePath) {
    if (relativePath.startsWith('db/')) {
      return '密码库';
    }
    if (relativePath.contains('/attachments/')) {
      return '日记附件';
    }
    if (relativePath.startsWith('diary/')) {
      return '日记';
    }
    return relativePath;
  }
}
