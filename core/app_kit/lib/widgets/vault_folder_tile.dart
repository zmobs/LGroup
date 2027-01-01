import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/app_confirm.dart';
import '../core/app_feedback.dart';
import '../core/app_logger.dart';
import '../core/design_tokens.dart';
import '../models/vault_basis.dart';
import '../models/vault_folder.dart';
import '../services/vault/vault_folder_service.dart';
import 'vault_countdown.dart';
import 'vault_name_dialog.dart';

/// 文件夹凭据卡片右侧「更多」菜单里的低频操作。
enum VaultFolderMenuAction { rename, restorePrevious, remove }

/// 一行文件夹凭据。
///
/// 保险箱页的混合列表与「数据与安全」弹窗共用这一份实现，行为完全一致：
/// 默认处于加密态，点「进入明文（默认 60 分钟）」后才解密出工作目录并显示
/// 倒计时；明文阶段可打开工作目录、复制稳定路径或立即加密，倒计时结束自动
/// 回到加密态。「恢复上一版」与「移除」属于低频 / 破坏性操作，收进右侧
/// 「更多」菜单，避免与常用按钮抢位置。恢复项只在明文阶段且确有上一版时出现。
///
/// 不提供手动「立即同步」：改动由轮询自动提交，备份前会自动刷盘，锁定/退出
/// 也会强制提交一次，所以没有需要用户按的同步开关。
/// `AGENTS.md` / `SKILL.md` 由挂载流程自动生成，同样不设手动刷新入口。
class VaultFolderTile extends StatefulWidget {
  const VaultFolderTile({
    super.key,
    required this.service,
    required this.folder,
    this.onRemoved,
  });

  final VaultFolderService service;
  final VaultFolder folder;

  /// 文件夹凭据被移除（密文已删除）后回调，宿主可据此清掉账号上的引用选项。
  final VoidCallback? onRemoved;

  @override
  State<VaultFolderTile> createState() => _VaultFolderTileState();
}

class _VaultFolderTileState extends State<VaultFolderTile> {
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    widget.service.addListener(_onServiceChanged);
  }

  @override
  void didUpdateWidget(VaultFolderTile oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.service, widget.service)) {
      oldWidget.service.removeListener(_onServiceChanged);
      widget.service.addListener(_onServiceChanged);
    }
  }

  @override
  void dispose() {
    widget.service.removeListener(_onServiceChanged);
    super.dispose();
  }

  void _onServiceChanged() {
    if (mounted) {
      setState(() {});
    }
  }

  Future<void> _enterPlaintext() async {
    if (_busy) {
      return;
    }
    setState(() => _busy = true);
    try {
      await widget.service.mountFolder(widget.folder.id);
      if (mounted) {
        _showMessage('已进入明文阶段，倒计时结束会自动加密');
      }
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Vault',
        '进入明文阶段失败',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        _showError('进入明文阶段失败：$error');
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _extendPlaintext() async {
    if (_busy) {
      return;
    }
    setState(() => _busy = true);
    try {
      await widget.service.extendPlaintext(widget.folder.id);
      if (mounted) {
        _showMessage(
          '已续期（${widget.service.defaultPlaintextDuration.inMinutes} 分钟）',
        );
      }
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Vault',
        '明文阶段续期失败',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        _showError('续期失败：$error');
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _lockNow() async {
    if (_busy) {
      return;
    }
    setState(() => _busy = true);
    try {
      await widget.service.lockFolder(widget.folder.id);
      if (mounted) {
        _showMessage('已结束明文阶段，内容已加密');
      }
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Vault',
        '结束明文阶段失败',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        _showError('结束明文阶段失败：$error');
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _renameFolder() async {
    if (_busy) {
      return;
    }
    final title = vaultBasisDescriptor(VaultBasisKind.folder).title;
    final name = await VaultNameDialog.show(
      context,
      title: '重命名$title',
      initialName: _folderName(),
      helper: '名称只是显示用的别名，不会影响已经交给外部程序的稳定路径。',
    );
    if (!mounted || name == null) {
      return;
    }
    final trimmed = name.trim();
    if (trimmed == _folderName()) {
      return;
    }
    setState(() => _busy = true);
    try {
      await widget.service.renameFolder(widget.folder.id, trimmed);
      if (mounted) {
        _showMessage('已重命名为「$trimmed」');
      }
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Vault',
        '重命名文件夹凭据失败',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        _showError('重命名失败：$error');
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _removeFolder() async {
    if (_busy) {
      return;
    }
    final confirmed = await showAppConfirm(
      context,
      title: '移除文件夹凭据？',
      message:
          '将删除「${_folderName()}」在保险箱中的密文和本地工作目录，'
          '本地无法撤销。\n'
          '源目录与已上传的备份不会被删除，必要时可从备份恢复。',
      actionLabel: '移除',
      destructive: true,
    );
    if (!confirmed || !mounted) {
      return;
    }
    setState(() => _busy = true);
    try {
      await widget.service.removeFolder(widget.folder.id);
      widget.onRemoved?.call();
      if (mounted) {
        _showMessage('已移除文件夹凭据');
      }
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Vault',
        '移除文件夹凭据失败：${_folderName()}',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        _showError('移除文件夹凭据失败：$error');
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _restorePrevious() async {
    final paths = widget.service.previousPaths(widget.folder.id);
    if (paths.isEmpty) {
      _showMessage('当前没有可恢复的上一版文件');
      return;
    }
    final scheme = Theme.of(context).colorScheme;
    final selected = await showDialog<String>(
      context: context,
      builder: (dialogContext) => SimpleDialog(
        title: const Text('恢复上一版'),
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 0, 24, 8),
            child: Text(
              '选择要回退的文件。每个文件只保留紧挨着的上一版，'
              '恢复后当前内容会被替换并保存为新版本。',
              style: TextStyle(
                fontSize: AppTextSizes.small,
                height: 1.5,
                color: scheme.onSurfaceVariant,
              ),
            ),
          ),
          for (final path in paths)
            SimpleDialogOption(
              onPressed: () => Navigator.of(dialogContext).pop(path),
              child: Text(path),
            ),
        ],
      ),
    );
    if (selected == null || !mounted) {
      return;
    }
    final restored = await widget.service.restorePrevious(
      widget.folder.id,
      selected,
    );
    if (mounted) {
      _showMessage(restored ? '已恢复 $selected 的上一版' : '上一版已不存在');
    }
  }

  Future<void> _openFolder() async {
    if (!widget.service.isMountedFolder(widget.folder.id)) {
      _showMessage('先进入明文阶段才能打开目录');
      return;
    }
    try {
      await widget.service.openWorkspace(widget.folder.id);
    } catch (error, stackTrace) {
      AppLogger.instance.warn(
        'VaultFolder',
        '打开工作目录失败',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        _showError('打开目录失败：$error');
      }
    }
  }

  Future<void> _copyPath() async {
    if (!widget.service.isMountedFolder(widget.folder.id)) {
      _showMessage('先进入明文阶段才有可用的工作目录路径');
      return;
    }
    final path = widget.service.pathFor(widget.folder.id);
    await Clipboard.setData(ClipboardData(text: path));
    if (mounted) {
      _showMessage('已复制工作目录路径');
    }
  }

  String _folderName() {
    final current =
        widget.service.folderById(widget.folder.id) ?? widget.folder;
    final name = current.name.trim();
    return name.isEmpty ? current.id : name;
  }

  void _showMessage(String message) => context.showAppMessage(message);

  void _showError(String message) => context.showAppError(message);

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final muted = scheme.onSurfaceVariant.withValues(alpha: 0.75);
    final basisTitle = vaultBasisDescriptor(VaultBasisKind.folder).title;
    final fileCount = widget.service.fileCountFor(widget.folder.id);
    final active = widget.service.isMountedFolder(widget.folder.id);
    final until = widget.service.plaintextUntilFor(widget.folder.id);
    final aliasPath = active
        ? widget.service.aliasPathFor(widget.folder.id)
        : null;

    return Material(
      color: scheme.surfaceContainerLow,
      borderRadius: BorderRadius.circular(8),
      clipBehavior: Clip.antiAlias,
      child: Container(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(8),
          border: Border.all(
            color: scheme.outlineVariant.withValues(alpha: 0.4),
          ),
        ),
        padding: const EdgeInsets.fromLTRB(14, 12, 10, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  width: 40,
                  height: 40,
                  decoration: BoxDecoration(
                    color: scheme.primary.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(6),
                  ),
                  alignment: Alignment.center,
                  child: Icon(
                    Icons.folder_copy_outlined,
                    size: 20,
                    color: scheme.primary,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        _folderName(),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: AppTextSizes.titleLarge,
                          fontWeight: FontWeight.w700,
                          color: scheme.onSurface,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        '$basisTitle · $fileCount 个文件 · ${active ? '明文阶段' : '已加密'}',
                        style: TextStyle(
                          fontSize: AppTextSizes.small,
                          color: muted,
                        ),
                      ),
                    ],
                  ),
                ),
                PopupMenuButton<VaultFolderMenuAction>(
                  tooltip: '更多操作',
                  enabled: !_busy,
                  icon: Icon(
                    Icons.more_horiz_rounded,
                    size: 20,
                    color: scheme.onSurfaceVariant,
                  ),
                  onSelected: (action) {
                    switch (action) {
                      case VaultFolderMenuAction.rename:
                        unawaited(_renameFolder());
                      case VaultFolderMenuAction.restorePrevious:
                        unawaited(_restorePrevious());
                      case VaultFolderMenuAction.remove:
                        unawaited(_removeFolder());
                    }
                  },
                  itemBuilder: (menuContext) {
                    final restorable = widget.service
                        .previousPaths(widget.folder.id)
                        .isNotEmpty;
                    return [
                      const PopupMenuItem(
                        value: VaultFolderMenuAction.rename,
                        child: _FolderMenuItem(
                          icon: Icons.drive_file_rename_outline_rounded,
                          label: '重命名…',
                        ),
                      ),
                      if (restorable) ...[
                        const PopupMenuDivider(),
                        const PopupMenuItem(
                          value: VaultFolderMenuAction.restorePrevious,
                          child: _FolderMenuItem(
                            icon: Icons.settings_backup_restore_rounded,
                            label: '恢复上一版…',
                          ),
                        ),
                      ],
                      const PopupMenuDivider(),
                      PopupMenuItem(
                        value: VaultFolderMenuAction.remove,
                        child: _FolderMenuItem(
                          icon: Icons.delete_outline_rounded,
                          label: '移除文件夹凭据…',
                          color: Theme.of(menuContext).colorScheme.error,
                        ),
                      ),
                    ];
                  },
                ),
              ],
            ),
            if (active && until != null)
              Padding(
                padding: const EdgeInsets.only(left: 52, top: 4, right: 4),
                child: Row(
                  children: [
                    Flexible(
                      child: VaultCountdownText(
                        expiresAt: until,
                        prefix: '明文剩余 ',
                        expiredText: '已到期，正在加密…',
                        style: TextStyle(
                          fontSize: AppTextSizes.small,
                          fontWeight: FontWeight.w600,
                          color: scheme.primary,
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                    TextButton(
                      onPressed: _busy
                          ? null
                          : () => unawaited(_extendPlaintext()),
                      style: TextButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                        minimumSize: const Size(0, 28),
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                      child: const Text('续期'),
                    ),
                  ],
                ),
              ),
            if (aliasPath != null)
              Padding(
                padding: const EdgeInsets.only(left: 52, top: 4),
                child: Text(
                  aliasPath,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: AppTextSizes.small,
                    color: scheme.onSurfaceVariant.withValues(alpha: 0.7),
                  ),
                ),
              ),
            const SizedBox(height: 4),
            Wrap(
              spacing: AppSpacing.xs,
              runSpacing: 2,
              children: [
                if (active) ...[
                  TextButton(
                    onPressed: _busy ? null : () => unawaited(_openFolder()),
                    child: const Text('打开目录'),
                  ),
                  TextButton(
                    onPressed: _busy ? null : () => unawaited(_copyPath()),
                    child: const Text('复制路径'),
                  ),
                  TextButton(
                    onPressed: _busy ? null : () => unawaited(_lockNow()),
                    child: const Text('立即加密'),
                  ),
                ] else
                  TextButton.icon(
                    onPressed: _busy
                        ? null
                        : () => unawaited(_enterPlaintext()),
                    icon: const Icon(Icons.lock_open_rounded, size: 17),
                    label: Text(
                      '进入明文（${widget.service.defaultPlaintextDuration.inMinutes} 分钟）',
                    ),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// 「更多」菜单里的单行条目：图标 + 文字，破坏性操作可指定颜色。
class _FolderMenuItem extends StatelessWidget {
  const _FolderMenuItem({required this.icon, required this.label, this.color});

  final IconData icon;
  final String label;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Icon(icon, size: 18, color: color),
        const SizedBox(width: 10),
        Text(label, style: TextStyle(color: color)),
      ],
    );
  }
}
