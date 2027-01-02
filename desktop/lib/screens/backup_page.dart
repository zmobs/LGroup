import 'dart:async';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import 'package:lgroup_app_kit/core/app_confirm.dart';
import 'package:lgroup_app_kit/core/app_feedback.dart';
import 'package:lgroup_app_kit/core/app_logger.dart';
import 'package:lgroup_app_kit/core/backup_status.dart';
import 'package:lgroup_app_kit/models/backup_models.dart';
import 'package:lgroup_app_kit/services/backup/backup_provider.dart';
import 'package:lgroup_app_kit/services/backup/backup_service.dart';
import 'package:lgroup_app_kit/widgets/authorization_code_dialog.dart';
import 'package:lgroup_app_kit/widgets/backup_destination_tile.dart';
import 'package:lgroup_app_kit/widgets/backup_overview_card.dart';
import 'package:lgroup_app_kit/widgets/backup_provider_form_dialog.dart';
import 'package:lgroup_app_kit/widgets/backup_quota_card.dart';
import 'package:lgroup_app_kit/widgets/backup_settings_cards.dart';
import 'package:lgroup_app_kit/widgets/backup_status_bar.dart';
import 'package:lgroup_app_kit/widgets/backup_widgets.dart';
import 'package:lgroup_app_kit/widgets/help_tip.dart';
import 'package:lgroup_app_kit/widgets/page_header.dart';

import 'trash_page.dart';

import 'package:lgroup_app_kit/core/design_tokens.dart';

class BackupPage extends StatefulWidget {
  const BackupPage({super.key, required this.service, this.isActive = true});

  final BackupService service;

  /// 是否处于前台。隐藏时不在挂载阶段发起容量/回收站/待同步查询，
  /// 首次激活后再补一次。
  final bool isActive;

  @override
  State<BackupPage> createState() => _BackupPageState();
}

class _BackupPageState extends State<BackupPage> {
  late final TextEditingController _appKeyController;
  late final TextEditingController _appSecretController;
  late final TextEditingController _appNameController;

  bool _obscureSecret = true;
  bool _saving = false;
  bool _authorizing = false;
  bool _manualSyncing = false;
  bool _pickingDirectory = false;
  late bool _showBaiduDetails;
  bool _started = false;

  /// 回收站已并入备份页：true 显示回收站视图，false 显示备份设置。
  bool _trashView = false;

  BackupService get _service => widget.service;

  bool get _busy =>
      _saving ||
      _authorizing ||
      _manualSyncing ||
      _pickingDirectory ||
      _service.isBusy;

  @override
  void initState() {
    super.initState();
    final config = _service.config;
    _appKeyController = TextEditingController(text: config.appKey);
    _appSecretController = TextEditingController(text: config.appSecret);
    _appNameController = TextEditingController(text: config.appName);
    _showBaiduDetails = !_service.hasBuiltInProvider;
    if (widget.isActive) {
      _start();
    }
  }

  @override
  void didUpdateWidget(BackupPage oldWidget) {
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
      if (!mounted) {
        return;
      }
      unawaited(_service.refreshPending());
      if (_service.isConnected) {
        unawaited(_service.refreshTrash());
      }
      if (_service.config.isBaiduConnected) {
        unawaited(_service.refreshQuota());
      }
      unawaited(_service.refreshCapacities());
    });
  }

  @override
  void dispose() {
    _appKeyController.dispose();
    _appSecretController.dispose();
    _appNameController.dispose();
    super.dispose();
  }

  Future<bool> _save() async {
    if (_saving) {
      return false;
    }
    setState(() => _saving = true);
    try {
      await _service.saveSettings(
        appKey: _appKeyController.text,
        appSecret: _appSecretController.text,
        appName: _appNameController.text,
      );
      if (!mounted) {
        return true;
      }
      _showMessage('百度网盘应用信息已保存');
      return true;
    } on BackupException catch (error, stackTrace) {
      AppLogger.instance.error(
        'Backup',
        '保存百度网盘应用信息失败',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        context.showAppError(error.message);
      }
      return false;
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Backup',
        '保存百度网盘应用信息失败',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        context.showAppError('保存失败：$error');
      }
      return false;
    } finally {
      if (mounted) {
        setState(() => _saving = false);
      }
    }
  }

  Future<void> _connect(BackupDestinationSnapshot destination) async {
    if (_busy) {
      return;
    }
    final isBaidu = destination.kind == BackupDestinationKind.baidu;
    if (isBaidu && !_service.hasBuiltInProvider) {
      final saved = await _save();
      if (!saved || !mounted) {
        return;
      }
    }

    setState(() => _authorizing = true);
    final connected = await _service.connectDestination(
      destination.id,
      requestCode: _promptAuthorizationCode,
    );
    if (!mounted) {
      return;
    }
    setState(() => _authorizing = false);
    if (!connected) {
      final snapshot = _service.snapshot;
      final error = snapshot.error;
      _showMessage(
        error != null && error.isNotEmpty ? error : snapshot.message ?? '授权未完成',
      );
    } else {
      _showMessage('${destination.name}连接成功');
      final descriptor = _service.driverFor(destination.kind.id)?.descriptor;
      if (descriptor?.supportsQuota == true) {
        unawaited(_service.refreshQuota());
      }
    }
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

  Future<void> _syncNow() async {
    // _busy 已包含 service.isBusy；服务正忙时也应直接返回，避免重复设置
    // _manualSyncing 让提示指向另一个同步。
    if (_busy) {
      return;
    }
    setState(() => _manualSyncing = true);
    final success = await _service.syncNow();
    if (!mounted) {
      return;
    }
    setState(() => _manualSyncing = false);
    final snapshot = _service.snapshot;
    final error = snapshot.error;
    _showMessage(
      success
          ? snapshot.message ?? '同步完成'
          : error != null && error.isNotEmpty
          ? error
          : '部分备份位置没有完成，请查看各位置的状态',
    );
  }

  Future<void> _disconnectDestination(
    BackupDestinationSnapshot destination,
  ) async {
    final confirmed = await showAppConfirm(
      context,
      title: '断开${destination.name}？',
      message: '断开后需要重新授权才能继续备份，本地数据与远端文件都不会被删除。',
      actionLabel: '断开',
    );
    if (!confirmed) {
      return;
    }
    await _service.disconnectDestination(destination.id);
    if (mounted) {
      _showMessage('已断开${destination.name}');
    }
  }

  void _showMessage(String message) => context.showAppMessage(message);

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: AppSpacing.pagePadding,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          PageHeader(
            title: _trashView ? '回收站' : '备份',
            subtitle: _trashView ? '从各备份位置恢复已删除的文件' : '管理备份内容与备份位置',
            helpTooltip: '查看备份说明',
            onHelp: () => showHelpNotesDialog(
              context,
              title: '备份说明',
              titleIcon: Icons.shield_outlined,
              notes: backupHelpNotes,
              footer:
                  '使用百度网盘时，应用需要开启网盘基础服务与上传权限，并包含删除、移动等文件管理权限；'
                  '使用 CSTCloud 数据胶囊时，需要在数据胶囊「客户端管理」创建 S3 凭证并填写桶名。',
            ),
            trailing: OutlinedButton.icon(
              onPressed: () => setState(() => _trashView = !_trashView),
              icon: Icon(
                _trashView
                    ? Icons.backup_outlined
                    : Icons.restore_from_trash_rounded,
                size: 18,
              ),
              label: Text(_trashView ? '返回备份' : '回收站'),
            ),
          ),
          const SizedBox(height: 22),
          Expanded(
            child: _trashView
                ? TrashPage(service: _service, isActive: widget.isActive)
                : ListenableBuilder(
                    listenable: _service,
                    builder: (context, _) {
                      final status = resolveBackupStatus(
                        pending: _service.pendingCount,
                        destinations: _service.destinations,
                      );
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          BackupStatusBar(
                            status: status,
                            busy: _busy,
                            syncingNow: _manualSyncing || _service.isBusy,
                            onSyncNow: () => unawaited(_syncNow()),
                          ),
                          const SizedBox(height: 16),
                          Expanded(
                            child: SingleChildScrollView(
                              padding: const EdgeInsets.only(bottom: 8),
                              child: Center(
                                child: ConstrainedBox(
                                  constraints: const BoxConstraints(
                                    maxWidth: 920,
                                  ),
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.stretch,
                                    children: [
                                      BackupOverviewCard(
                                        summary: _service.summary,
                                        spaceLimit: _service.backupSpaceLimit,
                                        onShowDiaryDetails: () => unawaited(
                                          _showItemDetails(
                                            BackupItemKind.diary,
                                          ),
                                        ),
                                        onShowAttachmentDetails: () =>
                                            unawaited(
                                              _showItemDetails(
                                                BackupItemKind.attachment,
                                              ),
                                            ),
                                      ),
                                      const SizedBox(height: 16),
                                      _buildCloudCard(context),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ],
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }

  Future<void> _showItemDetails(BackupItemKind kind) {
    final isDiary = kind == BackupItemKind.diary;
    final items = _service.items.where((item) => item.kind == kind).toList()
      ..sort((a, b) {
        final left = a.dateKey ?? a.key;
        final right = b.dateKey ?? b.key;
        return right.compareTo(left);
      });

    return showDialog<void>(
      context: context,
      builder: (dialogContext) => BackupItemDetailsDialog(
        title: isDiary ? '日记明细（${items.length} 篇）' : '附件明细（${items.length} 个）',
        items: items,
        isDiary: isDiary,
      ),
    );
  }

  Widget _buildCloudCard(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final destinations = _service.destinations;

    return BackupPanel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          BackupSectionTitle(
            icon: Icons.devices_other_rounded,
            title: '备份位置',
            subtitle: '可以同时启用多个备份仓（云盘、本地目录等）；每次备份会写入全部已启用且可用的位置。',
          ),
          const SizedBox(height: 16),
          for (var index = 0; index < destinations.length; index++) ...[
            if (index > 0) const SizedBox(height: 10),
            BackupDestinationTile(
              destination: destinations[index],
              busy: _busy,
              showBaiduDetails: _showBaiduDetails,
              authorizing: _authorizing,
              baiduProviderName: _service.baiduProviderName,
              quotaInfo:
                  _service
                              .driverFor(destinations[index].kind.id)
                              ?.descriptor
                              .supportsQuota ==
                          true &&
                      destinations[index].connected
                  ? BackupQuotaCard(
                      quota: _service.quotaFor(destinations[index].id),
                      loading: _service.quotaLoading,
                      error: _service.quotaErrorFor(destinations[index].id),
                      title: destinations[index].kind.isLocal
                          ? '本地磁盘容量'
                          : '备份仓容量',
                      onRefresh: _busy
                          ? null
                          : () => unawaited(_service.refreshCapacities()),
                    )
                  : null,
              details: destinations[index].kind == BackupDestinationKind.baidu
                  ? BackupBaiduDetailsCard(
                      config: _service.config,
                      hasBuiltInProvider: _service.hasBuiltInProvider,
                      remoteDisplayPath: _service.remoteDisplayPath,
                      appKeyController: _appKeyController,
                      appSecretController: _appSecretController,
                      appNameController: _appNameController,
                      obscureSecret: _obscureSecret,
                      busy: _busy,
                      saving: _saving,
                      onToggleSecret: () =>
                          setState(() => _obscureSecret = !_obscureSecret),
                      onSave: () => unawaited(_save()),
                    )
                  : const SizedBox.shrink(),
              onToggleEnabled: (value) =>
                  unawaited(_toggleDestination(destinations[index], value)),
              onToggleDetails: () =>
                  setState(() => _showBaiduDetails = !_showBaiduDetails),
              onChangeDirectory: () =>
                  unawaited(_changeLocalTarget(destinations[index])),
              onRemoveDirectory: () =>
                  unawaited(_removeLocalTarget(destinations[index])),
              onEditCapacity: () =>
                  unawaited(_editLocalCapacity(destinations[index])),
              onDisconnect: () =>
                  unawaited(_disconnectDestination(destinations[index])),
              onConnect: () => unawaited(_connect(destinations[index])),
            ),
          ],
          const SizedBox(height: 14),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              OutlinedButton.icon(
                onPressed: _busy ? null : _addBackupDestination,
                icon: const Icon(Icons.add_rounded, size: 17),
                label: const Text('添加备份仓'),
              ),
              TextButton.icon(
                onPressed: _busy ? null : _refreshTrash,
                icon: const Icon(Icons.refresh_rounded, size: 17),
                label: const Text('刷新状态'),
              ),
              Text(
                destinations.isEmpty
                    ? '尚未添加备份仓'
                    : '已配置 ${destinations.length} 个备份仓',
                style: TextStyle(
                  fontSize: AppTextSizes.small,
                  color: scheme.onSurfaceVariant.withValues(alpha: 0.7),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  /// 统一新增入口：先选备份能力提供者，再填必要信息，添加后由用户启用/连接。
  Future<void> _addBackupDestination() async {
    final descriptors = _service.providerDescriptors;
    final existingKinds = <String>{
      for (final destination in _service.destinations) destination.kind.id,
    };
    final descriptor = await showDialog<BackupProviderDescriptor>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('选择备份仓类型'),
        content: SizedBox(
          width: 380,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final item in descriptors)
                  ListTile(
                    enabled:
                        item.multipleInstances ||
                        !existingKinds.contains(item.kind),
                    leading: Icon(
                      item.iconKey == 'folder'
                          ? Icons.folder_rounded
                          : Icons.cloud_rounded,
                    ),
                    title: Text(item.displayName),
                    subtitle: item.description.isEmpty
                        ? null
                        : Text(item.description),
                    trailing:
                        item.multipleInstances ||
                            !existingKinds.contains(item.kind)
                        ? null
                        : const Text('已添加'),
                    onTap: () => Navigator.of(dialogContext).pop(item),
                  ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('取消'),
          ),
        ],
      ),
    );
    if (descriptor == null || !mounted) {
      return;
    }
    final input = await showBackupProviderFormDialog(
      context,
      descriptor: descriptor,
      title: '添加${descriptor.displayName}',
      confirmLabel: '添加',
      showDescription: true,
    );
    if (input == null || !mounted) {
      return;
    }
    try {
      final destination = await _service.addDestination(
        kind: descriptor.kind,
        config: input.config,
        secrets: input.secrets,
        enabled: false,
      );
      if (!mounted) {
        return;
      }
      if (destination.kind == BackupDestinationKind.baidu) {
        final config = _service.config;
        _appKeyController.text = config.appKey;
        _appSecretController.text = config.appSecret;
        _appNameController.text = config.appName;
        setState(() => _showBaiduDetails = false);
      }
      final hint = descriptor.requiresConnect
          ? '请点击「连接${descriptor.displayName}」完成授权后启用'
          : '请打开开关启用该备份仓';
      _showMessage('已添加${descriptor.displayName}备份仓，$hint');
    } on BackupException catch (error, stackTrace) {
      AppLogger.instance.error(
        'Backup',
        '添加${descriptor.displayName}备份仓失败',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        context.showAppError(error.message);
      }
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Backup',
        '添加${descriptor.displayName}备份仓失败',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        context.showAppError('添加失败：$error');
      }
    }
  }

  Future<void> _editLocalCapacity(BackupDestinationSnapshot destination) async {
    final currentBytes = _service.config
        .destinationById(destination.id)
        ?.capacityLimitBytes;
    final controller = TextEditingController(
      text: currentBytes == null ? '' : _formatGb(currentBytes),
    );
    final value = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text('设置「${destination.name}」容量上限'),
        content: SizedBox(
          width: 320,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text('留空表示使用所在磁盘的总容量。'),
              const SizedBox(height: 10),
              TextField(
                controller: controller,
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                decoration: const InputDecoration(
                  labelText: '容量上限（GB）',
                  hintText: '例如 500',
                  suffixText: 'GB',
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(controller.text),
            child: const Text('保存'),
          ),
        ],
      ),
    );
    controller.dispose();
    if (value == null || !mounted) {
      return;
    }
    final trimmed = value.trim();
    int? bytes;
    if (trimmed.isNotEmpty) {
      final gb = double.tryParse(trimmed);
      if (gb == null || gb <= 0) {
        context.showAppError('请输入大于 0 的数字');
        return;
      }
      bytes = (gb * 1024 * 1024 * 1024).round();
    }
    try {
      await _service.updateLocalCapacityLimit(destination.id, bytes);
      if (mounted) {
        _showMessage(bytes == null ? '已恢复使用磁盘总容量' : '容量上限已更新为 $trimmed GB');
      }
    } on BackupException catch (error, stackTrace) {
      AppLogger.instance.error(
        'Backup',
        '更新容量上限失败',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        context.showAppError(error.message);
      }
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Backup',
        '更新容量上限失败：${destination.id}',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        context.showAppError('更新容量上限失败：$error');
      }
    }
  }

  String _formatGb(int bytes) {
    final gb = bytes / (1024 * 1024 * 1024);
    if (gb == gb.roundToDouble()) {
      return gb.toStringAsFixed(0);
    }
    return gb.toStringAsFixed(2);
  }

  Future<String?> _pickDirectory() async {
    setState(() => _pickingDirectory = true);
    try {
      final path = await FilePicker.platform.getDirectoryPath(
        dialogTitle: '选择本地备份目录',
      );
      final trimmed = path?.trim();
      return trimmed == null || trimmed.isEmpty ? null : trimmed;
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Backup',
        '打开目录选择器失败',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        context.showAppError('无法打开目录选择器：$error');
      }
      return null;
    } finally {
      if (mounted) {
        setState(() => _pickingDirectory = false);
      }
    }
  }

  Future<void> _changeLocalTarget(BackupDestinationSnapshot destination) async {
    final path = await _pickDirectory();
    if (path == null || !mounted) {
      return;
    }
    try {
      await _service.updateLocalTargetPath(destination.id, path);
      if (mounted) {
        _showMessage('备份目录已更换；旧目录中的备份文件不会被删除');
      }
    } on BackupException catch (error, stackTrace) {
      AppLogger.instance.error(
        'Backup',
        '更换备份目录失败',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        context.showAppError(error.message);
      }
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Backup',
        '更换备份目录失败：$path',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        context.showAppError('更换目录失败：$error');
      }
    }
  }

  Future<void> _removeLocalTarget(BackupDestinationSnapshot destination) async {
    final confirmed = await showAppConfirm(
      context,
      title: '移除这个本地备份位置？',
      message: '只会停止管理这个目录，目录中已经存在的备份文件不会被删除。',
      actionLabel: '移除',
    );
    if (!confirmed) {
      return;
    }
    try {
      await _service.removeLocalTarget(destination.id);
      if (mounted) {
        _showMessage('已移除本地备份位置');
      }
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Backup',
        '移除本地备份位置失败',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        context.showAppError('移除失败：$error');
      }
    }
  }

  Future<void> _toggleDestination(
    BackupDestinationSnapshot destination,
    bool enabled,
  ) async {
    try {
      await _service.setDestinationEnabled(destination.id, enabled);
    } on BackupException catch (error, stackTrace) {
      AppLogger.instance.error(
        'Backup',
        '更新备份位置状态失败',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        context.showAppError(error.message);
      }
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Backup',
        '更新备份位置状态失败：${destination.id}',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        context.showAppError('更新备份位置失败：$error');
      }
    }
  }

  Future<void> _refreshTrash() async {
    await Future.wait([
      _service.refreshTrash(),
      _service.refreshQuota(),
      _service.refreshCapacities(),
    ]);
    if (!mounted) {
      return;
    }
    final error = _service.snapshot.error;
    _showMessage(error != null && error.isNotEmpty ? error : '备份状态已刷新');
  }
}
