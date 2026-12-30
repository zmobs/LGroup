import 'dart:async';

import 'package:lgroup_app_kit/core/app_colors.dart';
import 'package:lgroup_app_kit/core/app_confirm.dart';
import 'package:lgroup_app_kit/core/app_feedback.dart';
import 'package:lgroup_app_kit/core/app_logger.dart';
import 'package:lgroup_app_kit/core/design_tokens.dart';
import 'package:lgroup_app_kit/core/formatters.dart';
import 'package:lgroup_app_kit/widgets/app_loading.dart';
import 'package:lgroup_app_kit/services/apps/app_entry_state.dart';
import 'package:lgroup_app_kit/services/apps/app_manager_service.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart'
    show defaultTargetPlatform, TargetPlatform;
import 'package:path/path.dart' as p;
import 'package:flutter/material.dart';

/// 应用「高级设置」面板：安装包归档 / 静默参数 / 在线安装 / 运行选项 / 调用说明。
///
/// 主界面只做使用，设置统一放在管理台；面板只依赖数据目录与服务，不读
/// `AppScope`，所以主程序与管理台可以共用同一份实现。
///
/// [embedded] 为 true 时不自己包 `Dialog`，供管理台直接放进页面分区。
class AppAdvancedSettingsPanel extends StatefulWidget {
  const AppAdvancedSettingsPanel({
    super.key,
    required this.definition,
    this.subscribed = true,
    required this.service,
    required this.onChanged,
    this.embedded = false,
  });

  final AppDefinition definition;

  /// 是否已订阅：只影响文案，不影响可编辑项。
  final bool subscribed;
  final AppManagerService service;
  final Future<void> Function() onChanged;
  final bool embedded;

  @override
  State<AppAdvancedSettingsPanel> createState() =>
      _AppAdvancedSettingsPanelState();
}

/// 弹窗形态：主程序直接调用（P4 之后主程序不再有入口，仅供过渡）。
Future<void> showAppAdvancedSettingsDialog(
  BuildContext context, {
  required AppDefinition definition,
  required AppManagerService service,
  required Future<void> Function() onChanged,
  bool subscribed = true,
}) {
  return showDialog<void>(
    context: context,
    builder: (_) => AppAdvancedSettingsPanel(
      definition: definition,
      service: service,
      subscribed: subscribed,
      onChanged: onChanged,
    ),
  );
}

class _AppAdvancedSettingsPanelState extends State<AppAdvancedSettingsPanel> {
  late final AppEntryState _entry = AppEntryState.resolve(
    definition: widget.definition,
    subscribed: widget.subscribed,
    portableInstalled: false,
    portableSupported: true,
  );
  static const String _logTag = 'Apps';

  final Map<String, TextEditingController> _argsControllers =
      <String, TextEditingController>{};
  final Map<String, AppInstallerConfig> _configs =
      <String, AppInstallerConfig>{};
  final Map<String, AppRuntimeOptions> _runtimeOptions =
      <String, AppRuntimeOptions>{};
  final Set<String> _expandedPlatforms = <String>{};

  bool _loading = true;
  bool _busy = false;

  AppDefinition get _definition => widget.definition;

  String _configKey(String appId, String platform) => '$appId|$platform';

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void dispose() {
    for (final controller in _argsControllers.values) {
      controller.dispose();
    }
    super.dispose();
  }

  TextEditingController _argsController(String appId, String platform) {
    return _argsControllers.putIfAbsent(
      _configKey(appId, platform),
      () => TextEditingController(),
    );
  }

  Future<void> _load() async {
    try {
      final configs = <String, AppInstallerConfig>{};
      for (final platform in _entry.app.platforms.keys) {
        configs[_configKey(_definition.id, platform)] = await widget.service
            .loadInstaller(_definition.id, platform: platform);
      }
      final options = await widget.service.loadRuntimeOptions(_definition.id);
      if (!mounted) {
        return;
      }
      for (final platform in _entry.app.platforms.keys) {
        _argsController(_definition.id, platform).text =
            configs[_configKey(_definition.id, platform)]!.silentArgs;
      }
      setState(() {
        _configs
          ..clear()
          ..addAll(configs);
        _runtimeOptions[_definition.id] = options;
        _loading = false;
      });
    } on Object catch (error, stackTrace) {
      AppLogger.instance.warn(
        _logTag,
        '读取 ${_definition.id} 高级设置失败',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        setState(() => _loading = false);
      }
    }
  }

  void _togglePlatform(String key) {
    setState(() {
      if (!_expandedPlatforms.remove(key)) {
        _expandedPlatforms.add(key);
      }
    });
  }

  Future<void> _pickInstaller(String platform) async {
    if (_busy) {
      return;
    }
    try {
      final result = await FilePicker.platform.pickFiles(
        dialogTitle:
            '选择 ${_definition.name} 安装包（${AppPlatforms.label(platform)}）',
        allowMultiple: false,
        type: FileType.custom,
        allowedExtensions: InstallerRegistry.extensionsFor(platform),
      );
      final picked = result?.files ?? const <PlatformFile>[];
      final path = picked.isEmpty ? null : picked.single.path;
      if (path == null || path.isEmpty || !mounted) {
        return;
      }
      final key = _configKey(_definition.id, platform);
      final config = await widget.service.importInstaller(
        _definition.id,
        platform: platform,
        sourcePath: path,
        silentArgs: _argsController(_definition.id, platform).text.trim(),
      );
      if (!mounted) {
        return;
      }
      setState(() => _configs[key] = config);
      context.showAppMessage('已归档 ${p.basename(path)}，它会随数据目录一起备份');
      await widget.onChanged();
    } on Object catch (error, stackTrace) {
      AppLogger.instance.warn(
        _logTag,
        '导入安装包失败',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        context.showAppError('导入安装包失败：$error');
      }
    }
  }

  Future<void> _clearInstaller(String platform) async {
    if (_busy) {
      return;
    }
    final key = _configKey(_definition.id, platform);
    final silentArgs = _argsController(_definition.id, platform).text.trim();
    try {
      await widget.service.deleteInstaller(
        _definition.id,
        platform: platform,
        silentArgs: silentArgs,
      );
      if (!mounted) {
        return;
      }
      setState(() {
        _configs[key] = AppInstallerConfig(silentArgs: silentArgs);
      });
    } on Object catch (error, stackTrace) {
      AppLogger.instance.warn(
        _logTag,
        '清除安装包失败',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        context.showAppError('清除安装包失败：$error');
      }
    }
  }

  Future<void> _saveArgs(String platform, String value) async {
    final key = _configKey(_definition.id, platform);
    final config = _configs[key] ?? const AppInstallerConfig();
    final saved = AppInstallerConfig(
      installerPath: config.installerPath,
      silentArgs: value.trim(),
      sizeBytes: config.sizeBytes,
    );
    _configs[key] = saved;
    try {
      await widget.service.saveInstaller(
        _definition.id,
        saved,
        platform: platform,
      );
    } on Object catch (error, stackTrace) {
      AppLogger.instance.warn(
        _logTag,
        '保存静默参数失败',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        context.showAppError('保存静默参数失败：$error');
      }
    }
  }

  Future<void> _installArchived(String platform, {required bool silent}) async {
    if (_busy) {
      return;
    }
    final key = _configKey(_definition.id, platform);
    var config = _configs[key] ?? const AppInstallerConfig();
    final installer = widget.service.resolveInstallerPath(config);
    if (installer.isEmpty) {
      context.showAppError('请先选择安装包');
      return;
    }
    final confirmed = await showAppConfirm(
      context,
      title: '安装 ${_definition.name}',
      message:
          '将在这台设备上运行本机安装包：\n$installer\n\n'
          '${silent ? '优先静默安装；系统可能弹一次授权确认。' : '将打开安装包，由你手动完成安装。'}',
      actionLabel: '安装',
    );
    if (!confirmed || !mounted) {
      return;
    }
    setState(() => _busy = true);
    try {
      // 参数框最后一次修改也要落盘，避免「装了但用的是旧参数」。
      config = AppInstallerConfig(
        installerPath: config.installerPath,
        silentArgs: _argsController(_definition.id, platform).text.trim(),
        sizeBytes: config.sizeBytes,
      );
      await widget.service.saveInstaller(
        _definition.id,
        config,
        platform: platform,
      );
      _configs[key] = config;
      final result = await widget.service.install(_entry.app, silent: silent);
      if (!mounted) {
        return;
      }
      if (result.ok) {
        context.showAppMessage(result.message);
      } else {
        context.showAppError(result.message);
      }
      await widget.onChanged();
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

  Future<void> _installViaChannel(
    AppInstallChannel channel,
    String platform,
  ) async {
    if (_busy) {
      return;
    }
    final command = channel.commandText(platform);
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
        _entry.app,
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
      await widget.onChanged();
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

  Future<void> _saveRuntimeOptions(AppRuntimeOptions options) async {
    try {
      await widget.service.saveRuntimeOptions(_definition.id, options);
      if (!mounted) {
        return;
      }
      setState(() => _runtimeOptions[_definition.id] = options);
      context.showAppMessage('已更新 ${_definition.name} 运行选项');
    } on Object catch (error, stackTrace) {
      AppLogger.instance.warn(
        _logTag,
        '保存 ${_definition.name} 运行选项失败',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        context.showAppError('保存运行选项失败');
      }
    }
  }

  Future<void> _setSkipPermissions(bool value) async {
    if (value) {
      final confirmed = await showAppConfirm(
        context,
        title: '允许跳过 CLI 权限确认？',
        message:
            '开启后 ${_definition.name} 执行任务时可自行修改本机文件。'
            '这个开关只能在本机关闭，不会通过聊天室下发。',
        actionLabel: '允许',
      );
      if (!confirmed) {
        return;
      }
    }
    await _saveRuntimeOptions(
      (_runtimeOptions[_definition.id] ?? const AppRuntimeOptions()).copyWith(
        skipPermissions: value,
      ),
    );
  }

  Future<void> _setResumeSession(bool value) async {
    if (value) {
      final confirmed = await showAppConfirm(
        context,
        title: '允许复用上次会话？',
        message:
            '开启后 ${_definition.name} 的连续任务会接着上次上下文；'
            '会话标识保存在本机，远程请求者不能指定。',
        actionLabel: '允许',
      );
      if (!confirmed) {
        return;
      }
    }
    await _saveRuntimeOptions(
      (_runtimeOptions[_definition.id] ?? const AppRuntimeOptions()).copyWith(
        resumeSession: value,
      ),
    );
  }

  Future<void> _clearSession() async {
    final confirmed = await showAppConfirm(
      context,
      title: '清空续接会话？',
      message: '清空后下一次任务会重新开一个会话，原会话上下文不再续接。',
      actionLabel: '清空',
      destructive: true,
    );
    if (!confirmed) {
      return;
    }
    await _saveRuntimeOptions(
      (_runtimeOptions[_definition.id] ?? const AppRuntimeOptions()).copyWith(
        sessionId: '',
      ),
    );
  }

  Future<void> _pickWorkingDirectory() async {
    if (_busy) {
      return;
    }
    final directory = await FilePicker.platform.getDirectoryPath(
      dialogTitle: '选择 ${_definition.name} 工作目录',
    );
    if (directory == null || directory.isEmpty || !mounted) {
      return;
    }
    await _saveRuntimeOptions(
      (_runtimeOptions[_definition.id] ?? const AppRuntimeOptions()).copyWith(
        workingDirectory: directory,
      ),
    );
  }

  /// 手动指定「本机已安装位置」：只在检测不到常见路径时用。
  Future<void> _pickExecutablePath() async {
    if (_busy) {
      return;
    }
    final result = await FilePicker.platform.pickFiles(
      dialogTitle: '选择 ${_definition.name} 的可执行文件',
      allowMultiple: false,
    );
    final picked = result?.files ?? const <PlatformFile>[];
    final path = picked.isEmpty ? null : picked.single.path;
    if (path == null || path.isEmpty || !mounted) {
      return;
    }
    await _saveRuntimeOptions(
      (_runtimeOptions[_definition.id] ?? const AppRuntimeOptions()).copyWith(
        executablePath: path,
      ),
    );
  }

  /// macOS 上应用常是 `.app` 目录，不能只挑文件。
  Future<void> _pickExecutableDirectory() async {
    if (_busy) {
      return;
    }
    final directory = await FilePicker.platform.getDirectoryPath(
      dialogTitle: '选择 ${_definition.name} 的 .app / 安装目录',
    );
    if (directory == null || directory.isEmpty || !mounted) {
      return;
    }
    await _saveRuntimeOptions(
      (_runtimeOptions[_definition.id] ?? const AppRuntimeOptions()).copyWith(
        executablePath: directory,
      ),
    );
  }

  Future<void> _clearExecutablePath() async {
    final confirmed = await showAppConfirm(
      context,
      title: '清空本机安装位置？',
      message: '清空后恢复按内置常见路径与 PATH 自动检测；已经能检测到的位置不受影响。',
      actionLabel: '清空',
      destructive: true,
    );
    if (!confirmed) {
      return;
    }
    await _saveRuntimeOptions(
      (_runtimeOptions[_definition.id] ?? const AppRuntimeOptions()).copyWith(
        executablePath: '',
      ),
    );
  }

  Future<void> _clearWorkingDirectory() async {
    final confirmed = await showAppConfirm(
      context,
      title: '清空工作目录？',
      message: '清空后需要项目目录的动作会直接失败；重新选择即可恢复。',
      actionLabel: '清空',
      destructive: true,
    );
    if (!confirmed) {
      return;
    }
    await _saveRuntimeOptions(
      (_runtimeOptions[_definition.id] ?? const AppRuntimeOptions()).copyWith(
        workingDirectory: '',
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final content = ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 720, maxHeight: 780),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Padding(
            padding: const EdgeInsets.fromLTRB(
              AppSpacing.xl,
              AppSpacing.lg,
              AppSpacing.sm,
              AppSpacing.md,
            ),
            child: Row(
              children: <Widget>[
                Expanded(
                  child: Text(
                    '${_definition.name} · 高级设置',
                    style: TextStyle(
                      fontSize: AppTextSizes.title,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                if (!widget.embedded)
                  IconButton(
                    onPressed: () => Navigator.of(context).maybePop(),
                    icon: const Icon(Icons.close_rounded, size: 20),
                    tooltip: '关闭',
                  ),
              ],
            ),
          ),
          Divider(height: 1, color: scheme.outlineVariant),
          Flexible(
            child: _loading
                ? const Padding(
                    padding: EdgeInsets.all(AppSpacing.xxl),
                    child: Center(
                      child: AppLoadingIndicator(size: AppLoadingSize.md),
                    ),
                  )
                : SingleChildScrollView(
                    padding: const EdgeInsets.symmetric(
                      horizontal: AppSpacing.xl,
                      vertical: AppSpacing.lg,
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: <Widget>[
                        if (_entry.app.platforms.isEmpty)
                          Text(
                            '该应用还没有声明适配平台，暂不支持自动检测与安装。',
                            style: TextStyle(
                              fontSize: AppTextSizes.body,
                              color: scheme.onSurfaceVariant,
                            ),
                          )
                        else
                          for (final platform in _entry.app.platforms.keys)
                            _buildPlatformSection(scheme, platform),
                        if (!_definition.managedInstall) ...<Widget>[
                          const SizedBox(height: AppSpacing.md),
                          Text(
                            '由系统安装；LGroup 只负责检测与启动，不归档安装包。',
                            style: TextStyle(
                              fontSize: AppTextSizes.small,
                              color: scheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                        if (_entry.app.invokes.isNotEmpty) ...<Widget>[
                          const SizedBox(height: AppSpacing.md),
                          _buildInvokeSection(scheme),
                        ],
                        if (_hasRuntimeOptions()) ...<Widget>[
                          const SizedBox(height: AppSpacing.md),
                          _buildRuntimeSection(scheme),
                        ],
                      ],
                    ),
                  ),
          ),
          if (_busy)
            const Padding(
              padding: EdgeInsets.symmetric(horizontal: AppSpacing.xl),
              child: AppLinearProgress(),
            ),
          if (!widget.embedded) ...[
            Divider(height: 1, color: scheme.outlineVariant),
            Padding(
              padding: const EdgeInsets.all(AppSpacing.md),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: <Widget>[
                  TextButton(
                    onPressed: () => Navigator.of(context).maybePop(),
                    child: const Text('关闭'),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
    if (widget.embedded) {
      return content;
    }
    return Dialog(
      insetPadding: const EdgeInsets.all(AppSpacing.xl),
      child: content,
    );
  }

  Widget _buildPlatformSection(ColorScheme scheme, String platform) {
    final spec = _entry.app.specFor(platform);
    if (spec == null) {
      return const SizedBox.shrink();
    }
    final isMac = platform == AppPlatforms.mac64;
    final current = platform == AppManagerService.platformKey;
    final key = _configKey(_definition.id, platform);
    final config = _configs[key] ?? const AppInstallerConfig();
    final handler = config.installerPath.isEmpty
        ? null
        : InstallerRegistry.resolve(platform, config.installerPath);
    final defaultSilentArgs = spec.defaultSilentArgs.isNotEmpty
        ? spec.defaultSilentArgs
        : handler?.defaultArgs.join(' ') ?? '';
    final expanded = current || _expandedPlatforms.contains(key);
    final summary = current
        ? '安装包按平台保存'
        : config.installerPath.isEmpty
        ? '未归档安装包'
        : widget.service.isArchived(config)
        ? '已归档安装包'
        : '外部安装包';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        const SizedBox(height: AppSpacing.sm),
        Divider(height: 1, color: scheme.outlineVariant.withValues(alpha: 0.4)),
        InkWell(
          onTap: current ? null : () => _togglePlatform(key),
          borderRadius: BorderRadius.circular(AppRadii.sm),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: AppSpacing.sm),
            child: Row(
              children: <Widget>[
                Text(
                  AppPlatforms.label(platform),
                  style: TextStyle(
                    fontSize: AppTextSizes.body,
                    fontWeight: FontWeight.w600,
                    color: scheme.onSurface,
                  ),
                ),
                const SizedBox(width: AppSpacing.sm),
                if (current)
                  _Tag(
                    text: '本机',
                    color: scheme.primary,
                    background: scheme.primary.withValues(alpha: 0.1),
                  )
                else
                  _Tag(
                    text: '备用',
                    color: scheme.onSurfaceVariant,
                    background: scheme.onSurfaceVariant.withValues(alpha: 0.08),
                  ),
                const Spacer(),
                Text(
                  summary,
                  style: TextStyle(
                    fontSize: AppTextSizes.small,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
                if (!current) ...<Widget>[
                  const SizedBox(width: AppSpacing.xxs),
                  Icon(
                    expanded
                        ? Icons.expand_less_rounded
                        : Icons.expand_more_rounded,
                    size: 16,
                    color: scheme.onSurfaceVariant,
                  ),
                ],
              ],
            ),
          ),
        ),
        if (expanded) ...<Widget>[
          const SizedBox(height: AppSpacing.sm),
          Row(
            children: <Widget>[
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Text(
                      config.installerPath.isEmpty
                          ? '未选择安装包'
                          : widget.service.isArchived(config)
                          ? p.basename(config.installerPath)
                          : config.installerPath,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: AppTextSizes.body,
                        color: config.installerPath.isEmpty
                            ? scheme.onSurfaceVariant
                            : scheme.onSurface,
                      ),
                    ),
                    if (config.installerPath.isNotEmpty) ...<Widget>[
                      const SizedBox(height: 2),
                      Text(
                        widget.service.isArchived(config)
                            ? '${config.sizeBytes > 0 ? '${formatBytes(config.sizeBytes)} · ' : ''}已归档，随备份上传'
                            : '外部文件，未归档；重新选择后会复制进数据目录',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: AppTextSizes.caption,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: AppSpacing.sm),
              OutlinedButton(
                onPressed: _busy ? null : () => _pickInstaller(platform),
                child: Text(config.installerPath.isEmpty ? '选择' : '更换'),
              ),
              if (config.installerPath.isNotEmpty)
                IconButton(
                  onPressed: _busy ? null : () => _clearInstaller(platform),
                  icon: const Icon(Icons.close_rounded, size: 16),
                  tooltip: '清除安装包',
                  visualDensity: VisualDensity.compact,
                ),
            ],
          ),
          const SizedBox(height: AppSpacing.sm),
          if (isMac)
            Text(
              'dmg 会直接复制到「应用程序」，pkg 交给系统安装器。',
              style: TextStyle(
                fontSize: AppTextSizes.small,
                color: scheme.onSurfaceVariant,
              ),
            )
          else
            TextField(
              controller: _argsController(_definition.id, platform),
              enabled: !_busy,
              decoration: InputDecoration(
                labelText: '静默参数',
                hintText: defaultSilentArgs.isEmpty
                    ? '留空则打开安装向导'
                    : '留空则使用默认：$defaultSilentArgs',
                isDense: true,
              ),
              onSubmitted: (value) => unawaited(_saveArgs(platform, value)),
            ),
          const SizedBox(height: AppSpacing.md),
          if (current)
            Row(
              children: <Widget>[
                FilledButton(
                  onPressed: _busy || config.installerPath.isEmpty
                      ? null
                      : () => _installArchived(platform, silent: true),
                  child: Text(_busy ? '处理中…' : '安装'),
                ),
                const SizedBox(width: AppSpacing.sm),
                OutlinedButton(
                  onPressed: _busy || config.installerPath.isEmpty
                      ? null
                      : () => _installArchived(platform, silent: false),
                  child: const Text('用安装向导'),
                ),
              ],
            )
          else
            Text(
              '安装包已归档在数据目录，会随备份上传；此平台需在 ${AppPlatforms.label(platform)} 系统上检测和安装。',
              style: TextStyle(
                fontSize: AppTextSizes.small,
                height: 1.5,
                color: scheme.onSurfaceVariant.withValues(alpha: 0.8),
              ),
            ),
          if (current &&
              _entry.app.installChannelsFor(platform).isNotEmpty) ...<Widget>[
            const SizedBox(height: AppSpacing.sm),
            Wrap(
              spacing: AppSpacing.sm,
              runSpacing: AppSpacing.xs,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: <Widget>[
                Text(
                  '在线安装',
                  style: TextStyle(
                    fontSize: AppTextSizes.small,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
                for (final channel in _entry.app.installChannelsFor(platform))
                  OutlinedButton(
                    onPressed: _busy
                        ? null
                        : () => _installViaChannel(channel, platform),
                    child: Text(channel.label),
                  ),
              ],
            ),
          ],
        ],
      ],
    );
  }

  bool _hasRuntimeOptions() {
    return _entry.app.invokes.any(
      (spec) =>
          spec.supportsOwnerSkipPermissions ||
          spec.supportsSessionResume ||
          spec.supportsWorkingDirectory,
    );
  }

  Widget _buildRuntimeSection(ColorScheme scheme) {
    final options =
        _runtimeOptions[_definition.id] ?? const AppRuntimeOptions();
    final supportsSkip = _entry.app.invokes.any(
      (spec) => spec.supportsOwnerSkipPermissions,
    );
    final supportsResume = _entry.app.invokes.any(
      (spec) => spec.supportsSessionResume,
    );
    final supportsWorkDir = _entry.app.invokes.any(
      (spec) => spec.supportsWorkingDirectory,
    );
    return Theme(
      data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
      child: ExpansionTile(
        tilePadding: const EdgeInsets.symmetric(horizontal: AppSpacing.xs),
        childrenPadding: const EdgeInsets.only(bottom: AppSpacing.xs),
        leading: Icon(Icons.tune_rounded, size: 20, color: scheme.primary),
        title: Text(
          '运行选项',
          style: TextStyle(
            fontSize: AppTextSizes.bodyLarge,
            fontWeight: FontWeight.w600,
            color: scheme.onSurface,
          ),
        ),
        subtitle: Padding(
          padding: const EdgeInsets.only(top: 3),
          child: Text(
            '仅本机可改，不会通过聊天室下发；默认全部关闭',
            style: TextStyle(
              fontSize: AppTextSizes.small,
              color: scheme.onSurfaceVariant.withValues(alpha: 0.75),
            ),
          ),
        ),
        children: <Widget>[
          ListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            title: const Text('本机安装位置'),
            subtitle: Text(
              options.executablePath.isEmpty
                  ? '未指定；按内置常见路径与 PATH 自动检测。本机装在别处（nvm / 自定义目录）时在这里指定。'
                  : options.executablePath,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: AppTextSizes.small,
                color: scheme.onSurfaceVariant,
              ),
            ),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                TextButton(
                  onPressed: _pickExecutablePath,
                  child: const Text('选择文件'),
                ),
                if (defaultTargetPlatform == TargetPlatform.macOS)
                  TextButton(
                    onPressed: _pickExecutableDirectory,
                    child: const Text('选择 .app'),
                  ),
                if (options.executablePath.isNotEmpty)
                  TextButton(
                    onPressed: _clearExecutablePath,
                    child: const Text('清空'),
                  ),
              ],
            ),
          ),
          if (supportsSkip)
            SwitchListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              title: Text(
                '允许跳过 CLI 权限确认（-y）',
                style: TextStyle(fontSize: AppTextSizes.body),
              ),
              subtitle: Text(
                '开启后 WorkBuddy 可自行修改文件；机器人每次调用仍要在聊天室确认',
                style: TextStyle(
                  fontSize: AppTextSizes.small,
                  color: scheme.onSurfaceVariant,
                ),
              ),
              value: options.skipPermissions,
              onChanged: (value) => unawaited(_setSkipPermissions(value)),
            ),
          if (supportsResume)
            SwitchListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              title: Text(
                '复用上次会话（--resume）',
                style: TextStyle(fontSize: AppTextSizes.body),
              ),
              subtitle: Text(
                '开启后连续调用会接着上次上下文；关闭或清空会话后每次都是新任务',
                style: TextStyle(
                  fontSize: AppTextSizes.small,
                  color: scheme.onSurfaceVariant,
                ),
              ),
              value: options.resumeSession,
              onChanged: (value) => unawaited(_setResumeSession(value)),
            ),
          if (supportsResume && options.sessionId.isNotEmpty)
            ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              title: Text(
                '当前会话：${options.sessionId}',
                style: TextStyle(fontSize: AppTextSizes.small),
              ),
              trailing: TextButton(
                onPressed: _clearSession,
                child: const Text('清空'),
              ),
            ),
          if (supportsWorkDir)
            ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              title: const Text('工作目录'),
              subtitle: Text(
                options.workingDirectory.isEmpty
                    ? '未设置；需要项目目录的动作会直接失败'
                    : options.workingDirectory,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: AppTextSizes.small,
                  color: scheme.onSurfaceVariant,
                ),
              ),
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  TextButton(
                    onPressed: _pickWorkingDirectory,
                    child: const Text('选择'),
                  ),
                  if (options.workingDirectory.isNotEmpty)
                    TextButton(
                      onPressed: _clearWorkingDirectory,
                      child: const Text('清空'),
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildInvokeSection(ColorScheme scheme) {
    final invokes = _entry.app.invokes;
    return Theme(
      data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
      child: ExpansionTile(
        tilePadding: const EdgeInsets.symmetric(horizontal: AppSpacing.xs),
        childrenPadding: const EdgeInsets.only(bottom: AppSpacing.xs),
        leading: Icon(Icons.terminal_rounded, size: 20, color: scheme.primary),
        title: Text(
          '调用说明',
          style: TextStyle(
            fontSize: AppTextSizes.bodyLarge,
            fontWeight: FontWeight.w600,
            color: scheme.onSurface,
          ),
        ),
        subtitle: Padding(
          padding: const EdgeInsets.only(top: 3),
          child: Text(
            '已注册 ${invokes.length} 个受控动作；机器人调用需本机确认，未安装时调用失败且不会自动安装',
            style: TextStyle(
              fontSize: AppTextSizes.small,
              color: scheme.onSurfaceVariant.withValues(alpha: 0.75),
            ),
          ),
        ),
        children: <Widget>[
          for (final spec in invokes) _buildInvokeSpecCard(scheme, spec),
        ],
      ),
    );
  }

  Widget _buildInvokeSpecCard(ColorScheme scheme, AppInvokeSpec spec) {
    final properties = spec.parameters['properties'];
    final required = spec.parameters['required'];
    final entries = properties is Map
        ? properties.entries.toList(growable: false)
        : <MapEntry<Object?, Object?>>[];
    return Container(
      margin: const EdgeInsets.only(bottom: AppSpacing.sm),
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(AppRadii.sm),
        border: Border.all(color: scheme.outlineVariant.withValues(alpha: 0.5)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Row(
            children: <Widget>[
              Expanded(
                child: Text(
                  spec.id,
                  style: TextStyle(
                    fontSize: AppTextSizes.body,
                    fontWeight: FontWeight.w600,
                    color: scheme.onSurface,
                  ),
                ),
              ),
              _Tag(
                text: spec.write ? '写操作' : '只读',
                color: spec.write
                    ? AppColors.warning(scheme)
                    : scheme.onSurfaceVariant,
                background:
                    (spec.write
                            ? AppColors.warning(scheme)
                            : scheme.onSurfaceVariant)
                        .withValues(alpha: 0.1),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.xxs),
          Text(
            spec.label,
            style: TextStyle(
              fontSize: AppTextSizes.small,
              color: scheme.primary,
            ),
          ),
          const SizedBox(height: AppSpacing.xxs),
          Text(
            spec.description,
            style: TextStyle(
              fontSize: AppTextSizes.small,
              height: 1.45,
              color: scheme.onSurfaceVariant,
            ),
          ),
          if (entries.isNotEmpty) ...<Widget>[
            const SizedBox(height: AppSpacing.sm),
            Text(
              '参数',
              style: TextStyle(
                fontSize: AppTextSizes.caption,
                fontWeight: FontWeight.w600,
                color: scheme.onSurfaceVariant.withValues(alpha: 0.8),
              ),
            ),
            const SizedBox(height: AppSpacing.xxs),
            for (final entry in entries)
              _buildInvokeParam(scheme, entry, required),
          ],
        ],
      ),
    );
  }

  Widget _buildInvokeParam(
    ColorScheme scheme,
    MapEntry<Object?, Object?> entry,
    Object? required,
  ) {
    final schema = entry.value is Map
        ? entry.value as Map
        : const <Object?, Object?>{};
    final type = schema['type']?.toString() ?? 'string';
    final isRequired = required is List && required.contains(entry.key);
    final items = schema['items'];
    final enumValues = schema['enum'] ?? (items is Map ? items['enum'] : null);
    final hints = <String>[
      type,
      if (isRequired) '必填',
      if (enumValues is List && enumValues.isNotEmpty)
        '可选 ${enumValues.join(' / ')}',
    ];
    final description = schema['description']?.toString() ?? '';
    return Padding(
      padding: const EdgeInsets.only(top: AppSpacing.xxs),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(
            '${entry.key}  ·  ${hints.join(' · ')}',
            style: TextStyle(
              fontSize: AppTextSizes.small,
              color: scheme.onSurface,
            ),
          ),
          if (description.isNotEmpty)
            Text(
              description,
              style: TextStyle(
                fontSize: AppTextSizes.caption,
                color: scheme.onSurfaceVariant.withValues(alpha: 0.85),
              ),
            ),
        ],
      ),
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
