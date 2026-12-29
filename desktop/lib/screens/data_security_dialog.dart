import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import 'package:lgroup_app_kit/core/app_confirm.dart';
import 'package:lgroup_app_kit/core/app_feedback.dart';
import 'package:lgroup_app_kit/core/app_logger.dart';
import 'package:lgroup_app_kit/widgets/backup_password_dialog.dart';
import 'package:lgroup_app_kit/core/formatters.dart';
import 'package:lgroup_app_kit/data/app_config.dart';
import 'package:lgroup_app_kit/data/app_paths.dart';
import 'package:lgroup_app_kit/models/vault_basis.dart';
import 'package:lgroup_app_kit/models/backup_models.dart';
import 'package:lgroup_app_kit/services/backup/backup_provider.dart';
import 'package:lgroup_app_kit/services/backup/backup_provider_config.dart';
import 'package:lgroup_app_kit/services/backup/restore_service.dart';
import 'package:lgroup_app_kit/services/vault/vault_folder_service.dart';
import 'package:lgroup_app_kit/widgets/authorization_code_dialog.dart';
import 'package:lgroup_app_kit/widgets/vault_folder_section.dart';
import 'package:lgroup_app_kit/widgets/vault_plugin_section.dart';
import 'package:lgroup_app_kit/core/design_tokens.dart';

enum _DataDirectoryAction { useExisting, switchOnly, copyAndSwitch }

/// 「设置 → 数据与安全」弹窗。
///
/// 启动不再要求输入密码后，数据目录切换和备份恢复集中到这里，
/// 同时提供手动锁定保险箱的入口。
class DataSecurityDialog extends StatefulWidget {
  const DataSecurityDialog({
    super.key,
    required this.paths,
    required this.unlocked,
    required this.onDataDirectoryChanged,
    required this.onRestored,
    this.onPrepareDirectorySwitch,
    this.onDirectorySwitchCancelled,
    this.vaultFolderService,
    this.onPrepareRestore,
    this.onRestoreCancelled,
    this.onLock,
  });

  final AppPaths paths;
  final bool unlocked;
  final VaultFolderService? vaultFolderService;
  final Future<bool> Function(AppPaths paths) onDataDirectoryChanged;

  /// 复制并切换目录前释放正在使用的数据库/文件句柄。
  final Future<void> Function()? onPrepareDirectorySwitch;

  /// 复制失败时恢复被 [onPrepareDirectorySwitch] 暂停的连接。
  final Future<void> Function()? onDirectorySwitchCancelled;

  /// 替换数据目录前释放正在使用的数据库连接，避免 Windows 文件占用。
  final Future<void> Function()? onPrepareRestore;

  /// 恢复在替换目录前失败时，把刚才释放的连接重新打开。
  final Future<void> Function()? onRestoreCancelled;

  /// 恢复完成后用备份密码重新解锁，返回 null 表示成功。
  final Future<String?> Function(String password) onRestored;
  final VoidCallback? onLock;

  @override
  State<DataSecurityDialog> createState() => _DataSecurityDialogState();
}

class _DataSecurityDialogState extends State<DataSecurityDialog> {
  bool _changingDirectory = false;
  bool _restoring = false;
  late final BackupProviderRegistry _restoreRegistry;

  bool get _busy => _changingDirectory || _restoring;

  @override
  void initState() {
    super.initState();
    _restoreRegistry = BackupRestoreService.createDefaultRegistry();
    widget.vaultFolderService?.addListener(_onVaultChanged);
  }

  @override
  void dispose() {
    widget.vaultFolderService?.removeListener(_onVaultChanged);
    super.dispose();
  }

  void _onVaultChanged() {
    if (mounted) {
      setState(() {});
    }
  }

  Future<void> _changeDataDirectory() async {
    if (_busy) {
      return;
    }

    setState(() => _changingDirectory = true);
    String? picked;
    try {
      picked = await FilePicker.platform.getDirectoryPath(
        dialogTitle: '选择数据目录',
        initialDirectory: widget.paths.dataDirectory.path,
      );
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Backup',
        '打开数据目录选择器失败',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        context.showAppError('打开目录选择器失败：$error');
      }
    }

    if (!mounted) {
      return;
    }
    setState(() => _changingDirectory = false);
    if (picked == null) {
      return;
    }

    final current = widget.paths.dataDirectory;
    final target = Directory(p.normalize(p.absolute(picked)));
    if (AppPaths.isSameDirectory(current, target)) {
      return;
    }

    final hasData = await AppPaths.directoryHasData(target);
    if (!mounted) {
      return;
    }

    final action = await showDialog<_DataDirectoryAction>(
      context: context,
      builder: (dialogContext) {
        return AlertDialog(
          title: Text(hasData ? '目标目录已有数据' : '切换数据目录'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('切换后，日记、密码数据库和工程记录将从新目录读取。'),
              const SizedBox(height: 14),
              _buildPathRow('当前', current.path),
              const SizedBox(height: 6),
              _buildPathRow('新的', target.path),
              const SizedBox(height: 14),
              Text(
                hasData
                    ? '该目录中已有 LGroup 数据，将直接使用其中的内容。'
                    : '新目录为空，可以先把当前目录的数据复制过去。',
                style: TextStyle(
                  fontSize: AppTextSizes.body,
                  height: 1.5,
                  color: Theme.of(dialogContext).colorScheme.onSurfaceVariant
                      .withValues(alpha: 0.85),
                ),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: const Text('取消'),
            ),
            if (hasData)
              FilledButton(
                onPressed: () =>
                    Navigator.of(dialogContext)
                        .pop(_DataDirectoryAction.useExisting),
                child: const Text('使用此目录'),
              )
            else ...[
              TextButton(
                onPressed: () =>
                    Navigator.of(dialogContext)
                        .pop(_DataDirectoryAction.switchOnly),
                child: const Text('仅切换'),
              ),
              FilledButton(
                onPressed: () =>
                    Navigator.of(dialogContext)
                        .pop(_DataDirectoryAction.copyAndSwitch),
                child: const Text('复制并切换'),
              ),
            ],
          ],
        );
      },
    );

    if (action == null || !mounted) {
      return;
    }

    if (action == _DataDirectoryAction.copyAndSwitch) {
      if (p.isWithin(current.path, target.path) ||
          p.isWithin(target.path, current.path)) {
        _showMessage('新目录不能与当前数据目录互相包含');
        return;
      }

      setState(() => _changingDirectory = true);
      try {
        // 先释放 SQLCipher / 资料库 / 提醒库 / 曲库的文件句柄，再复制。
        // Windows 上仍被打开的库可能复制到撕裂页，或者直接把目录锁住。
        await widget.onPrepareDirectorySwitch?.call();
        await AppPaths.copyDirectory(current, target);
      } catch (error, stackTrace) {
        // 准备阶段已锁箱/暂停提醒；复制失败时至少把提醒恢复，界面提示重启。
        await widget.onDirectorySwitchCancelled?.call();
        AppLogger.instance.error(
          'Backup',
          '复制数据到新目录失败：$target',
          error: error,
          stackTrace: stackTrace,
        );
        if (!mounted) {
          return;
        }
        setState(() => _changingDirectory = false);
        context.showAppError('复制数据失败，未切换目录；保险箱已锁定，建议重启应用后重试：$error');
        return;
      }
      if (!mounted) {
        return;
      }
      setState(() => _changingDirectory = false);
    }

    // 先完成切换（含后台服务重绑），成功后再持久化路径。反过来的话，
    // 切换可能因未保存修改被取消，而配置已经指向新目录，下次启动会打开
    // 一个空目录。
    final switched = await widget.onDataDirectoryChanged(
      AppPaths(dataDirectory: target, migrateLegacy: false),
    );
    if (!mounted || !switched) {
      return;
    }

    try {
      await AppConfig.instance.writeDataDirectory(target.path);
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Backup',
        '保存数据目录配置失败',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        context.showAppError('数据目录已切换，但保存配置失败，下次启动可能回到旧目录');
      }
      return;
    }
    if (!mounted) {
      return;
    }
    Navigator.of(context).pop();
    _showMessage('数据目录已切换：${target.path}');
  }

  Future<void> _restoreFromCloud() async {
    if (_busy) {
      return;
    }
    if (!await _ensureEmptyDataDirectory()) {
      return;
    }
    final password = await _askBackupPassword('从云端恢复');
    if (password == null || !mounted) {
      return;
    }

    final providerConfig = await BackupProviderConfig.loadBundled();
    if (!mounted) {
      return;
    }
    if (providerConfig == null) {
      _showMessage('未找到云备份配置文件，请检查安装目录下的 config/backup_providers.json');
      return;
    }

    final confirmed = await showAppConfirm(
      context,
      title: '从云端恢复',
      message:
          '将打开浏览器完成百度账号授权，然后下载最近一次云端备份。'
          '恢复过程需要主密码解密，数据会写入当前数据目录。',
      actionLabel: '开始恢复',
    );
    if (!confirmed || !mounted) {
      return;
    }

    final destination = BackupDestinationConfig(
      id: BackupConfig.baiduDestinationId,
      kind: BackupDestinationKind(providerConfig.type),
      enabled: true,
      config: {
        'appKey': providerConfig.appKey,
        'appName': providerConfig.appName,
      },
      secrets: {'appSecret': providerConfig.appSecret},
    );
    final config = BackupConfig(destinations: [destination]);
    final service = BackupRestoreService.forDestination(
      destination: destination,
      config: config,
      registry: _restoreRegistry,
    );
    await _runRestore(
      service: service,
      password: password,
      sourceLabel: '云端备份',
      load: () => service.restorePreset(
        masterPassword: password,
        requestCode: _promptAuthorizationCode,
        databaseMissingMessage: '云端还没有密码库备份',
      ),
    );
  }

  /// 从注册表中的其他供应商恢复备份。
  Future<void> _restoreFromCustomProvider(
    BackupProviderDescriptor descriptor,
  ) async {
    if (_busy) {
      return;
    }
    if (!await _ensureEmptyDataDirectory()) {
      return;
    }
    final password = await _askBackupPassword('从${descriptor.displayName}恢复');
    if (password == null || !mounted) {
      return;
    }

    final controllers = <String, TextEditingController>{
      for (final field in descriptor.fields) field.key: TextEditingController(),
    };
    final submitted = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text('从${descriptor.displayName}恢复'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final field in descriptor.fields)
                Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: TextField(
                    controller: controllers[field.key],
                    obscureText: field.secret,
                    decoration: InputDecoration(
                      labelText: field.label,
                      hintText: field.hint.isEmpty ? null : field.hint,
                    ),
                  ),
                ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('继续'),
          ),
        ],
      ),
    );
    final values = <String, String>{
      for (final entry in controllers.entries)
        entry.key: entry.value.text.trim(),
    };
    for (final controller in controllers.values) {
      controller.dispose();
    }
    if (submitted != true || !mounted) {
      return;
    }
    final config = <String, Object?>{};
    final secrets = <String, Object?>{};
    for (final field in descriptor.fields) {
      final value = values[field.key] ?? '';
      if (field.required && value.isEmpty) {
        context.showAppError('请填写${field.label}');
        return;
      }
      if (field.secret) {
        secrets[field.key] = value;
      } else {
        config[field.key] = value;
      }
    }
    final destination = BackupDestinationConfig(
      id: '${descriptor.kind}-restore-${DateTime.now().microsecondsSinceEpoch}',
      kind: BackupDestinationKind(descriptor.kind),
      enabled: true,
      config: config,
      secrets: secrets,
    );
    final backupConfig = BackupConfig(destinations: [destination]);
    final service = BackupRestoreService.forDestination(
      destination: destination,
      config: backupConfig,
      registry: _restoreRegistry,
    );
    await _runRestore(
      service: service,
      password: password,
      sourceLabel: '${descriptor.displayName}备份',
      load: () => service.restorePreset(
        masterPassword: password,
        requestCode: _promptAuthorizationCode,
      ),
    );
  }

  Future<void> _restoreFromLocal() async {
    if (_busy) {
      return;
    }
    if (!await _ensureEmptyDataDirectory()) {
      return;
    }
    final password = await _askBackupPassword('从本地备份恢复');
    if (password == null || !mounted) {
      return;
    }

    String? picked;
    try {
      picked = await FilePicker.platform.getDirectoryPath(
        dialogTitle: '选择 LGroup 备份目录',
      );
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Backup',
        '打开备份目录选择器失败',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        context.showAppError('打开目录选择器失败：$error');
      }
      return;
    }
    if (!mounted || picked == null || picked.trim().isEmpty) {
      return;
    }
    final directory = picked.trim();

    final confirmed = await showAppConfirm(
      context,
      title: '从本地目录恢复',
      message:
          '将从下面的目录读取加密备份并恢复到当前数据目录：\n'
          '$directory\n\n'
          '请确认这是之前作为备份位置的目录（其中包含 db 和 diary）。',
      actionLabel: '开始恢复',
    );
    if (!confirmed || !mounted) {
      return;
    }

    final destination = BackupDestinationConfig(
      id: 'local-restore-${DateTime.now().microsecondsSinceEpoch}',
      kind: BackupDestinationKind.local,
      enabled: true,
      config: {'path': directory},
    );
    final backupConfig = BackupConfig(destinations: [destination]);
    final service = BackupRestoreService.forDestination(
      destination: destination,
      config: backupConfig,
      registry: _restoreRegistry,
    );
    await _runRestore(
      service: service,
      password: password,
      sourceLabel: '本地备份',
      load: () => service.restorePreset(
        masterPassword: password,
        databaseMissingMessage: '该目录中还没有密码库备份',
      ),
    );
  }

  Future<void> _runRestore({
    required BackupRestoreService service,
    required String password,
    required String sourceLabel,
    required Future<RestoreSession> Function() load,
  }) async {
    setState(() => _restoring = true);
    var replaced = false;
    try {
      final session = await load();
      if (!mounted) {
        return;
      }

      final proceed = await showDialog<bool>(
        context: context,
        builder: (dialogContext) {
          final folderBasisTitle = vaultBasisDescriptor(VaultBasisKind.folder)
              .title;
          return AlertDialog(
            title: Text('发现$sourceLabel'),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _buildPathRow(
                  '备份时间',
                  _formatTime(session.databaseFile.modifiedAt),
                ),
                const SizedBox(height: 6),
                _buildPathRow(
                  '内容',
                  '${session.diaryCount} 篇日记、'
                      '${session.attachmentCount} 个附件、'
                      '${session.albumCount > 0 ? '${session.albumCount} 个相册文件、' : ''}'
                      '${session.libraryCount > 0 ? '${session.libraryCount} 个资料库文件、' : ''}'
                      '${session.webBookmarksFile == null ? '' : '1 份网址收藏、'}'
                      '${session.installerCount > 0 ? '${session.installerCount} 个软件安装包、' : ''}'
                      '${session.vaultFolderCount > 0 ? '${session.vaultFolderCount} 个$folderBasisTitle文件、' : ''}'
                      '1 个密码库',
                ),
                const SizedBox(height: 6),
                _buildPathRow('大小', formatBytes(session.totalBytes)),
                const SizedBox(height: 14),
                const Text('恢复后会自动解锁，并覆盖当前数据目录中的同名文件。'),
              ],
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(false),
                child: const Text('取消'),
              ),
              FilledButton(
                onPressed: () => Navigator.of(dialogContext).pop(true),
                style: FilledButton.styleFrom(
                  backgroundColor: Theme.of(dialogContext).colorScheme.error,
                  foregroundColor: Theme.of(dialogContext).colorScheme.onError,
                ),
                child: const Text('恢复'),
              ),
            ],
          );
        },
      );
      if (proceed != true || !mounted) {
        return;
      }

      await widget.onPrepareRestore?.call();
      if (!mounted) {
        return;
      }
      await session.applyTo(
        widget.paths.dataDirectory,
        masterPassword: password,
      );
      replaced = true;
      if (!mounted) {
        return;
      }
      final error = await widget.onRestored(password);
      if (!mounted) {
        return;
      }
      if (error != null) {
        context.showAppError('$sourceLabel 已恢复，但解锁失败：$error');
        return;
      }
      Navigator.of(context).pop();
      _showMessage('已从$sourceLabel恢复并解锁');
    } on BackupException catch (error, stackTrace) {
      AppLogger.instance.error(
        'Backup',
        '从备份恢复失败',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        context.showAppError(error.message);
      }
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Backup',
        '从备份恢复失败：$sourceLabel',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        context.showAppError('恢复失败：$error');
      }
    } finally {
      service.dispose();
      if (!replaced) {
        await widget.onRestoreCancelled?.call();
      }
      if (mounted) {
        setState(() => _restoring = false);
      }
    }
  }

  Future<bool> _ensureEmptyDataDirectory() async {
    if (await AppPaths.directoryHasData(widget.paths.dataDirectory)) {
      if (mounted) {
        _showMessage('当前数据目录已有数据，不能直接覆盖恢复');
      }
      return false;
    }
    return true;
  }

  Future<String?> _askBackupPassword(String title) {
    return showDialog<String>(
      context: context,
      builder: (_) => BackupPasswordDialog(title: title),
    );
  }

  Future<String?> _promptAuthorizationCode(Uri authorizationUri) {
    if (!mounted) {
      return Future.value(null);
    }
    return showDialog<String>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) {
        return AuthorizationCodeDialog(authorizationUri: authorizationUri);
      },
    );
  }

  String _formatTime(DateTime date) {
    String two(int value) => value.toString().padLeft(2, '0');
    return '${date.year}-${two(date.month)}-${two(date.day)} '
        '${two(date.hour)}:${two(date.minute)}';
  }

  Widget _buildPathRow(String label, String path) {
    final scheme = Theme.of(context).colorScheme;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: 52,
          child: Text(
            label,
            style: TextStyle(
              fontSize: AppTextSizes.small,
              color: scheme.onSurfaceVariant.withValues(alpha: 0.7),
            ),
          ),
        ),
        Expanded(
          child: Text(
            path,
            style: TextStyle(
              fontSize: AppTextSizes.small,
              color: scheme.onSurface,
            ),
          ),
        ),
      ],
    );
  }

  void _showMessage(String message) => context.showAppMessage(message);

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;

    return AlertDialog(
      title: const Row(
        children: [
          Icon(Icons.shield_outlined, size: 22),
          SizedBox(width: 8),
          Text('数据与安全'),
        ],
      ),
      content: SizedBox(
        width: 480,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _SectionLabel(label: '主密码', scheme: scheme),
              const SizedBox(height: 8),
              Text(
                widget.unlocked
                    ? '本次运行已解锁。锁定后再次打开保险箱、备份或回收站时需要重新输入主密码。'
                    : '保险箱、备份和回收站尚未解锁。解锁后本次运行内不再重复输入。',
                style: TextStyle(
                  fontSize: AppTextSizes.body,
                  height: 1.55,
                  color: scheme.onSurfaceVariant,
                ),
              ),
              if (widget.unlocked && widget.onLock != null) ...[
                const SizedBox(height: 12),
                Align(
                  alignment: Alignment.centerLeft,
                  child: OutlinedButton.icon(
                    onPressed: _busy
                        ? null
                        : () {
                            Navigator.of(context).pop();
                            widget.onLock?.call();
                          },
                    icon: const Icon(Icons.lock_outline_rounded, size: 18),
                    label: const Text('锁定保险箱'),
                  ),
                ),
              ],
              const SizedBox(height: 18),
              Divider(color: scheme.outlineVariant.withValues(alpha: 0.45)),
              const SizedBox(height: 14),
              _SectionLabel(label: '数据目录', scheme: scheme),
              const SizedBox(height: 8),
              Row(
                children: [
                  Icon(
                    Icons.folder_outlined,
                    size: 16,
                    color: scheme.onSurfaceVariant.withValues(alpha: 0.7),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Tooltip(
                      message: widget.paths.dataDirectory.path,
                      child: Text(
                        widget.paths.dataDirectory.path,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: AppTextSizes.small,
                          color: scheme.onSurface,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  TextButton(
                    onPressed: _busy
                        ? null
                        : () => unawaited(_changeDataDirectory()),
                    child: _changingDirectory
                        ? const SizedBox(
                            width: 14,
                            height: 14,
                            child: CircularProgressIndicator(strokeWidth: 1.8),
                          )
                        : const Text('更改'),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              Text(
                '切换目录后当前解锁会失效。',
                style: TextStyle(
                  fontSize: AppTextSizes.small,
                  height: 1.5,
                  color: scheme.onSurfaceVariant.withValues(alpha: 0.72),
                ),
              ),
              const SizedBox(height: 18),
              Divider(color: scheme.outlineVariant.withValues(alpha: 0.45)),
              const SizedBox(height: 14),
              if (widget.vaultFolderService != null)
                VaultFolderSection(service: widget.vaultFolderService!)
              else
                Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _SectionLabel(
                      label: vaultBasisDescriptor(VaultBasisKind.folder).title,
                      scheme: scheme,
                    ),
                    const SizedBox(height: 8),
                    Text(
                      '请先解锁保险箱。',
                      style: TextStyle(
                        fontSize: AppTextSizes.body,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              const SizedBox(height: 18),
              Divider(color: scheme.outlineVariant.withValues(alpha: 0.45)),
              const SizedBox(height: 14),
              const VaultPluginSection(),
              const SizedBox(height: 18),
              Divider(color: scheme.outlineVariant.withValues(alpha: 0.45)),
              const SizedBox(height: 14),
              _SectionLabel(label: '恢复备份', scheme: scheme),
              const SizedBox(height: 8),
              Text(
                '仅当数据目录为空时可用。恢复需要输入备份时使用的主密码，'
                '完成后会自动解锁。',
                style: TextStyle(
                  fontSize: AppTextSizes.body,
                  height: 1.55,
                  color: scheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: _busy
                          ? null
                          : () => unawaited(_restoreFromCloud()),
                      icon: _restoring
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.cloud_download_outlined, size: 18),
                      label: const Text('从云端恢复'),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: _busy
                          ? null
                          : () => unawaited(_restoreFromLocal()),
                      icon: const Icon(Icons.folder_open_rounded, size: 18),
                      label: const Text('从本地备份恢复'),
                    ),
                  ),
                ],
              ),
              Builder(
                builder: (context) {
                  final extra = [
                    for (final descriptor in _restoreRegistry.descriptors)
                      if (descriptor.kind != BackupDestinationKind.local.id &&
                          descriptor.kind != BackupConfig.baiduDestinationId)
                        descriptor,
                  ];
                  if (extra.isEmpty) {
                    return const SizedBox.shrink();
                  }
                  return Padding(
                    padding: const EdgeInsets.only(top: 10),
                    child: Wrap(
                      spacing: 10,
                      runSpacing: 8,
                      children: [
                        for (final descriptor in extra)
                          OutlinedButton.icon(
                            onPressed: _busy
                                ? null
                                : () => unawaited(
                                    _restoreFromCustomProvider(descriptor),
                                  ),
                            icon: const Icon(
                              Icons.cloud_download_outlined,
                              size: 18,
                            ),
                            label: Text('从${descriptor.displayName}恢复'),
                          ),
                      ],
                    ),
                  );
                },
              ),
            ],
          ),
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
}

class _SectionLabel extends StatelessWidget {
  const _SectionLabel({required this.label, required this.scheme});

  final String label;
  final ColorScheme scheme;

  @override
  Widget build(BuildContext context) {
    return Text(
      label,
      style: TextStyle(
        fontSize: AppTextSizes.body,
        fontWeight: FontWeight.w700,
        letterSpacing: 0.4,
        color: scheme.onSurfaceVariant,
      ),
    );
  }
}
