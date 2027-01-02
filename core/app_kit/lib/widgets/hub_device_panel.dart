import 'dart:async';

import 'package:flutter/material.dart';

import '../core/app_colors.dart';
import '../core/app_confirm.dart';
import '../core/app_feedback.dart';
import '../core/app_logger.dart';
import '../core/app_text_styles.dart';
import '../core/design_tokens.dart';
import '../services/hub/hub_device_controller.dart';
import 'app_async_view.dart';
import 'app_loading.dart';
import 'empty_state.dart';

class _DeviceDraft {
  _DeviceDraft({
    required this.approvalMode,
    required this.allowWriteAuto,
    required this.allowMediumAuto,
  });

  String approvalMode;
  bool allowWriteAuto;
  bool allowMediumAuto;
}

/// 设备名册本地管理面板（Hub 模式设置页「主终端配对」分区内）。
///
/// 展示名册设备的名称 / 平台 / 版本 / 在线状态 / 可用传输，并可编辑
/// 审批模式与 allowWriteAuto / allowMediumAuto（`hub.satellites.update`），
/// 保存后刷新；移除设备走二次确认（`hub.satellites.remove`）。
class HubDevicePanel extends StatefulWidget {
  const HubDevicePanel({super.key, required this.controller});

  final HubDeviceManagementController controller;

  @override
  State<HubDevicePanel> createState() => _HubDevicePanelState();
}

class _HubDevicePanelState extends State<HubDevicePanel> {
  static const List<String> _kApprovalModes = <String>[
    'confirm',
    'auto',
    'trust',
  ];

  final Map<String, _DeviceDraft> _drafts = <String, _DeviceDraft>{};
  final Set<String> _busyDevices = <String>{};

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_handleControllerChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) {
        return;
      }
      if (!widget.controller.hubDevicesLoaded) {
        unawaited(_refresh());
      }
    });
  }

  @override
  void didUpdateWidget(covariant HubDevicePanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_handleControllerChanged);
      widget.controller.addListener(_handleControllerChanged);
      _drafts.clear();
      if (!widget.controller.hubDevicesLoaded) {
        unawaited(_refresh());
      }
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_handleControllerChanged);
    super.dispose();
  }

  void _handleControllerChanged() {
    if (mounted) {
      setState(() {});
    }
  }

  static String _botIdOf(Map<String, dynamic> device) =>
      '${device['botId'] ?? ''}'.trim();

  static String _nameOf(Map<String, dynamic> device) {
    final name = '${device['name'] ?? ''}'.trim();
    if (name.isNotEmpty) {
      return name;
    }
    final botId = _botIdOf(device);
    return botId.isEmpty ? '未命名设备' : botId;
  }

  static String _approvalLabel(String mode) {
    return switch (mode.trim()) {
      'auto' => '自动批准（auto）',
      'trust' => '信任（trust）',
      _ => '确认后执行（confirm）',
    };
  }

  static String _approvalValue(Map<String, dynamic> device) {
    final raw = '${device['approvalMode'] ?? 'confirm'}'.trim();
    return _kApprovalModes.contains(raw) ? raw : 'confirm';
  }

  _DeviceDraft _draftFor(String botId, Map<String, dynamic> device) {
    final existing = _drafts[botId];
    if (existing != null) {
      return existing;
    }
    final draft = _DeviceDraft(
      approvalMode: _approvalValue(device),
      allowWriteAuto: device['allowWriteAuto'] == true,
      allowMediumAuto: device['allowMediumAuto'] == true,
    );
    _drafts[botId] = draft;
    return draft;
  }

  Future<void> _refresh() async {
    try {
      await widget.controller.refreshHubDevices();
    } on Object catch (error, stackTrace) {
      AppLogger.instance.warn(
        'Hub',
        '刷新设备名册失败',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        context.showAppError('刷新失败：$error');
      }
    }
  }

  Future<void> _save(Map<String, dynamic> device) async {
    final botId = _botIdOf(device);
    if (botId.isEmpty || _busyDevices.contains(botId)) {
      return;
    }
    final draft = _draftFor(botId, device);
    final controller = widget.controller;
    controller.clearHubDeviceActionError();
    setState(() => _busyDevices.add(botId));
    try {
      final updated = await controller.updateHubDevicePolicy(
        botId: botId,
        approvalMode: draft.approvalMode,
        allowWriteAuto: draft.allowWriteAuto,
        allowMediumAuto: draft.allowMediumAuto,
      );
      if (!mounted) {
        return;
      }
      if (updated == null) {
        final error = controller.hubDeviceActionError ?? '未知错误';
        AppLogger.instance.warn('Hub', '保存设备策略失败：$error');
        context.showAppError('保存失败：$error');
        return;
      }
      final saved = _drafts[botId];
      if (saved != null) {
        saved.approvalMode = _approvalValue(updated);
        saved.allowWriteAuto = updated['allowWriteAuto'] == true;
        saved.allowMediumAuto = updated['allowMediumAuto'] == true;
      }
      context.showAppMessage('已保存「${_nameOf(updated)}」的策略。');
      if (mounted) {
        setState(() {});
      }
    } on Object catch (error, stackTrace) {
      AppLogger.instance.error(
        'Hub',
        '保存设备策略失败',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        context.showAppError('保存失败：$error');
      }
    } finally {
      if (mounted) {
        setState(() => _busyDevices.remove(botId));
      }
    }
  }

  Future<void> _remove(Map<String, dynamic> device) async {
    final botId = _botIdOf(device);
    if (botId.isEmpty || _busyDevices.contains(botId)) {
      return;
    }
    final label = _nameOf(device);
    final confirmed = await showAppConfirm(
      context,
      title: '移除「$label」的设备记录？',
      message: '会从主终端设备名册删除这台设备的档案与策略；之后重新接入或配对才会再次出现，此操作无法恢复。',
      actionLabel: '移除',
      destructive: true,
    );
    if (!confirmed || !mounted) {
      return;
    }
    final controller = widget.controller;
    controller.clearHubDeviceActionError();
    setState(() => _busyDevices.add(botId));
    try {
      final ok = await controller.removeHubDevice(botId);
      if (!mounted) {
        return;
      }
      if (ok) {
        _drafts.remove(botId);
        context.showAppMessage('已移除「$label」的设备记录。');
      } else {
        final error = controller.hubDeviceActionError ?? '未知错误';
        AppLogger.instance.warn('Hub', '移除设备失败：$error');
        context.showAppError('移除失败：$error');
      }
    } on Object catch (error, stackTrace) {
      AppLogger.instance.error(
        'Hub',
        '移除设备失败',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        context.showAppError('移除失败：$error');
      }
    } finally {
      if (mounted) {
        setState(() => _busyDevices.remove(botId));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final controller = widget.controller;
    final devices = controller.hubDevices;
    final error = controller.hubDevicesError?.trim() ?? '';
    final actionError = controller.hubDeviceActionError?.trim() ?? '';
    final loading = controller.hubDevicesLoading;
    return Material(
      color: scheme.surfaceContainerLow,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppRadii.lg),
        side: BorderSide(color: scheme.outlineVariant.withValues(alpha: 0.4)),
      ),
      child: Padding(
        padding: const EdgeInsets.all(AppSpacing.lg),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Icon(Icons.dns_outlined, size: 20, color: scheme.primary),
                const AppGap.md(),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text('设备名册', style: AppTextStyles.sectionTitle(scheme)),
                      const AppGap.xs(),
                      Text(
                        '共 ${devices.length} 台；编辑审批模式与自动执行开关后保存生效。',
                        style: AppTextStyles.small(scheme),
                      ),
                    ],
                  ),
                ),
                const AppGap.sm(),
                AppBusyButton(
                  key: const ValueKey('hub-devices-refresh'),
                  label: '刷新',
                  icon: Icons.refresh_rounded,
                  compact: true,
                  busy: loading,
                  onPressed: _refresh,
                ),
              ],
            ),
            if (!controller.isConnected) ...<Widget>[
              const AppGap.md(),
              AppErrorBanner(
                message: error.isEmpty ? '未连接到主终端服务' : error,
                actionLabel: '重试',
                onRetry: () => unawaited(_refresh()),
              ),
            ] else if (error.isNotEmpty && devices.isNotEmpty) ...<Widget>[
              const AppGap.md(),
              AppErrorBanner(
                message: '刷新设备名册失败：$error',
                onRetry: () => unawaited(_refresh()),
              ),
            ],
            if (actionError.isNotEmpty && _busyDevices.isEmpty) ...<Widget>[
              const AppGap.md(),
              AppErrorBanner(message: '设备操作失败：$actionError'),
            ],
            const AppGap.md(),
            if (loading && !controller.hubDevicesLoaded)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: AppSpacing.xl),
                child: Center(
                  child: AppLoadingIndicator(size: AppLoadingSize.md),
                ),
              )
            else if (error.isNotEmpty && devices.isEmpty)
              AppErrorBanner(
                message: '加载设备名册失败：$error',
                actionLabel: '重试',
                onRetry: () => unawaited(_refresh()),
              )
            else if (devices.isEmpty)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: AppSpacing.md),
                child: EmptyState(
                  icon: Icons.devices_other_rounded,
                  title: '还没有设备',
                  message: '分身或客户端完成配对并连入主终端后，会自动同步到设备名册。',
                  compact: true,
                ),
              )
            else
              for (var i = 0; i < devices.length; i++) ...<Widget>[
                if (i > 0) const AppGap.sm(),
                _buildDeviceTile(scheme, devices[i]),
              ],
          ],
        ),
      ),
    );
  }

  Widget _buildDeviceTile(ColorScheme scheme, Map<String, dynamic> device) {
    final botId = _botIdOf(device);
    final label = _nameOf(device);
    final draft = _draftFor(botId.isEmpty ? '__missing__' : botId, device);
    final online = device['online'] == true;
    final platform = '${device['platform'] ?? ''}'.trim();
    final version = '${device['version'] ?? ''}'.trim();
    final kind = '${device['kind'] ?? ''}'.trim();
    final terminalId = '${device['terminalId'] ?? ''}'.trim();
    final transportsRaw = device['transports'];
    final transports = <String>[
      if (transportsRaw is List)
        for (final item in transportsRaw)
          if (item is String && item.trim().isNotEmpty) item.trim(),
    ];
    final transportText = transports.isEmpty
        ? '传输：暂无在线链路'
        : '传输：${transports.map((t) => t == 'lan' ? 'LAN' : t).join(' / ')}';
    final meta = <String>[
      if (platform.isNotEmpty) platform,
      if (version.isNotEmpty) 'v$version',
      if (kind.isNotEmpty) kind,
    ].join(' · ');
    final ids = <String>[
      if (botId.isNotEmpty) 'bot $botId',
      if (terminalId.isNotEmpty) '终端 $terminalId',
    ].join(' · ');
    final busy = _busyDevices.contains(botId);
    return Container(
      key: ValueKey('hub-device-${botId.isEmpty ? label : botId}'),
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(AppRadii.md),
        border: Border.all(
          color: scheme.outlineVariant.withValues(alpha: 0.35),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(label, style: AppTextStyles.cardTitle(scheme)),
                    if (meta.isNotEmpty) ...<Widget>[
                      const AppGap.xxs(),
                      Text(meta, style: AppTextStyles.small(scheme)),
                    ],
                    if (ids.isNotEmpty) ...<Widget>[
                      const AppGap.xxs(),
                      Text(ids, style: AppTextStyles.smallFaint(scheme)),
                    ],
                  ],
                ),
              ),
              const AppGap.sm(),
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: AppSpacing.sm,
                  vertical: AppSpacing.xxs,
                ),
                decoration: BoxDecoration(
                  color: online
                      ? AppColors.success(scheme).withValues(alpha: 0.18)
                      : scheme.surfaceContainerHighest,
                  borderRadius: BorderRadius.circular(AppRadii.pill),
                ),
                child: Text(
                  online ? '在线' : '未连接主终端',
                  style: AppTextStyles.caption(scheme).copyWith(
                    color: online
                        ? scheme.onPrimaryContainer
                        : scheme.onSurfaceVariant,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
          const AppGap.sm(),
          Text(transportText, style: AppTextStyles.small(scheme)),
          const AppGap.md(),
          DropdownButtonFormField<String>(
            key: ValueKey(
              'hub-device-approval-${botId.isEmpty ? label : botId}',
            ),
            initialValue: draft.approvalMode,
            decoration: const InputDecoration(labelText: '审批模式'),
            items: <DropdownMenuItem<String>>[
              for (final mode in _kApprovalModes)
                DropdownMenuItem<String>(
                  value: mode,
                  child: Text(_approvalLabel(mode)),
                ),
            ],
            onChanged: busy
                ? null
                : (value) {
                    if (value != null) {
                      setState(() => draft.approvalMode = value);
                    }
                  },
          ),
          const AppGap.sm(),
          Row(
            children: <Widget>[
              Expanded(
                child: Row(
                  children: <Widget>[
                    Expanded(
                      child: Text('写操作自动执行', style: AppTextStyles.body(scheme)),
                    ),
                    Switch(
                      key: ValueKey(
                        'hub-device-write-auto-${botId.isEmpty ? label : botId}',
                      ),
                      value: draft.allowWriteAuto,
                      onChanged: busy
                          ? null
                          : (value) =>
                                setState(() => draft.allowWriteAuto = value),
                    ),
                  ],
                ),
              ),
              const AppGap.md(),
              Expanded(
                child: Row(
                  children: <Widget>[
                    Expanded(
                      child: Text('中风险自动执行', style: AppTextStyles.body(scheme)),
                    ),
                    Switch(
                      key: ValueKey(
                        'hub-device-medium-auto-${botId.isEmpty ? label : botId}',
                      ),
                      value: draft.allowMediumAuto,
                      onChanged: busy
                          ? null
                          : (value) =>
                                setState(() => draft.allowMediumAuto = value),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const AppGap.sm(),
          Wrap(
            spacing: AppSpacing.sm,
            runSpacing: AppSpacing.sm,
            children: <Widget>[
              AppBusyButton(
                key: ValueKey(
                  'hub-device-save-${botId.isEmpty ? label : botId}',
                ),
                label: '保存',
                variant: AppButtonVariant.primary,
                compact: true,
                busyLabel: '保存中…',
                busy: busy,
                enabled: !busy && botId.isNotEmpty,
                onPressed: () => unawaited(_save(device)),
              ),
              AppBusyButton(
                key: ValueKey(
                  'hub-device-remove-${botId.isEmpty ? label : botId}',
                ),
                label: '移除',
                variant: AppButtonVariant.danger,
                compact: true,
                busyLabel: '移除中…',
                busy: busy,
                enabled: !busy && botId.isNotEmpty,
                onPressed: () => unawaited(_remove(device)),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
