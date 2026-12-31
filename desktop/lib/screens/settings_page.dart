import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show kDebugMode;
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import 'package:lgroup_app_kit/core/app_confirm.dart';
import 'package:lgroup_app_kit/core/app_feedback.dart';
import 'package:lgroup_app_kit/core/app_info.dart';
import 'package:lgroup_app_kit/core/app_logger.dart';
import 'package:lgroup_app_kit/core/app_shortcuts.dart';
import 'package:lgroup_app_kit/core/design_tokens.dart';
import 'package:lgroup_app_kit/widgets/app_loading.dart';
import 'package:lgroup_app_kit/data/editor_preferences.dart';
import 'package:lgroup_app_kit/data/app_config.dart';
import 'package:lgroup_app_kit/services/bug_report/bug_report_service.dart';
import 'package:lgroup_app_kit/services/chat/account_controller.dart';
import 'package:lgroup_app_kit/services/chat/chat_server_url.dart';
import 'package:lgroup_app_kit/services/ctl/app_screenshot_service.dart';
import 'package:lgroup_app_kit/services/file_association_service.dart';
import 'package:lgroup_app_kit/services/backup/auto_backup_scheduler.dart';
import 'package:lgroup_app_kit/services/network/network_channel_supervisor.dart';
import 'package:lgroup_app_kit/services/startup_service.dart';
import 'package:lgroup_app_kit/services/hub/hub_device_controller.dart';
import 'package:lgroup_app_kit/services/hub/hub_pairing_controller.dart';
import 'package:lgroup_app_kit/services/update/app_update_controller.dart';
import 'package:lgroup_app_kit/widgets/help_tip.dart';
import 'package:lgroup_app_kit/widgets/hub_device_panel.dart';
import 'package:lgroup_app_kit/widgets/hub_pairing_panel.dart';
import 'package:lgroup_app_kit/widgets/network_channels_panel.dart';

import 'bug_report_dialog.dart';
import 'vault_cli_access_dialog.dart';
import 'log_page.dart';

/// 全屏设置页：左侧分类导航，右侧分组卡片。
///
/// 从左侧栏底部的齿轮进入，取代原先的 460px 弹窗；桌面端有足够空间时优先
/// 用页面而不是弹窗承载设置项。
class SettingsPage extends StatefulWidget {
  const SettingsPage({
    super.key,
    required this.themeMode,
    required this.dataDirectory,
    this.onThemeModeChanged,
    this.startupService,
    this.updateController,
    this.onOpenQuickToolsManager,
    this.onOpenQuickToolRuns,
    this.onOpenDataSecurity,
    this.onRequestUnlock,
    this.accountController,
    this.networkSupervisor,
    this.hubEnabled = false,
    this.hubController,
    this.appConfig,
    this.initialSection = SettingsSection.appearance,
  });

  final ThemeMode themeMode;
  final Directory dataDirectory;
  final ValueChanged<ThemeMode>? onThemeModeChanged;
  final StartupService? startupService;

  /// 应用更新控制器；由主终端注入，独立测试宿主未提供时页面自建一份。
  final AppUpdateController? updateController;

  final VoidCallback? onOpenQuickToolsManager;
  final VoidCallback? onOpenQuickToolRuns;
  final VoidCallback? onOpenDataSecurity;

  /// 请求解锁保险箱。大模型 Key 由主密码加密，锁箱时无法读写。
  final Future<void> Function()? onRequestUnlock;

  /// 账号控制器：一键报障提交时用来取账号 access token 或本机终端凭据。
  final AccountController? accountController;

  /// 统一网络通道监督器：设置页「网络通道」入口展示所有云端 WS / 共享聊天室 / 局域网通道。
  final NetworkChannelSupervisor? networkSupervisor;

  /// Hub 模式开关：为 true 时设置页显示「主终端配对」分区。
  final bool hubEnabled;

  /// Hub 配对 / 信任管理控制器（Hub 模式由主壳传入 [HubChatController]）。
  final HubPairingController? hubController;

  /// 配置读写实例；不注入时用 [AppConfig.instance]（测试可指向临时目录）。
  final AppConfig? appConfig;

  /// 打开时默认选中的分区，便于外部入口（如顶部 LLM 状态灯）直达。
  final SettingsSection initialSection;

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

/// 设置页左侧分区。
///
/// 公开给 `home_shell` 等调用方，便于从外部直接定位到某个分区（例如顶部
/// LLM 状态灯直达「大模型」）。
enum SettingsSection {
  appearance('外观', Icons.palette_outlined, '主题色与明暗模式'),
  startup('启动与后台', Icons.power_settings_new_rounded, '开机自启动与提醒运行方式'),
  association('文件关联', Icons.open_with_rounded, '用本程序打开文本文件'),
  quickTools('快捷入口', Icons.bolt_rounded, '首页顶部的快捷入口与运行记录'),
  security('数据与安全', Icons.shield_outlined, '数据目录、备份恢复与保险箱'),
  hub('主终端配对', Icons.devices_rounded, 'Hub 公钥、已配对终端与信任管理'),
  about('关于', Icons.info_outline_rounded, '版本、构建信息与运行日志');

  const SettingsSection(this.label, this.icon, this.description);

  final String label;
  final IconData icon;
  final String description;
}

class _SettingsPageState extends State<SettingsPage> {
  late final StartupService _startupService =
      widget.startupService ?? StartupService.instance;
  late ThemeMode _themeMode = widget.themeMode;
  late double _editorFontSize = EditorPreferences.instance.fontSize;
  late bool _showLineNumbers = EditorPreferences.instance.showLineNumbers;
  late SettingsSection _section = widget.initialSection;
  late bool _hubEnabled = widget.hubEnabled;
  bool _hubSwitchBusy = false;
  bool _hubSwitchDirty = false;

  AppConfig get _appConfig => widget.appConfig ?? AppConfig.instance;

  List<SettingsSection> get _visibleSections => <SettingsSection>[
    for (final section in SettingsSection.values)
      if (widget.hubEnabled || section != SettingsSection.hub) section,
  ];

  bool? _autoStart;
  bool _autoStartBusy = false;
  String? _autoStartError;

  bool? _fileAssociationEnabled;
  bool _fileAssociationBusy = false;
  String? _fileAssociationMessage;

  bool? _autoBackupEnabled;
  List<String> _autoBackupTimes = const [];
  bool _autoBackupBusy = false;

  String? _workspaceDirectory;
  bool _workspaceBusy = false;

  late final bool _ownsUpdateController = widget.updateController == null;
  late final AppUpdateController _updates =
      widget.updateController ??
      AppUpdateController(dataDirectory: widget.dataDirectory);

  @override
  void initState() {
    super.initState();
    if (_section == SettingsSection.hub && !widget.hubEnabled) {
      _section = SettingsSection.appearance;
    }
    _loadAutoStart();
    _loadFileAssociation();
    _loadAutoBackup();
    unawaited(_loadWorkspaceDirectory());
    unawaited(_updates.load());
  }

  @override
  void dispose() {
    if (_ownsUpdateController) {
      _updates.dispose();
    }
    super.dispose();
  }

  Future<void> _loadAutoStart() async {
    final enabled = await _startupService.isEnabled();
    if (!mounted) {
      return;
    }
    setState(() {
      _autoStart = enabled;
      _autoStartError = null;
    });
  }

  Future<void> _toggleAutoStart(bool value) async {
    if (_autoStartBusy || _autoStart == null) {
      return;
    }
    setState(() {
      _autoStartBusy = true;
      _autoStartError = null;
    });
    final succeeded = await _startupService.setEnabled(value);
    final actual = await _startupService.isEnabled();
    if (!mounted) {
      return;
    }
    setState(() {
      _autoStartBusy = false;
      _autoStart = actual;
      _autoStartError = succeeded && actual == value
          ? null
          : '修改开机自启动失败，请检查系统权限或安全软件设置';
    });
  }

  void _changeTheme(ThemeMode mode) {
    if (mode == _themeMode) {
      return;
    }
    setState(() => _themeMode = mode);
    widget.onThemeModeChanged?.call(mode);
  }

  Future<void> _changeEditorFontSize(double size) async {
    final next = size
        .clamp(EditorPreferences.minFontSize, EditorPreferences.maxFontSize)
        .toDouble();
    if (next == _editorFontSize) {
      return;
    }
    setState(() => _editorFontSize = next);
    await EditorPreferences.instance.setFontSize(next);
  }

  Future<void> _changeShowLineNumbers(bool show) async {
    if (show == _showLineNumbers) {
      return;
    }
    setState(() => _showLineNumbers = show);
    await EditorPreferences.instance.setShowLineNumbers(show);
  }

  Future<void> _loadFileAssociation() async {
    final service = FileAssociationService();
    final registered = service.isSupported && service.isRegistered();
    if (!mounted) {
      return;
    }
    setState(() {
      _fileAssociationEnabled = registered;
      _fileAssociationMessage = service.isSupported
          ? (registered
                ? '已注册：资源管理器右键文本文件即可看到「用 LGroup 打开」。'
                : '未注册：开启后资源管理器右键菜单会出现「用 LGroup 打开」。')
          : '当前系统不支持文件关联。';
    });
  }

  Future<void> _toggleFileAssociation(bool value) async {
    if (_fileAssociationBusy || _fileAssociationEnabled == null) {
      return;
    }
    setState(() {
      _fileAssociationBusy = true;
      _fileAssociationMessage = null;
    });
    final service = FileAssociationService();
    final result = value ? service.register() : service.unregister();
    await AppConfig.instance.writeFileAssociationEnabled(value);
    if (!mounted) {
      return;
    }
    setState(() {
      _fileAssociationBusy = false;
      _fileAssociationEnabled = value ? result.success : !result.success;
      _fileAssociationMessage = result.message;
    });
  }

  Future<void> _toggleHubEnabled(bool value) async {
    if (_hubSwitchBusy || value == _hubEnabled) {
      return;
    }
    setState(() => _hubSwitchBusy = true);
    try {
      await _appConfig.writeHubEnabled(value);
      if (!mounted) {
        return;
      }
      setState(() {
        _hubEnabled = value;
        _hubSwitchDirty = true;
      });
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Hub',
        '保存 hub.enabled 失败',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        context.showAppError('保存 Hub 模式开关失败：$error');
      }
    } finally {
      if (mounted) {
        setState(() => _hubSwitchBusy = false);
      }
    }
  }

  Future<void> _loadAutoBackup() async {
    final enabled = await AppConfig.instance.readAutoBackupEnabled();
    final times = await AppConfig.instance.readAutoBackupTimes();
    if (!mounted) {
      return;
    }
    setState(() {
      _autoBackupEnabled = enabled;
      _autoBackupTimes = times;
    });
  }

  Future<void> _toggleAutoBackup(bool value) async {
    if (_autoBackupBusy || _autoBackupEnabled == null) {
      return;
    }
    setState(() => _autoBackupBusy = true);
    try {
      await AppConfig.instance.writeAutoBackupEnabled(value);
      await AutoBackupScheduler.instance.reloadConfig();
      if (mounted) {
        setState(() => _autoBackupEnabled = value);
      }
    } finally {
      if (mounted) {
        setState(() => _autoBackupBusy = false);
      }
    }
  }

  Future<void> _selectAutoBackupTime(String time) async {
    if (_autoBackupBusy) {
      return;
    }
    final times = <String>[time];
    setState(() {
      _autoBackupBusy = true;
      _autoBackupTimes = times;
    });
    try {
      await AppConfig.instance.writeAutoBackupTimes(times);
      await AutoBackupScheduler.instance.reloadConfig();
    } finally {
      if (mounted) {
        setState(() => _autoBackupBusy = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return escapeShortcut(
      onEscape: () => Navigator.of(context).maybePop(),
      child: Scaffold(
        body: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _buildNavigation(scheme),
            VerticalDivider(
              width: 1,
              thickness: 1,
              color: scheme.outlineVariant.withValues(alpha: 0.4),
            ),
            Expanded(
              child: ColoredBox(
                color: scheme.surface,
                child: SingleChildScrollView(
                  padding: AppSpacing.pagePadding,
                  child: Align(
                    alignment: Alignment.topLeft,
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 720),
                      child: _buildSectionBody(scheme),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildNavigation(ColorScheme scheme) {
    return Container(
      width: 232,
      color: scheme.surfaceContainerLow,
      padding: const EdgeInsets.fromLTRB(16, 26, 16, 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: Row(
              children: [
                Icon(Icons.settings_rounded, size: 18, color: scheme.primary),
                const SizedBox(width: 8),
                Text(
                  '设置',
                  style: TextStyle(
                    fontSize: AppTextSizes.heading,
                    fontWeight: FontWeight.w700,
                    color: scheme.onSurface,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 4),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: Text(
              'LGroup 偏好',
              style: TextStyle(
                fontSize: AppTextSizes.small,
                color: scheme.onSurfaceVariant.withValues(alpha: 0.7),
              ),
            ),
          ),
          const SizedBox(height: 22),
          for (final section in _visibleSections)
            _SettingsNavItem(
              section: section,
              selected: section == _section,
              onTap: () => setState(() => _section = section),
            ),
          const Spacer(),
          Divider(
            height: 1,
            color: scheme.outlineVariant.withValues(alpha: 0.35),
          ),
          const SizedBox(height: 10),
          TextButton.icon(
            onPressed: () => Navigator.of(context).maybePop(),
            icon: const Icon(Icons.arrow_back_rounded, size: 18),
            label: const Text('返回'),
            style: TextButton.styleFrom(
              alignment: Alignment.centerLeft,
              padding: const EdgeInsets.symmetric(horizontal: 10),
              minimumSize: const Size(0, 40),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSectionBody(ColorScheme scheme) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          _section.label,
          style: TextStyle(
            fontSize: AppTextSizes.headline,
            fontWeight: FontWeight.w700,
            color: scheme.onSurface,
          ),
        ),
        const SizedBox(height: 6),
        Text(
          _section.description,
          style: TextStyle(
            fontSize: AppTextSizes.body,
            color: scheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 24),
        switch (_section) {
          SettingsSection.appearance => _buildAppearance(scheme),
          SettingsSection.startup => _buildStartup(scheme),
          SettingsSection.association => _buildAssociation(scheme),
          SettingsSection.quickTools => _buildQuickTools(scheme),
          SettingsSection.security => _buildSecurity(scheme),
          SettingsSection.hub => _buildHub(scheme),
          SettingsSection.about => _buildAbout(scheme),
        },
      ],
    );
  }

  Widget _buildHub(ColorScheme scheme) {
    final controller = widget.hubController;
    if (!widget.hubEnabled) {
      return _InfoBanner(
        scheme: scheme,
        icon: Icons.info_outline_rounded,
        text: '当前未启用主终端 Hub 模式。',
      );
    }
    if (controller == null) {
      return _InfoBanner(
        scheme: scheme,
        icon: Icons.info_outline_rounded,
        text: '主终端服务尚未就绪，请返回主界面等待连接后重试。',
      );
    }
    final deviceController = controller is HubDeviceManagementController
        ? controller as HubDeviceManagementController
        : null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        HubPairingPanel(controller: controller),
        if (deviceController != null) ...<Widget>[
          const AppGap.lg(),
          HubDevicePanel(controller: deviceController),
        ],
      ],
    );
  }

  Widget _buildAppearance(ColorScheme scheme) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _SettingsCard(
          scheme: scheme,
          children: [
            Padding(
              padding: const EdgeInsets.all(18),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _SettingTitle(
                    icon: Icons.brightness_6_outlined,
                    title: '明暗模式',
                    subtitle: '深色适合夜间写作，亮色在白天更清晰',
                    scheme: scheme,
                  ),
                  const SizedBox(height: 16),
                  SizedBox(
                    width: 340,
                    child: SegmentedButton<ThemeMode>(
                      segments: const [
                        ButtonSegment(
                          value: ThemeMode.system,
                          label: Text('跟随系统'),
                        ),
                        ButtonSegment(
                          value: ThemeMode.light,
                          label: Text('亮色'),
                        ),
                        ButtonSegment(value: ThemeMode.dark, label: Text('暗色')),
                      ],
                      selected: {_themeMode},
                      showSelectedIcon: false,
                      onSelectionChanged: (selection) =>
                          _changeTheme(selection.first),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: 16),
        _SettingsCard(
          scheme: scheme,
          children: [
            Padding(
              padding: const EdgeInsets.all(18),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _SettingTitle(
                    icon: Icons.text_fields_rounded,
                    title: '编辑器默认值',
                    subtitle: '新打开的日记与文本编辑器会采用这里的设置',
                    scheme: scheme,
                  ),
                  const SizedBox(height: 16),
                  Row(
                    children: [
                      Text(
                        '默认正文字号',
                        style: TextStyle(
                          fontSize: AppTextSizes.body,
                          color: scheme.onSurface,
                        ),
                      ),
                      const Spacer(),
                      IconButton(
                        onPressed:
                            _editorFontSize > EditorPreferences.minFontSize
                            ? () => unawaited(
                                _changeEditorFontSize(_editorFontSize - 1),
                              )
                            : null,
                        tooltip: '减小字号',
                        icon: const Icon(Icons.remove_rounded, size: 17),
                        visualDensity: VisualDensity.compact,
                      ),
                      SizedBox(
                        width: 32,
                        child: Text(
                          '${_editorFontSize.round()}',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontSize: AppTextSizes.body,
                            color: scheme.onSurface,
                          ),
                        ),
                      ),
                      IconButton(
                        onPressed:
                            _editorFontSize < EditorPreferences.maxFontSize
                            ? () => unawaited(
                                _changeEditorFontSize(_editorFontSize + 1),
                              )
                            : null,
                        tooltip: '增大字号',
                        icon: const Icon(Icons.add_rounded, size: 17),
                        visualDensity: VisualDensity.compact,
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  SwitchListTile(
                    value: _showLineNumbers,
                    onChanged: (value) =>
                        unawaited(_changeShowLineNumbers(value)),
                    title: const Text('默认显示行号'),
                    contentPadding: EdgeInsets.zero,
                  ),
                ],
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildStartup(ColorScheme scheme) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _SettingsCard(
          scheme: scheme,
          children: [
            SwitchListTile(
              key: const ValueKey('hub-enabled-switch'),
              value: _hubEnabled,
              onChanged: _hubSwitchBusy
                  ? null
                  : (value) => unawaited(_toggleHubEnabled(value)),
              contentPadding: const EdgeInsets.symmetric(
                horizontal: 18,
                vertical: 4,
              ),
              secondary: _hubSwitchBusy
                  ? const AppLoadingIndicator(
                      size: AppLoadingSize.md,
                      strokeWidth: 2,
                    )
                  : Icon(Icons.dns_outlined, size: 20, color: scheme.primary),
              title: const Text('主终端 Hub 模式'),
              subtitle: Text(
                _hubSwitchDirty
                    ? '已保存，重启应用后生效。'
                    : '默认开启主终端本地 Hub 服务；关闭后兼容回退旧云端 Room 模式。修改需重启应用生效。',
              ),
            ),
          ],
        ),
        const SizedBox(height: 16),
        _SettingsCard(
          scheme: scheme,
          children: [
            SwitchListTile(
              value: _autoStart ?? false,
              onChanged: _autoStart == null || _autoStartBusy
                  ? null
                  : _toggleAutoStart,
              contentPadding: const EdgeInsets.symmetric(
                horizontal: 18,
                vertical: 4,
              ),
              secondary: _autoStartBusy
                  ? const AppLoadingIndicator(
                      size: AppLoadingSize.md,
                      strokeWidth: 2,
                    )
                  : Icon(
                      Icons.rocket_launch_outlined,
                      size: 20,
                      color: scheme.primary,
                    ),
              title: const Text('开机自启动'),
              subtitle: const Text('登录 Windows 后自动在系统托盘中运行'),
            ),
            if (_autoStartError != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 0, 18, 14),
                child: Text(
                  _autoStartError!,
                  style: TextStyle(
                    fontSize: AppTextSizes.body,
                    color: scheme.error,
                  ),
                ),
              ),
          ],
        ),
        const SizedBox(height: 16),
        _SettingsCard(
          scheme: scheme,
          children: [
            SwitchListTile(
              value: _autoBackupEnabled ?? false,
              onChanged: _autoBackupEnabled == null || _autoBackupBusy
                  ? null
                  : _toggleAutoBackup,
              contentPadding: const EdgeInsets.symmetric(
                horizontal: 18,
                vertical: 4,
              ),
              secondary: _autoBackupBusy
                  ? const AppLoadingIndicator(
                      size: AppLoadingSize.md,
                      strokeWidth: 2,
                    )
                  : Icon(
                      Icons.backup_outlined,
                      size: 20,
                      color: scheme.primary,
                    ),
              title: const Text('定时备份'),
              subtitle: const Text('每天一次；到点未解锁时当天解锁后补跑，次日仍未解锁记已跳过'),
            ),
            if (_autoBackupEnabled ?? false)
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 4, 18, 18),
                child: Wrap(
                  spacing: 8,
                  children: [
                    for (final time in AutoBackupScheduler.availableTimes)
                      ChoiceChip(
                        label: Text(time),
                        selected:
                            _autoBackupTimes.isNotEmpty &&
                            _autoBackupTimes.first == time,
                        showCheckmark: false,
                        onSelected: _autoBackupBusy
                            ? null
                            : (value) {
                                if (value) {
                                  unawaited(_selectAutoBackupTime(time));
                                }
                              },
                      ),
                  ],
                ),
              ),
          ],
        ),
        const SizedBox(height: 16),
        _InfoBanner(
          scheme: scheme,
          icon: Icons.notifications_active_outlined,
          text: '提醒与定时备份依赖 LGroup 保持运行，最小化到托盘后仍会执行。',
          trailing: HelpTip(
            tooltip: '查看运行要求与补记规则',
            onTap: () => showHelpNotesDialog(
              context,
              title: '提醒与定时备份的运行要求',
              titleIcon: Icons.notifications_active_outlined,
              notes: const [
                HelpNote(
                  icon: Icons.minimize_rounded,
                  text: '窗口最小化到托盘后仍会按时执行。',
                ),
                HelpNote(
                  icon: Icons.close_rounded,
                  text: '关闭窗口（×）或从托盘退出后不会触发；定时备份在下次启动当天、解锁后补跑一次，超过当天则记已跳过。',
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildAssociation(ColorScheme scheme) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _SettingsCard(
          scheme: scheme,
          children: [
            SwitchListTile(
              value: _fileAssociationEnabled ?? false,
              onChanged: _fileAssociationEnabled == null || _fileAssociationBusy
                  ? null
                  : _toggleFileAssociation,
              contentPadding: const EdgeInsets.symmetric(
                horizontal: 18,
                vertical: 4,
              ),
              secondary: _fileAssociationBusy
                  ? const AppLoadingIndicator(
                      size: AppLoadingSize.md,
                      strokeWidth: 2,
                    )
                  : Icon(
                      Icons.description_outlined,
                      size: 20,
                      color: scheme.primary,
                    ),
              title: const Text('用本程序打开文本文件'),
              subtitle: Text(
                _fileAssociationMessage ?? '在资源管理器里右键文本文件时选择「用 LGroup 打开」。',
                style: TextStyle(
                  fontSize: AppTextSizes.small,
                  height: 1.5,
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ),
          ],
        ),
        if (kDebugMode) ...[
          const SizedBox(height: 14),
          Text(
            '调试运行时不会自动注册文件关联，避免把开发中的程序写成默认打开方式。',
            style: TextStyle(
              fontSize: AppTextSizes.small,
              height: 1.5,
              color: scheme.onSurfaceVariant.withValues(alpha: 0.7),
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildQuickTools(ColorScheme scheme) {
    final entries = <Widget>[
      if (widget.onOpenQuickToolsManager != null)
        _ActionTile(
          scheme: scheme,
          icon: Icons.tune_rounded,
          title: '管理入口',
          subtitle: '添加、编辑或删除首页顶部的快捷入口',
          onTap: widget.onOpenQuickToolsManager!,
        ),
      if (widget.onOpenQuickToolRuns != null)
        _ActionTile(
          scheme: scheme,
          icon: Icons.history_rounded,
          title: '运行记录',
          subtitle: '查看快捷入口脚本的运行状态与输出',
          onTap: widget.onOpenQuickToolRuns!,
        ),
    ];
    if (entries.isEmpty) {
      return _EmptySection(scheme: scheme, text: '当前没有可管理的快捷入口。');
    }
    return _SettingsCard(scheme: scheme, children: entries);
  }

  String get _workspaceDirectoryLabel {
    final configured = _workspaceDirectory;
    if (configured != null && configured.trim().isNotEmpty) {
      return configured;
    }
    return '${AppConfig.instance.defaultWorkspaceDirectory.path}（默认）';
  }

  Future<void> _loadWorkspaceDirectory() async {
    final configured = await AppConfig.instance.readWorkspaceDirectory();
    if (!mounted) {
      return;
    }
    setState(() => _workspaceDirectory = configured);
  }

  Future<void> _pickWorkspaceDirectory() async {
    if (_workspaceBusy) {
      return;
    }
    setState(() => _workspaceBusy = true);
    try {
      final path = await FilePicker.platform.getDirectoryPath(
        dialogTitle: '选择工程默认目录',
      );
      if (path == null || !mounted) {
        return;
      }
      final normalized = p.normalize(p.absolute(path));
      await AppConfig.instance.writeWorkspaceDirectory(normalized);
      if (!mounted) {
        return;
      }
      setState(() => _workspaceDirectory = normalized);
    } finally {
      if (mounted) {
        setState(() => _workspaceBusy = false);
      }
    }
  }

  Widget _buildSecurity(ColorScheme scheme) {
    final onTap = widget.onOpenDataSecurity;
    final children = <Widget>[
      _ActionTile(
        scheme: scheme,
        icon: Icons.work_outline_rounded,
        title: '工程默认目录',
        subtitle: _workspaceBusy
            ? '正在保存…'
            : '下载账号工程时放到这里：$_workspaceDirectoryLabel',
        onTap: () => unawaited(_pickWorkspaceDirectory()),
      ),
      if (onTap != null)
        _ActionTile(
          scheme: scheme,
          icon: Icons.folder_shared_outlined,
          title: '数据目录与备份恢复',
          subtitle: '切换数据目录、从备份恢复或锁定保险箱',
          onTap: onTap,
        ),
      _ActionTile(
        scheme: scheme,
        icon: Icons.terminal_rounded,
        title: '本机 CLI 访问',
        subtitle: '用 keypass 让本机 CLI 只读已开放的密码选项',
        onTap: () => unawaited(
          showVaultCliAccessDialog(
            context,
            dataDirectory: widget.dataDirectory,
          ),
        ),
      ),
    ];
    return _SettingsCard(scheme: scheme, children: children);
  }

  /// 关于：版本与构建信息属于应用自身，放在设置里而不是插件页。
  /// 日志采集一直在 `core/app_logger.dart`；这里只提供一个查看入口。
  Widget _buildAbout(ColorScheme scheme) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _SettingsCard(
          scheme: scheme,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 18, 18, 12),
              child: Row(
                children: [
                  Container(
                    width: 48,
                    height: 48,
                    decoration: BoxDecoration(
                      color: scheme.primary,
                      borderRadius: BorderRadius.circular(10),
                    ),
                    alignment: Alignment.center,
                    child: Icon(
                      Icons.dashboard_customize_outlined,
                      color: scheme.onPrimary,
                      size: 24,
                    ),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          AppInfo.name,
                          style: TextStyle(
                            fontSize: AppTextSizes.heading,
                            fontWeight: FontWeight.w700,
                            color: scheme.onSurface,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          AppInfo.description,
                          style: TextStyle(
                            fontSize: AppTextSizes.body,
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            Divider(
              height: 1,
              color: scheme.outlineVariant.withValues(alpha: 0.4),
            ),
            _AboutInfoRow(label: '版本号', value: AppInfo.versionLabel),
            Divider(
              height: 1,
              indent: 18,
              endIndent: 18,
              color: scheme.outlineVariant.withValues(alpha: 0.35),
            ),
            _AboutInfoRow(label: '构建日期', value: AppInfo.buildDate),
          ],
        ),
        const SizedBox(height: 16),
        AnimatedBuilder(
          animation: _updates,
          builder: (context, _) => _buildUpdateCard(scheme),
        ),
        const SizedBox(height: 16),
        _SettingsCard(
          scheme: scheme,
          children: [
            _ActionTile(
              scheme: scheme,
              icon: Icons.receipt_long_outlined,
              title: '运行日志',
              subtitle: '查看最近的运行日志，或打开日志目录',
              onTap: () => unawaited(_openLogPage()),
            ),
            _ActionTile(
              scheme: scheme,
              icon: Icons.hub_outlined,
              title: '网络通道',
              subtitle: widget.networkSupervisor == null
                  ? '网络通道监督器尚未就绪'
                  : '查看云端 WS、共享聊天室、局域网直连状态并刷新',
              onTap: () => unawaited(_openNetworkChannels()),
            ),
            _ActionTile(
              scheme: scheme,
              icon: Icons.report_problem_outlined,
              title: '一键报障',
              subtitle: '描述问题并上传当前窗口截图、运行日志与诊断信息',
              onTap: () => unawaited(_openBugReportDialog()),
            ),
          ],
        ),
        const SizedBox(height: 16),
        _InfoBanner(
          scheme: scheme,
          icon: Icons.lock_outline_rounded,
          text: '所有数据均保存在本机；密码库与敏感配置加密存储，可随时通过备份导出。',
        ),
      ],
    );
  }

  Future<void> _openLogPage() async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (routeContext) =>
            LogPage(onBack: () => Navigator.of(routeContext).pop()),
      ),
    );
  }

  Future<void> _openNetworkChannels() async {
    final supervisor = widget.networkSupervisor;
    if (supervisor == null) {
      if (mounted) {
        context.showAppMessage('网络通道监督器尚未就绪');
      }
      return;
    }
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('网络通道'),
        content: SizedBox(
          width: 560,
          child: SingleChildScrollView(
            child: NetworkChannelsPanel(
              supervisor: supervisor,
              margin: EdgeInsets.zero,
            ),
          ),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('关闭'),
          ),
        ],
      ),
    );
  }

  Future<void> _openBugReportDialog() async {
    // 打开弹窗前先截当前窗口；失败则无截图继续，不阻塞报障流程。
    String? screenshotPath;
    try {
      final result = await AppScreenshotService.instance.capture(
        dataDirectory: widget.dataDirectory,
      );
      final raw = result['path'];
      if (raw is String && raw.trim().isNotEmpty) {
        screenshotPath = raw.trim();
      }
    } catch (error, stackTrace) {
      AppLogger.instance.warn(
        'BugReport',
        '打开报障前自动截图失败，继续无截图',
        error: error,
        stackTrace: stackTrace,
      );
    }
    if (!mounted) {
      return;
    }
    final serverUrl = await resolveChatServerUrl(
      dataDirectory: widget.dataDirectory,
    );
    if (!mounted) {
      return;
    }
    final service = BugReportService(
      dataDirectory: widget.dataDirectory,
      serverUrl: serverUrl,
    );
    try {
      await showDialog<void>(
        context: context,
        builder: (_) => BugReportDialog(
          dataDirectory: widget.dataDirectory,
          service: service,
          accountController: widget.accountController,
          screenshotService: AppScreenshotService.instance,
          initialScreenshotPath: screenshotPath,
        ),
      );
    } finally {
      service.close();
    }
  }

  Widget _buildUpdateCard(ColorScheme scheme) {
    final controller = _updates;
    final busy = controller.isBusy;
    final result = controller.result;
    final release = result?.release;
    return _SettingsCard(
      scheme: scheme,
      children: [
        _ActionTile(
          scheme: scheme,
          icon: Icons.system_update_alt_rounded,
          title: '检查更新',
          subtitle: _updateSubtitle,
          onTap: busy ? () {} : () => unawaited(_checkUpdate()),
        ),
        if (result != null && result.updateAvailable && release != null) ...[
          Divider(
            height: 1,
            indent: 18,
            endIndent: 18,
            color: scheme.outlineVariant.withValues(alpha: 0.35),
          ),
          _ActionTile(
            scheme: scheme,
            icon: controller.hasDownloaded
                ? controller.canAutoApply
                      ? Icons.restart_alt_rounded
                      : Icons.open_in_new_rounded
                : Icons.download_rounded,
            title: _downloadUpdateTitle,
            subtitle: _downloadUpdateSubtitle,
            onTap: busy ? () {} : () => unawaited(_downloadUpdate()),
          ),
        ],
      ],
    );
  }

  String get _updateSubtitle {
    final controller = _updates;
    switch (controller.phase) {
      case AppUpdatePhase.checking:
        return '正在检查服务端版本…';
      case AppUpdatePhase.downloading:
        return '正在下载更新…';
      case AppUpdatePhase.installing:
      case AppUpdatePhase.installerOpened:
        return '正在准备安装…';
      case AppUpdatePhase.error:
      case AppUpdatePhase.idle:
      case AppUpdatePhase.upToDate:
      case AppUpdatePhase.available:
      case AppUpdatePhase.readyToInstall:
        break;
    }
    final error = controller.errorMessage;
    if (error != null && error.isNotEmpty) {
      return error;
    }
    final result = controller.result;
    if (result == null) {
      return '检查服务端发布清单，获取最新版本';
    }
    if (result.updateAvailable && result.release != null) {
      final mandatory = result.mandatory ? '（必须升级）' : '';
      final skipped = controller.isSkipped ? '（已跳过）' : '';
      return '发现新版本 v${result.release!.version}$mandatory$skipped';
    }
    final server = result.serverVersion.isEmpty
        ? ''
        : '，服务端 v${result.serverVersion}';
    return '已是最新版本 v${result.currentVersion}$server';
  }

  String get _downloadUpdateTitle {
    final controller = _updates;
    switch (controller.phase) {
      case AppUpdatePhase.downloading:
        return '正在下载更新…';
      case AppUpdatePhase.installing:
      case AppUpdatePhase.installerOpened:
        return '正在准备安装…';
      default:
        break;
    }
    if (controller.hasDownloaded) {
      if (controller.canAutoApply) {
        return controller.isRestartingFormat ? '安装更新并重启' : '运行安装程序';
      }
      return '打开更新包';
    }
    final release = controller.release;
    return release == null ? '下载更新' : '下载更新 v${release.version}';
  }

  String get _downloadUpdateSubtitle {
    final controller = _updates;
    if (controller.phase == AppUpdatePhase.downloading) {
      final total = controller.totalBytes;
      if (total != null && total > 0) {
        final percent = (controller.receivedBytes * 100 / total)
            .clamp(0, 100)
            .round();
        return '已下载 $percent%';
      }
      final mb = (controller.receivedBytes / 1024 / 1024).toStringAsFixed(1);
      return '已下载 $mb MB';
    }
    final downloaded = controller.downloadedPath;
    if (controller.hasDownloaded && downloaded != null) {
      return p.basename(downloaded);
    }
    final release = controller.release;
    final notes = release?.notes.trim() ?? '';
    if (notes.isNotEmpty) {
      return notes;
    }
    if (release != null && release.size > 0) {
      final mb = (release.size / 1024 / 1024).toStringAsFixed(1);
      return '约 $mb MB，下载后自动校验 SHA-256';
    }
    return '下载后自动校验 SHA-256';
  }

  Future<void> _checkUpdate() async {
    await _updates.check();
  }

  Future<void> _downloadUpdate() async {
    final controller = _updates;
    if (controller.phase == AppUpdatePhase.readyToInstall) {
      await _installDownloadedUpdate();
      return;
    }
    final file = await controller.downloadUpdate();
    if (!mounted) {
      return;
    }
    final error = controller.errorMessage;
    if (file == null) {
      if (error != null && error.isNotEmpty) {
        context.showAppError(error);
      }
      return;
    }
    context.showAppMessage('更新包已下载并校验通过');
    if (controller.canAutoApply) {
      await _installDownloadedUpdate();
    }
  }

  Future<void> _installDownloadedUpdate() async {
    final controller = _updates;
    final release = controller.release;
    if (release == null || controller.phase == AppUpdatePhase.installing) {
      return;
    }
    final restarting = controller.isRestartingFormat;
    final confirmed = await showAppConfirm(
      context,
      title: '安装更新 v${release.version}',
      message: restarting
          ? '将用已下载并校验通过的更新包覆盖当前安装目录，并重启 LGroup。正在编辑的内容请先保存。'
          : '将打开系统安装程序，完成安装后请重启 LGroup。',
      actionLabel: restarting ? '安装并重启' : '运行安装程序',
    );
    if (!confirmed || !mounted) {
      return;
    }
    final result = await controller.installDownloaded();
    if (!mounted) {
      return;
    }
    final error = controller.errorMessage;
    if (result == null && error != null && error.isNotEmpty) {
      context.showAppError(error);
    }
  }
}

class _SettingsNavItem extends StatelessWidget {
  const _SettingsNavItem({
    required this.section,
    required this.selected,
    required this.onTap,
  });

  final SettingsSection section;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final foreground = selected ? scheme.primary : scheme.onSurfaceVariant;
    return Padding(
      padding: const EdgeInsets.only(bottom: 2),
      child: Material(
        color: selected
            ? scheme.primaryContainer.withValues(alpha: 0.28)
            : Colors.transparent,
        borderRadius: BorderRadius.circular(8),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
            child: Row(
              children: [
                Icon(section.icon, size: 18, color: foreground),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    section.label,
                    style: TextStyle(
                      fontSize: AppTextSizes.bodyLarge,
                      fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                      color: foreground,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _SettingsCard extends StatelessWidget {
  const _SettingsCard({required this.scheme, required this.children});

  final ColorScheme scheme;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: scheme.surfaceContainerLow,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppRadii.lg),
        side: BorderSide(color: scheme.outlineVariant.withValues(alpha: 0.4)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (var index = 0; index < children.length; index++) ...[
            if (index > 0)
              Divider(
                height: 1,
                color: scheme.outlineVariant.withValues(alpha: 0.3),
              ),
            children[index],
          ],
        ],
      ),
    );
  }
}

class _SettingTitle extends StatelessWidget {
  const _SettingTitle({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.scheme,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final ColorScheme scheme;

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(icon, size: 20, color: scheme.primary),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: TextStyle(
                  fontSize: AppTextSizes.bodyLarge,
                  fontWeight: FontWeight.w600,
                  color: scheme.onSurface,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                subtitle,
                style: TextStyle(
                  fontSize: AppTextSizes.small,
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _ActionTile extends StatelessWidget {
  const _ActionTile({
    required this.scheme,
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.onTap,
  });

  final ColorScheme scheme;
  final IconData icon;
  final String title;
  final String subtitle;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return ListTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: 18, vertical: 4),
      leading: Icon(icon, size: 20, color: scheme.primary),
      title: Text(title),
      subtitle: Text(
        subtitle,
        style: TextStyle(
          fontSize: AppTextSizes.small,
          color: scheme.onSurfaceVariant,
        ),
      ),
      trailing: Icon(
        Icons.chevron_right_rounded,
        size: 20,
        color: scheme.onSurfaceVariant,
      ),
      onTap: onTap,
    );
  }
}

class _AboutInfoRow extends StatelessWidget {
  const _AboutInfoRow({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
      child: Row(
        children: [
          Text(
            label,
            style: TextStyle(
              fontSize: AppTextSizes.body,
              color: scheme.onSurfaceVariant,
            ),
          ),
          const Spacer(),
          SelectableText(
            value,
            style: TextStyle(
              fontSize: AppTextSizes.body,
              fontWeight: FontWeight.w600,
              color: scheme.onSurface,
            ),
          ),
        ],
      ),
    );
  }
}

class _InfoBanner extends StatelessWidget {
  const _InfoBanner({
    required this.scheme,
    required this.icon,
    required this.text,
    this.trailing,
  });

  final ColorScheme scheme;
  final IconData icon;
  final String text;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHigh.withValues(alpha: 0.5),
        borderRadius: BorderRadius.circular(AppRadii.md),
        border: Border.all(
          color: scheme.outlineVariant.withValues(alpha: 0.35),
        ),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 18, color: scheme.onSurfaceVariant),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              text,
              style: TextStyle(
                fontSize: AppTextSizes.small,
                height: 1.55,
                color: scheme.onSurfaceVariant,
              ),
            ),
          ),
          if (trailing != null) ...[const SizedBox(width: 8), trailing!],
        ],
      ),
    );
  }
}

class _EmptySection extends StatelessWidget {
  const _EmptySection({required this.scheme, required this.text});

  final ColorScheme scheme;
  final String text;

  @override
  Widget build(BuildContext context) {
    return Text(
      text,
      style: TextStyle(
        fontSize: AppTextSizes.body,
        color: scheme.onSurfaceVariant.withValues(alpha: 0.7),
      ),
    );
  }
}
