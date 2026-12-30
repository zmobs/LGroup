import 'dart:async';

import 'package:lgroup_app_kit/core/app_colors.dart';
import 'package:lgroup_app_kit/core/app_confirm.dart';
import 'package:lgroup_app_kit/core/app_feedback.dart';
import 'package:lgroup_app_kit/core/app_logger.dart';
import 'package:lgroup_app_kit/core/design_tokens.dart';
import 'package:lgroup_app_kit/core/formatters.dart';
import 'package:lgroup_platform_core/terminal_platforms.dart';
import 'package:lgroup_app_kit/services/apps/app_catalog_store.dart';
import 'package:lgroup_app_kit/services/apps/app_entry_state.dart';
import 'package:lgroup_app_kit/services/apps/app_launch_service.dart';
import 'package:lgroup_app_kit/services/apps/app_manager_service.dart';
import 'package:lgroup_app_kit/widgets/app_instructions_view.dart';

import 'package:flutter/material.dart';
import 'package:lgroup_app_kit/widgets/app_loading.dart';

import 'package:lgroup_app_kit/widgets/apps/app_icon_tile.dart';

import 'app_manifest_conflict_dialog.dart';

/// 应用详情弹窗：状态、说明、主行动作（订阅 / 安装 / 打开）与高级设置入口。
///
/// 所有安装动作都在用户确认后触发；「高级设置」承接原来应用页的安装包归档、
/// 静默参数、在线安装、运行选项与调用说明。
class AppDetailDialog extends StatefulWidget {
  const AppDetailDialog({
    super.key,
    required this.entry,
    required this.service,
    required this.catalog,
    required this.launchService,
    required this.onChanged,
    this.cloudEnabled = false,
  });

  final AppEntryState entry;
  final AppManagerService service;
  final AppCatalogStore? catalog;
  final AppLaunchService? launchService;

  /// 订阅 / 安装 / 卸载后回调：应用页据此刷新网格。
  final Future<void> Function() onChanged;
  final bool cloudEnabled;

  @override
  State<AppDetailDialog> createState() => _AppDetailDialogState();
}

class _AppDetailDialogState extends State<AppDetailDialog> {
  static const String _logTag = 'Apps';

  late AppInstallStatus? _status = widget.entry.legacyStatus;
  late bool _portableInstalled = widget.entry.portableInstalled;
  late bool _subscribed = widget.entry.subscribed;
  bool _busy = false;
  AppInstallerConfig _config = const AppInstallerConfig();

  /// 下载 dmg / pkg 后交给系统安装器；URL 与参数都来自应用定义。
  final SystemAppInstaller _systemInstaller = SystemAppInstaller();

  AppDefinition get _definition => widget.entry.definition;

  AppEntryState get _state => AppEntryState.resolve(
    definition: _definition,
    subscribed: _subscribed,
    portableInstalled: _portableInstalled,
    portableSupported: widget.entry.portableSupported,
    legacyStatus: _status,
  );

  AppArtifact? get _artifact => widget.catalog?.hostArtifactOf(_definition);

  String? get _hostKey => AppManagerService.platformKey;

  List<AppInstallChannel> get _channels {
    final key = _hostKey;
    return key == null
        ? const <AppInstallChannel>[]
        : widget.entry.app.installChannelsFor(key);
  }

  /// 可「下载后交给系统安装器」的来源（dmg / pkg）；zip / tar.gz 走便携安装。
  List<AppInstallSource> get _downloadable {
    final catalog = widget.catalog;
    if (catalog == null) {
      return const <AppInstallSource>[];
    }
    return _systemInstaller.downloadableSources(
      _definition,
      platform: catalog.hostPlatform,
      arch: catalog.hostArch,
    );
  }

  @override
  void initState() {
    super.initState();
    unawaited(_loadConfig());
  }

  Future<void> _loadConfig() async {
    try {
      final config = await widget.service.loadInstaller(_definition.id);
      if (mounted) {
        setState(() => _config = config);
      }
    } on Object catch (error, stackTrace) {
      AppLogger.instance.warn(
        _logTag,
        '读取 ${_definition.id} 安装包配置失败',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }

  Future<void> _refreshStatus() async {
    try {
      final options = await widget.service.loadRuntimeOptions(_definition.id);
      final status = await widget.service.detect(
        widget.entry.app,
        configuredPath: options.executablePath,
      );
      final portable =
          widget.catalog?.isPortableInstalled(_definition) ?? false;
      if (!mounted) {
        return;
      }
      setState(() {
        _status = status;
        _portableInstalled = portable;
      });
    } on Object catch (error, stackTrace) {
      AppLogger.instance.warn(
        _logTag,
        '检测 ${_definition.id} 安装状态失败',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }

  Future<void> _afterChanged() async {
    await _refreshStatus();
    await widget.onChanged();
  }

  Future<bool> _ensureSubscribed() async {
    if (_subscribed) {
      return true;
    }
    final store = widget.catalog;
    if (store == null) {
      context.showAppError('应用目录不可用，暂时无法订阅');
      return false;
    }
    if (!store.canSubscribe) {
      context.showAppMessage('请先登录账号，再订阅应用');
      return false;
    }
    if (store.isSubscribed(_definition.id)) {
      _subscribed = true;
      return true;
    }
    final confirmed = await showAppConfirm(
      context,
      title: '订阅 ${_definition.name}？',
      message: '订阅会写入账号清单并同步到其它设备；安装包与运行选项只在这台设备生效。',
      actionLabel: '订阅',
    );
    if (!confirmed || !mounted) {
      return false;
    }
    setState(() => _busy = true);
    try {
      final saved = await store.subscribeAndSave(
        _definition,
        resolveConflict: (conflict) =>
            showAppManifestConflictDialog(context, conflict),
      );
      if (!mounted) {
        return false;
      }
      if (saved) {
        setState(() => _subscribed = true);
      }
      return saved;
    } on AppCatalogStoreException catch (error) {
      if (mounted) {
        context.showAppError(error.reason);
      }
      return false;
    } on AppManifestException catch (error) {
      if (mounted) {
        context.showAppError('订阅失败：$error');
      }
      return false;
    } on Object catch (error, stackTrace) {
      AppLogger.instance.error(
        _logTag,
        '订阅 ${_definition.id} 失败',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        context.showAppError('订阅失败：$error');
      }
      return false;
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _subscribeOnly() async {
    if (_busy) {
      return;
    }
    final subscribed = await _ensureSubscribed();
    if (subscribed && mounted) {
      await _afterChanged();
    }
  }

  Future<void> _subscribeAndInstall() async {
    if (_busy) {
      return;
    }
    if (!await _ensureSubscribed() || !mounted) {
      return;
    }
    await _installByHost();
  }

  Future<void> _installByHost() async {
    if (_artifact != null) {
      await _installPortable();
      return;
    }
    final channels = _channels;
    if (channels.isNotEmpty) {
      await _installViaChannel(channels.first);
      return;
    }
    final downloadable = _downloadable;
    if (downloadable.isNotEmpty) {
      await _installDownloaded(downloadable.first);
      return;
    }
    if (_config.installerPath.isNotEmpty) {
      await _installArchived();
      return;
    }
    if (mounted) {
      context.showAppMessage('这个应用需要手动安装，请查看使用说明');
    }
  }

  /// 下载定义里声明的系统安装包（dmg / pkg），复核 sha256 后交给系统安装器。
  Future<void> _installDownloaded(AppInstallSource source) async {
    if (_busy) {
      return;
    }
    final platformKey = _hostKey;
    final artifact = source.artifact;
    if (platformKey == null ||
        artifact == null ||
        artifact.url.isEmpty && artifact.mirrors.isEmpty) {
      context.showAppError('当前系统没有可用的下载来源');
      return;
    }
    final confirmed = await showAppConfirm(
      context,
      title: '下载安装 ${_definition.name}？',
      message:
          '将从官方地址下载并复核 sha256：\n\n'
          '${artifact.urls.first}\n\n'
          'sha256：${artifact.sha256}\n\n'
          '下载完成后交给系统安装器执行，可能需要管理员授权；'
          '安装结果以重新检测到的状态为准。',
      actionLabel: '下载安装',
    );
    if (!confirmed || !mounted) {
      return;
    }
    setState(() => _busy = true);
    try {
      final result = await _systemInstaller.install(
        _definition,
        source,
        platformKey: platformKey,
      );
      if (!mounted) {
        return;
      }
      if (result.ok) {
        context.showAppMessage('已安装 ${_definition.name}');
        await _afterChanged();
      } else {
        context.showAppError('安装失败：${result.message}');
      }
    } on SystemInstallException catch (error) {
      if (mounted) {
        context.showAppError('安装失败：${error.message}');
      }
    } on Object catch (error, stackTrace) {
      AppLogger.instance.warn(
        _logTag,
        '下载安装 ${_definition.id} 失败',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        context.showAppError('安装失败：$error');
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  /// 便携包安装：带依赖一起装，装完把成功项写回账号 lock。
  Future<void> _installPortable() async {
    if (_busy) {
      return;
    }
    final store = widget.catalog;
    final controller = store?.buildController();
    if (store == null || controller == null) {
      context.showAppMessage('请先登录账号，再安装应用');
      return;
    }
    final plan = controller.planForApps(<String>[_definition.id]);
    if (!plan.ok) {
      final reasons = <String>[
        ...plan.blockedReasons.values,
        ...plan.missing.map((key) => '$key 未找到定义'),
      ];
      context.showAppError('安装计划不可用：${reasons.join('；')}');
      return;
    }
    final dependencies = <AppDefinition>[
      for (final definition in plan.ordered)
        if (definition.id != _definition.id) definition,
    ];
    final dependencyText = dependencies.isEmpty
        ? ''
        : '（先装依赖 ${dependencies.map((item) => item.key).join('、')}）';
    final confirmed = await showAppConfirm(
      context,
      title: '安装 ${_definition.name}',
      message:
          '将下载并按 sha256 校验 ${plan.ordered.length} 项$dependencyText，'
          '约 ${formatBytes(plan.bytesFor(store.hostPlatform, store.hostArch))}；'
          '解压到应用数据目录，不需要系统安装器。',
      actionLabel: '安装',
    );
    if (!confirmed || !mounted) {
      return;
    }
    setState(() => _busy = true);
    try {
      final outcomes = await controller.installPlan(plan);
      try {
        await controller.commitOutcomes(outcomes);
      } on Object catch (error, stackTrace) {
        AppLogger.instance.warn(
          _logTag,
          '安装完成但写回 lock 失败',
          error: error,
          stackTrace: stackTrace,
        );
      }
      if (!mounted) {
        return;
      }
      final failed = outcomes.where((item) => !item.ok).toList();
      if (failed.isEmpty) {
        context.showAppMessage(
          '安装完成：${plan.ordered.map((item) => item.key).join('、')}',
        );
      } else {
        context.showAppError('安装失败：${failed.first.message}');
      }
      await _afterChanged();
    } on Object catch (error, stackTrace) {
      AppLogger.instance.error(
        _logTag,
        '安装 ${_definition.name} 失败',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        context.showAppError('安装失败：$error');
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  /// 本地归档安装包：沿用原来应用页的安装路径，静默参数在高级设置里维护。
  Future<void> _installArchived() async {
    if (_busy) {
      return;
    }
    final installer = widget.service.resolveInstallerPath(_config);
    if (installer.isEmpty) {
      context.showAppError('请先在高级设置里选择安装包');
      return;
    }
    final confirmed = await showAppConfirm(
      context,
      title: '安装 ${_definition.name}',
      message:
          '将在这台设备上运行本机安装包：\n$installer\n\n'
          '优先静默安装；系统可能弹一次授权确认。',
      actionLabel: '安装',
    );
    if (!confirmed || !mounted) {
      return;
    }
    setState(() => _busy = true);
    try {
      final result = await widget.service.install(widget.entry.app);
      if (!mounted) {
        return;
      }
      if (result.ok) {
        context.showAppMessage(result.message);
      } else {
        context.showAppError(result.message);
      }
      await _afterChanged();
    } on Object catch (error, stackTrace) {
      AppLogger.instance.warn(
        _logTag,
        '安装 ${_definition.name} 失败',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        context.showAppError('安装失败：$error');
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _installViaChannel(AppInstallChannel channel) async {
    if (_busy) {
      return;
    }
    final key = _hostKey;
    if (key == null) {
      context.showAppError('当前系统不支持这个安装渠道');
      return;
    }
    final command = channel.commandText(key);
    final description = channel.description.isEmpty
        ? ''
        : '${channel.description}\n';
    final confirmed = await showAppConfirm(
      context,
      title: '在线安装 ${_definition.name}',
      message:
          '将执行官方安装命令：\n$command\n\n'
          '$description'
          '命令来自应用内置定义，不会写入自定义参数；完成后自动检测安装结果。',
      actionLabel: '安装',
    );
    if (!confirmed || !mounted) {
      return;
    }
    setState(() => _busy = true);
    try {
      final result = await widget.service.installViaChannel(
        widget.entry.app,
        channel,
      );
      if (!mounted) {
        return;
      }
      if (result.ok) {
        context.showAppMessage(result.message);
      } else {
        context.showAppError(result.message);
      }
      await _afterChanged();
    } on Object catch (error, stackTrace) {
      AppLogger.instance.warn(
        _logTag,
        '在线安装 ${_definition.name} 失败',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        context.showAppError('在线安装失败：$error');
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _openApp() async {
    final service = widget.launchService;
    if (service == null) {
      context.showAppError('启动服务不可用');
      return;
    }
    try {
      final result = await service.open(_definition);
      if (!mounted) {
        return;
      }
      if (result.ok) {
        context.showAppMessage(result.message);
      } else {
        context.showAppError(result.message);
      }
    } on Object catch (error, stackTrace) {
      AppLogger.instance.warn(
        _logTag,
        '启动 ${_definition.name} 失败',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        context.showAppError('启动失败：$error');
      }
    }
  }

  Future<void> _unsubscribe() async {
    final store = widget.catalog;
    if (store == null || _busy) {
      return;
    }
    final confirmed = await showAppConfirm(
      context,
      title: '取消订阅 ${_definition.name}？',
      message: '只从账号清单移除该应用；已安装的文件不会被删除。',
      actionLabel: '取消订阅',
      destructive: true,
    );
    if (!confirmed || !mounted) {
      return;
    }
    setState(() => _busy = true);
    try {
      final saved = await store.unsubscribeAndSave(
        _definition.id,
        resolveConflict: (conflict) =>
            showAppManifestConflictDialog(context, conflict),
      );
      if (!mounted) {
        return;
      }
      setState(() => _subscribed = saved && store.isSubscribed(_definition.id));
      await widget.onChanged();
    } on Object catch (error, stackTrace) {
      AppLogger.instance.warn(
        _logTag,
        '取消订阅 ${_definition.id} 失败',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        context.showAppError('取消订阅失败：$error');
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Dialog(
      insetPadding: const EdgeInsets.all(AppSpacing.xl),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 680, maxHeight: 760),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            _buildHeader(scheme),
            Divider(height: 1, color: scheme.outlineVariant),
            Flexible(
              child: SingleChildScrollView(
                padding: const EdgeInsets.symmetric(
                  horizontal: AppSpacing.xl,
                  vertical: AppSpacing.lg,
                ),
                child: _buildBody(scheme),
              ),
            ),
            if (_busy)
              const Padding(
                padding: EdgeInsets.symmetric(horizontal: AppSpacing.xl),
                child: AppLinearProgress(),
              ),
            Divider(height: 1, color: scheme.outlineVariant),
            _buildFooter(scheme),
          ],
        ),
      ),
    );
  }

  Widget _buildHeader(ColorScheme scheme) {
    final state = _state;
    final roles = _terminalRolesFor();
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.xl,
        AppSpacing.lg,
        AppSpacing.sm,
        AppSpacing.md,
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          AppIconTile(
            appId: _definition.id,
            name: _definition.name,
            iconUrl: _definition.icon,
            dimmed: state.dimmed,
            size: 48,
          ),
          const SizedBox(width: AppSpacing.md),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Wrap(
                  spacing: AppSpacing.sm,
                  runSpacing: AppSpacing.xxs,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: <Widget>[
                    Text(
                      _definition.name,
                      style: TextStyle(
                        fontSize: AppTextSizes.heading,
                        fontWeight: FontWeight.w600,
                        color: scheme.onSurface,
                      ),
                    ),
                    Text(
                      'v${_definition.version}',
                      style: TextStyle(
                        fontSize: AppTextSizes.caption,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                    _Tag(
                      text: _definition.kind.label,
                      color: _definition.kind == AppKind.smart
                          ? scheme.primary
                          : scheme.onSurfaceVariant,
                      background:
                          (_definition.kind == AppKind.smart
                                  ? scheme.primary
                                  : scheme.onSurfaceVariant)
                              .withValues(alpha: 0.1),
                    ),
                    _statusChip(scheme),
                  ],
                ),
                const SizedBox(height: AppSpacing.xs),
                Wrap(
                  spacing: AppSpacing.xs,
                  runSpacing: AppSpacing.xxs,
                  children: <Widget>[
                    _Tag(
                      text: _subscribed ? '已订阅' : '未订阅',
                      color: _subscribed
                          ? scheme.primary
                          : scheme.onSurfaceVariant,
                      background:
                          (_subscribed
                                  ? scheme.primary
                                  : scheme.onSurfaceVariant)
                              .withValues(alpha: 0.1),
                    ),
                    if (widget.cloudEnabled)
                      _Tag(
                        text: '账号已启用',
                        color: scheme.primary,
                        background: scheme.primary.withValues(alpha: 0.1),
                      ),
                    for (final role in roles) _terminalTag(scheme, role),
                  ],
                ),
              ],
            ),
          ),
          IconButton(
            onPressed: () => Navigator.of(context).maybePop(),
            icon: const Icon(Icons.close_rounded, size: 20),
            tooltip: '关闭',
          ),
        ],
      ),
    );
  }

  Widget _buildBody(ColorScheme scheme) {
    final state = _state;
    final dependencies = _definition.dependencies;
    final instructions =
        widget.catalog?.definitionOf(_definition.id)?.instructions ??
        _definition.instructions;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Text(
          _definition.description,
          style: TextStyle(
            fontSize: AppTextSizes.body,
            height: 1.5,
            color: scheme.onSurfaceVariant,
          ),
        ),
        if (dependencies.isNotEmpty) ...<Widget>[
          const SizedBox(height: AppSpacing.sm),
          Wrap(
            spacing: AppSpacing.xs,
            runSpacing: AppSpacing.xxs,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: <Widget>[
              Text(
                '依赖',
                style: TextStyle(
                  fontSize: AppTextSizes.caption,
                  color: scheme.onSurfaceVariant.withValues(alpha: 0.7),
                ),
              ),
              for (final dependency in dependencies)
                _Tag(
                  text: dependency.key,
                  color: scheme.onSurfaceVariant,
                  background: scheme.onSurfaceVariant.withValues(alpha: 0.08),
                ),
            ],
          ),
        ],
        if (state.availability == AppEntryAvailability.unsupported) ...<Widget>[
          const SizedBox(height: AppSpacing.sm),
          _buildCompatibilityNotice(scheme),
        ],
        if (_definition.effectiveAgents.any(
          (agent) => agent.login == 'separate',
        )) ...<Widget>[
          const SizedBox(height: AppSpacing.sm),
          _buildLoginNotice(scheme),
        ],
        if (instructions.trim().isNotEmpty) ...<Widget>[
          const SizedBox(height: AppSpacing.md),
          Container(
            padding: const EdgeInsets.all(AppSpacing.md),
            decoration: BoxDecoration(
              color: scheme.surfaceContainerHigh.withValues(alpha: 0.6),
              borderRadius: BorderRadius.circular(AppRadii.sm),
            ),
            child: AppInstructionsView(markdown: instructions, maxHeight: 220),
          ),
        ],
      ],
    );
  }

  Widget _buildFooter(ColorScheme scheme) {
    final actions = _buildActionButtons();
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.xl,
        AppSpacing.md,
        AppSpacing.xl,
        AppSpacing.md,
      ),
      child: Wrap(
        spacing: AppSpacing.sm,
        runSpacing: AppSpacing.xs,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: <Widget>[
          for (final action in actions) action,
          if (_subscribed)
            TextButton(
              onPressed: _busy ? null : _unsubscribe,
              child: const Text('取消订阅'),
            ),
          TextButton(
            onPressed: () => Navigator.of(context).maybePop(),
            child: const Text('关闭'),
          ),
        ],
      ),
    );
  }

  List<Widget> _buildActionButtons() {
    final state = _state;
    final busy = _busy;
    if (state.availability == AppEntryAvailability.installedUnsubscribed) {
      // 本机已经装好（系统安装 / PATH / 手动指定路径）：只差账号订阅，
      // 不要再用「订阅并安装」把用户推去走一遍安装流程。
      final canSubscribe = widget.catalog?.canSubscribe ?? false;
      return <Widget>[
        FilledButton(
          onPressed: busy
              ? null
              : canSubscribe
              ? _subscribeOnly
              : () => context.showAppMessage('请先登录账号，再订阅应用'),
          child: Text(canSubscribe ? '订阅并使用' : '登录后订阅'),
        ),
        if (state.definition.launchable)
          OutlinedButton.icon(
            onPressed: busy ? null : _openApp,
            icon: const Icon(Icons.open_in_new_rounded, size: 18),
            label: const Text('打开'),
          ),
        OutlinedButton(
          onPressed: busy ? null : _refreshStatus,
          child: const Text('重新检测'),
        ),
      ];
    }
    if (state.installed) {
      return <Widget>[
        if (_definition.launchable)
          FilledButton.icon(
            onPressed: busy ? null : _openApp,
            icon: const Icon(Icons.open_in_new_rounded, size: 18),
            label: const Text('打开'),
          ),
        if (!state.subscribed)
          OutlinedButton(
            onPressed: busy ? null : _subscribeOnly,
            child: const Text('订阅'),
          ),
        OutlinedButton(
          onPressed: busy ? null : _refreshStatus,
          child: const Text('重新检测'),
        ),
      ];
    }
    if (!state.subscribed) {
      final canSubscribe = widget.catalog?.canSubscribe ?? false;
      return <Widget>[
        FilledButton(
          onPressed: busy
              ? null
              : canSubscribe
              ? _subscribeAndInstall
              : () => context.showAppMessage('请先登录账号，再订阅应用'),
          child: Text(canSubscribe ? '订阅并安装' : '登录后订阅'),
        ),
        OutlinedButton(
          onPressed: busy ? null : _refreshStatus,
          child: const Text('重新检测'),
        ),
      ];
    }
    if (state.availability == AppEntryAvailability.unsupported) {
      return <Widget>[
        OutlinedButton(
          onPressed: busy ? null : _refreshStatus,
          child: const Text('重新检测'),
        ),
      ];
    }
    if (_artifact != null) {
      return <Widget>[
        FilledButton(
          onPressed: busy ? null : _installPortable,
          child: Text(busy ? '安装中…' : '安装'),
        ),
        OutlinedButton(
          onPressed: busy ? null : _refreshStatus,
          child: const Text('重新检测'),
        ),
      ];
    }
    final channels = _channels;
    final downloadable = _downloadable;
    if (channels.isNotEmpty || downloadable.isNotEmpty) {
      return <Widget>[
        for (final channel in channels)
          OutlinedButton(
            onPressed: busy ? null : () => _installViaChannel(channel),
            child: Text(channel.label),
          ),
        for (final source in downloadable)
          OutlinedButton(
            onPressed: busy ? null : () => _installDownloaded(source),
            child: Text(source.displayLabel, overflow: TextOverflow.ellipsis),
          ),
        OutlinedButton(
          onPressed: busy ? null : _refreshStatus,
          child: const Text('重新检测'),
        ),
      ];
    }
    if (_config.installerPath.isNotEmpty) {
      return <Widget>[
        FilledButton(
          onPressed: busy ? null : _installArchived,
          child: Text(busy ? '安装中…' : '安装'),
        ),
        OutlinedButton(
          onPressed: busy ? null : _refreshStatus,
          child: const Text('重新检测'),
        ),
      ];
    }
    return <Widget>[
      OutlinedButton(
        onPressed: busy ? null : _refreshStatus,
        child: const Text('重新检测'),
      ),
    ];
  }

  Widget _statusChip(ColorScheme scheme) {
    final availability = _state.availability;
    final state = switch (availability) {
      AppEntryAvailability.installed => '已安装',
      AppEntryAvailability.installedUnsubscribed => '已安装 · 未订阅',
      AppEntryAvailability.notInstalled => '未安装',
      AppEntryAvailability.unsupported => '本机不兼容',
      AppEntryAvailability.unsubscribed => '未订阅',
    };
    final color =
        availability == AppEntryAvailability.installed ||
            availability == AppEntryAvailability.installedUnsubscribed
        ? scheme.primary
        : scheme.onSurfaceVariant;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(AppRadii.pill),
      ),
      child: Text(
        state,
        style: TextStyle(
          fontSize: AppTextSizes.small,
          fontWeight: FontWeight.w600,
          color: color,
        ),
      ),
    );
  }

  Widget _buildLoginNotice(ColorScheme scheme) {
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.md,
        vertical: AppSpacing.sm,
      ),
      decoration: BoxDecoration(
        color: scheme.primary.withValues(alpha: 0.06),
        borderRadius: BorderRadius.circular(AppRadii.sm),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Icon(Icons.login_rounded, size: 16, color: scheme.primary),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Text(
              '该应用的 CLI 需要单独登录一次：在终端运行内置 CLI 并输入 /login 完成登录。'
              '登录状态由 CLI 自己保存在本机，LGroup 不保存账号信息；登录后调用会自动复用。',
              style: TextStyle(
                fontSize: AppTextSizes.small,
                height: 1.5,
                color: scheme.onSurfaceVariant,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildCompatibilityNotice(ColorScheme scheme) {
    final warning = AppColors.warning(scheme);
    final labels = widget.entry.app.platforms.keys
        .map(AppPlatforms.shortLabel)
        .join(' / ');
    final message = labels.isEmpty
        ? '本机不兼容：该应用没有适配当前系统的产物。'
        : '本机不兼容：该应用仅适配 $labels。安装包可以照常归档，安装需在适配的系统上进行。';
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.md,
        vertical: AppSpacing.sm,
      ),
      decoration: BoxDecoration(
        color: warning.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(AppRadii.sm),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Icon(Icons.info_outline_rounded, size: 16, color: warning),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Text(
              message,
              style: TextStyle(
                fontSize: AppTextSizes.small,
                height: 1.5,
                color: scheme.onSurfaceVariant,
              ),
            ),
          ),
        ],
      ),
    );
  }

  List<TerminalRole> _terminalRolesFor() {
    final roles = <TerminalRole>[];
    for (final platform in AppPlatforms.all) {
      if (!widget.entry.app.platforms.containsKey(platform)) {
        continue;
      }
      final role = terminalPlatformForAppPlatform(platform)?.role;
      if (role != null && !roles.contains(role)) {
        roles.add(role);
      }
    }
    return roles;
  }

  Widget _terminalTag(ColorScheme scheme, TerminalRole role) {
    final color = role == TerminalRole.primary
        ? scheme.primary
        : scheme.onSurfaceVariant;
    return _Tag(
      text: role.label,
      color: color,
      background: color.withValues(alpha: 0.1),
    );
  }
}

class _Tag extends StatelessWidget {
  const _Tag({
    required this.text,
    required this.color,
    required this.background,
  });

  final String text;
  final Color color;
  final Color background;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 1.5),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(9),
      ),
      child: Text(
        text,
        style: TextStyle(
          fontSize: AppTextSizes.caption,
          fontWeight: FontWeight.w600,
          color: color,
        ),
      ),
    );
  }
}
