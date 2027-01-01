import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:lgroup_reminder_core/lgroup_reminder_core.dart'
    show moduleDataRoot, readAccountId;
import 'package:lgroup_app_kit/core/app_confirm.dart';
import 'package:lgroup_app_kit/core/app_feedback.dart';
import 'package:lgroup_app_kit/core/app_logger.dart';
import 'package:lgroup_app_kit/composition/app_scope.dart';
import 'package:lgroup_app_kit/core/theme.dart';
import 'package:lgroup_app_kit/core/unsaved_changes_guard.dart';
import 'package:lgroup_app_kit/core/vault_key_guard.dart';
import 'package:lgroup_app_kit/core/vault_state.dart';
import 'package:lgroup_app_kit/data/app_config.dart';
import 'package:lgroup_app_kit/data/app_database.dart';
import 'package:lgroup_app_kit/data/app_paths.dart';
import 'package:lgroup_app_kit/data/diary_format_migration.dart';
import 'package:lgroup_app_kit/data/diary_meta_database.dart';
import 'package:lgroup_app_kit/data/diary_page_index_repository.dart';
import 'package:lgroup_app_kit/data/diary_pages_migration.dart';
import 'package:lgroup_app_kit/data/diary_repository.dart';
import 'package:lgroup_app_kit/data/diary_tag_repository.dart';
import 'package:lgroup_app_kit/data/password_repository.dart';
import 'package:lgroup_app_kit/models/password_entry.dart';
import 'package:lgroup_app_kit/data/project_repository.dart';
import 'package:lgroup_app_kit/data/workspace_database.dart';
import 'package:lgroup_app_kit/modules/dashboard/application/attention_delivery.dart';
import 'package:lgroup_app_kit/modules/dashboard/application/attention_rule_service.dart';
import 'package:lgroup_app_kit/modules/dashboard/application/dashboard_service.dart';
import 'package:lgroup_app_kit/modules/dashboard/application/reminder_service.dart';
import 'package:lgroup_app_kit/services/hub/hub_startup_policy.dart';
import 'package:lgroup_app_kit/services/module_sync/module_sync_service.dart';
import 'package:lgroup_app_kit/services/reminder_core_migration.dart';
import 'package:lgroup_app_kit/models/chat_models.dart' show ChatPrimaryState;

import 'screens/data_security_dialog.dart';
import 'screens/home_shell.dart';
import 'screens/primary_standby_banner.dart';
import 'screens/vault_unlock_dialog.dart';

import 'package:lgroup_app_kit/services/chat/account_controller.dart';
import 'package:lgroup_ctl_core/lgroup_ctl_core.dart'
    show CtlErrorCodes, CtlException;
import 'package:lgroup_app_kit/services/ctl/app_screenshot_service.dart';
import 'package:lgroup_app_kit/services/ctl/data_ctl_commands.dart';
import 'package:lgroup_app_kit/services/ctl/primary_ctl_service.dart';
import 'package:lgroup_app_kit/services/ctl/vault_ctl_commands.dart';
import 'package:lgroup_app_kit/services/vault/vault_ctl_grant_store.dart';
import 'package:lgroup_app_kit/services/chat/chat_service.dart';
import 'package:lgroup_app_kit/services/network/network_channel_supervisor.dart';
import 'package:lgroup_app_kit/services/audio_playback_service.dart';
import 'package:lgroup_app_kit/services/library_service.dart';
import 'package:lgroup_app_kit/services/apps/app_catalog_store.dart';
import 'package:lgroup_app_kit/services/apps/app_invocation_service.dart';
import 'package:lgroup_app_kit/services/apps/app_manager_service.dart';
import 'package:lgroup_app_kit/services/backup/auto_backup_scheduler.dart';
import 'package:lgroup_app_kit/services/calendar/workday_calendar_service.dart';
import 'package:lgroup_app_kit/models/backup_models.dart';
import 'package:lgroup_app_kit/services/backup/backup_provider_config.dart';
import 'package:lgroup_app_kit/services/backup/backup_service.dart';
import 'package:lgroup_app_kit/services/tray_service.dart';
import 'package:lgroup_app_kit/services/update/app_update_controller.dart';
import 'package:lgroup_app_kit/services/plugins/bookmark_service.dart';
import 'package:lgroup_plugin_engine/lgroup_plugin_engine.dart';
import 'package:lgroup_app_kit/services/vault/vault_cli_service.dart';
import 'package:lgroup_app_kit/services/vault/vault_plugin_keys.dart';
import 'package:lgroup_app_kit/services/vault/vault_credential_scope.dart';
import 'package:lgroup_app_kit/services/vault/vault_folder_service.dart';
import 'package:lgroup_app_kit/services/vault_session.dart';
import 'package:lgroup_app_kit/widgets/app_update_ui.dart';
import 'package:lgroup_app_kit/widgets/primary_mode_host.dart';

ThemeMode _themeModeFromKey(String? key) {
  return switch (key) {
    'light' => ThemeMode.light,
    'dark' => ThemeMode.dark,
    _ => ThemeMode.system,
  };
}

String _themeModeKey(ThemeMode mode) {
  return switch (mode) {
    ThemeMode.light => 'light',
    ThemeMode.dark => 'dark',
    ThemeMode.system => 'system',
  };
}

class LGroupApp extends StatefulWidget {
  const LGroupApp({
    super.key,
    required this.paths,
    this.reminders,
    this.autoBackup,
    this.initialFiles,
    this.appManager,
    this.appInvocation,
    this.attentionRules,
    this.attentionDelivery,
    this.chatServiceProvider,
    this.networkSupervisorProvider,
    this.hubEnabled = false,
    this.primaryState,
    this.onRespondPrimaryFollow,
    this.satelliteConsoleBuilder,
    this.onRuntimeDataDirectoryChanged,
    this.onAppCatalogChanged,
    this.updateController,
    this.autoCheckUpdates = true,
  });

  final AppPaths paths;
  final ReminderService? reminders;

  /// 组合根注入的共享应用管理器；未注入时按数据目录自建。
  final AppManagerService? appManager;

  /// 组合根注入的共享应用调用服务；未注入时按管理器自建。
  final AppInvocationService? appInvocation;

  /// 定时备份调度器；解锁后把备份服务临时交给它，锁定时立即收回。
  final AutoBackupScheduler? autoBackup;

  /// 启动时命令行带进来的文件，启动后直接在标签页里打开。
  final List<String>? initialFiles;

  /// 条件提醒规则与投递队列；由组合根在 runApp 之前装配完成。
  final AttentionRuleService? attentionRules;
  final AttentionDelivery? attentionDelivery;

  /// 组合根持有的主终端合并云端连接（聊天 + 执行共用一条 socket）。
  ///
  /// 不注入时首页退回自己创建旧的两条连接模式，测试与独立宿主可省略。
  final ChatService? Function()? chatServiceProvider;

  /// 组合根持有的内置网络通道统一监督器；为空时终端页不显示网络通道卡片。
  final NetworkChannelSupervisor? Function()? networkSupervisorProvider;

  /// 主终端中心化开关（`hub.enabled`）：开启后聊天页接主终端 Hub daemon。
  final bool hubEnabled;

  /// 主终端类别与桌面分身模式状态（来自服务端 `primary.state`）。
  ///
  /// 未注入时保持普通主终端界面（旧测试与独立宿主可省略）。
  final ValueListenable<ChatPrimaryState>? primaryState;

  /// 回应服务端「是否进入分身模式」确认。
  final ValueChanged<bool>? onRespondPrimaryFollow;

  /// 处于分身模式时替换主页面的独立控制台。
  final WidgetBuilder? satelliteConsoleBuilder;

  /// 数据目录切换成功后重绑组合根里按目录构造的长生命周期服务。
  ///
  /// 不注入时保持旧行为（只切换界面层），测试与分身宿主可以省略。
  final Future<void> Function(AppPaths paths)? onRuntimeDataDirectoryChanged;

  /// 应用目录 / 账号订阅清单变化后回调，供组合根重新上报设备档案里的
  /// `app.invoke` 子动作（主终端启动时目录还没加载完，不刷新就会一直缺应用）。
  final VoidCallback? onAppCatalogChanged;

  /// 可选的更新控制器（测试注入用）；不注入时由应用按数据目录创建。
  final AppUpdateController? updateController;

  /// 启动后是否自动静默检查更新（桌面主终端默认开启，测试宿主可关闭）。
  final bool autoCheckUpdates;

  @override
  State<LGroupApp> createState() => _LGroupAppState();
}

class _LGroupAppState extends State<LGroupApp> {
  /// 复用 core 里的全局句柄：后台服务弹确认框时也需要同一棵导航器。
  final GlobalKey<NavigatorState> _navigatorKey = appNavigatorKey;

  late AppPaths _paths = widget.paths;
  late final AutoBackupScheduler _autoBackup =
      widget.autoBackup ?? AutoBackupScheduler.instance;
  late DiaryRepository _diaryRepository = DiaryRepository(
    _paths.diaryDirectory,
  );
  late ProjectRepository _projectRepository = ProjectRepository(
    _paths.dataDirectory,
  );
  late AppManagerService _appManager =
      widget.appManager ?? AppManagerService(_paths.dataDirectory);
  late AppInvocationService _appInvocation =
      widget.appInvocation ??
      AppInvocationService(
        _appManager,
        catalogProvider: () => _appCatalog.subscribedApps,
      );

  /// 当前已应用到模块存储的账号 id（null = 未登录）；用于识别登录/登出/切号。
  String? _accountScopeId;

  /// 账号级模块配置同步（提醒 / 条件规则 / 大盘面板配置）；按当前数据目录与账号懒创建。
  ModuleSyncService? _moduleSync;

  /// 应用目录变化后的重新上报防抖：一次加载会连续通知多次，合并成一次重连。
  Timer? _appCatalogRefreshDebounce;

  /// 本地改动后的防抖：规则评估 / 提醒刷新会频繁通知，等安静下来再推。
  Timer? _moduleSyncDebounce;

  /// 应用级账号状态：登录、本机终端、设备列表。数据目录切换时整体重建。
  late AccountController _account = AccountController(
    dataDirectory: _paths.dataDirectory,
  );

  /// 应用目录：快照、服务端定义与账号订阅的共享入口（应用页网格与机器人共用）。
  late AppCatalogStore _appCatalog = AppCatalogStore(
    dataDirectory: _paths.dataDirectory,
    account: _account,
  );

  /// 应用更新：启动静默检查、全局升级提示与设置页共用同一份状态。
  late final bool _ownsUpdateController = widget.updateController == null;
  late final AppUpdateController _updates =
      widget.updateController ??
      AppUpdateController(
        dataDirectory: _paths.dataDirectory,
        onQuit: _quitForUpdate,
      );

  VaultSession? _session;
  Future<bool>? _pendingUnlock;
  int _homeKey = 0;
  ThemeMode _themeMode = ThemeMode.system;

  bool get _isUnlocked => _session != null;

  ChatPrimaryState _primaryState = ChatPrimaryState.none;
  bool _followDialogOpen = false;
  bool _enteringSatellite = false;

  /// 桌面主终端在移动主终端在线时进入待机状态：主界面上方显示提示条，
  /// 允许手动进入分身模式（拒绝过弹窗后还能从这里改主意）。
  bool get _showStandbyBanner =>
      _primaryState.isDesktopPrimary &&
      _primaryState.mobileOnline &&
      !_primaryState.isSatelliteMode;

  @override
  void initState() {
    super.initState();
    _primaryState = widget.primaryState?.value ?? ChatPrimaryState.none;
    widget.primaryState?.addListener(_handlePrimaryStateChanged);
    unawaited(_updates.load());
    if (widget.autoCheckUpdates && !_primaryState.isSatelliteMode) {
      _updates.startAutoCheck();
    }
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => _maybePromptFollowMode(),
    );
    if (_primaryState.isSatelliteMode) {
      _prepareSatelliteMode();
    }
    unawaited(_loadThemeMode());
    // 启动就读一次会话与终端凭据：全局登录状态在首帧之后即可用。
    _accountScopeId = readAccountId(_paths.dataDirectory);
    _account.addListener(_handleAccountChanged);
    widget.reminders?.addListener(_onModuleDataChanged);
    widget.attentionRules?.addListener(_onModuleDataChanged);
    // 大盘顶部面板选择落盘后同样只推本地变更；服务内部只在写盘时回调，
    // 不会把刷新指标引起的 notifyListeners 当成配置变更。
    DashboardService.instance.onHomePanelsChanged = _onModuleDataChanged;
    _moduleSyncService.start();
    AppCatalogRegistry.current = _appCatalog;
    _appCatalog.addListener(_handleAppCatalogChanged);
    // 账号与应用目录属于可选云端基础设施：异步加载、失败只记内部日志，
    // 不参与 Hub 在线 / Task 门禁，也不阻塞主终端 Hub 启动。
    unawaited(_account.load());
    unawaited(_appCatalog.load());
    final ctl = PrimaryCtlService.instance;
    ctl.setPreconditions(
      vaultUnlocked: () => _isUnlocked,
      accountLoggedIn: () => _account.signedIn,
    );
    if (!ctl.registry.contains('diary.list')) {
      try {
        ctl.registry.registerAll(
          buildDiaryCtlCommands(() => _diaryRepository, _ctlDiaryMeta),
        );
      } on Object catch (error, stackTrace) {
        AppLogger.instance.warn(
          'Ctl',
          '注册日记 CLI 命令失败',
          error: error,
          stackTrace: stackTrace,
        );
      }
    }
    ctl.registry.setVaultGrantValidator((token, {required requireWrite}) async {
      if (!_account.signedIn) {
        throw const CtlException(
          CtlErrorCodes.accountRequired,
          '尚未登录账号：敏感 CLI 需要登录后由用户在「授权管理」授权',
        );
      }
      if (!_isUnlocked) {
        throw const CtlException(CtlErrorCodes.vaultLocked, '保险箱尚未解锁');
      }
      final store = VaultCtlGrantStore.instance;
      await store.ensure(_paths.dataDirectory);
      store.validateToken(token, requireWrite: requireWrite);
    });
    if (!ctl.registry.contains('vault.folders.list')) {
      try {
        ctl.registry.registerAll(
          buildVaultCtlCommands(
            VaultCtlSources(folders: () => _session?.vaultFolderService),
          ),
        );
      } on Object catch (error, stackTrace) {
        AppLogger.instance.warn(
          'Ctl',
          '注册保险箱 CLI 命令失败',
          error: error,
          stackTrace: stackTrace,
        );
      }
    }
  }

  DiaryMetaDatabase? _ctlDiaryMetaCache;
  String? _ctlDiaryMetaPath;

  DiaryMetaDatabase _ctlDiaryMeta() {
    final directory = _paths.diaryDirectory;
    if (_ctlDiaryMetaCache == null || _ctlDiaryMetaPath != directory.path) {
      _ctlDiaryMetaCache = DiaryMetaDatabase(directory);
      _ctlDiaryMetaPath = directory.path;
    }
    return _ctlDiaryMetaCache!;
  }

  @override
  void didUpdateWidget(covariant LGroupApp oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.primaryState != widget.primaryState) {
      oldWidget.primaryState?.removeListener(_handlePrimaryStateChanged);
      widget.primaryState?.addListener(_handlePrimaryStateChanged);
      _primaryState = widget.primaryState?.value ?? ChatPrimaryState.none;
      _maybePromptFollowMode();
    }
  }

  /// 更新安装前退出当前进程：先走托盘退出链路刷盘、销毁窗口，再兜底 exit。
  Future<void> _quitForUpdate() async {
    try {
      await TrayService.instance.exitApp();
    } catch (error, stackTrace) {
      AppLogger.instance.warn(
        'Update',
        '更新前优雅退出失败，直接结束进程',
        error: error,
        stackTrace: stackTrace,
      );
    }
    exit(0);
  }

  @override
  void dispose() {
    if (_ownsUpdateController) {
      _updates.dispose();
    }
    unawaited(NativePluginSupervisor.instance.stopAll(reason: '应用退出'));
    widget.primaryState?.removeListener(_handlePrimaryStateChanged);
    _moduleSyncDebounce?.cancel();
    _moduleSync?.dispose();
    _moduleSync = null;
    widget.reminders?.removeListener(_onModuleDataChanged);
    widget.attentionRules?.removeListener(_onModuleDataChanged);
    if (DashboardService.instance.onHomePanelsChanged == _onModuleDataChanged) {
      DashboardService.instance.onHomePanelsChanged = null;
    }
    _account.removeListener(_handleAccountChanged);
    _account.dispose();
    _appCatalogRefreshDebounce?.cancel();
    _appCatalog.removeListener(_handleAppCatalogChanged);
    _appCatalog.dispose();
    final session = _session;
    if (session != null) {
      unawaited(VaultCliService.instance.detach());
      VaultPluginKeyConfirmScope.clear();
      unawaited(session.dispose());
    }
    super.dispose();
  }

  void _handlePrimaryStateChanged() {
    if (!mounted) {
      return;
    }
    final next = widget.primaryState?.value ?? ChatPrimaryState.none;
    final modeChanged =
        next.isSatelliteMode != _primaryState.isSatelliteMode ||
        next.mode != _primaryState.mode;
    setState(() {
      _primaryState = next;
      _enteringSatellite = false;
    });
    if (modeChanged) {
      AppLogger.instance.info(
        'Primary',
        '桌面主终端模式切换为：${next.isSatelliteMode ? '分身模式' : '主终端模式'}',
      );
      if (next.isSatelliteMode) {
        _prepareSatelliteMode();
      }
    }
    _maybePromptFollowMode();
  }

  /// 进入分身模式前保存当前编辑并收起主终端上的临时弹窗。
  ///
  /// 主界面不会被销毁（见 [PrimaryModeHost]），所以即使保存失败内容也仍留在
  /// 原界面里；这里主动刷一次盘是为了让后台任务与重启后看到最新内容。
  void _prepareSatelliteMode() {
    unawaited(
      UnsavedChangesGuard.flushAll().then((saved) {
        if (!saved) {
          AppLogger.instance.warn('Primary', '进入分身模式前保存全部编辑失败，未保存内容仍保留在挂起的主界面');
        }
      }),
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) {
        return;
      }
      // 键盘焦点留在挂起的页面上会继续响应快捷键；弹窗也可能还盖在控制台上。
      FocusManager.instance.primaryFocus?.unfocus();
      _navigatorKey.currentState?.popUntil((route) => route.isFirst);
    });
  }

  void _maybePromptFollowMode() {
    if (_followDialogOpen || !_primaryState.wantsFollowPrompt) {
      return;
    }
    unawaited(_promptFollowMode());
  }

  /// 移动主终端上线后询问是否进入分身模式；关闭弹窗按「暂不」处理并回报服务端。
  Future<void> _promptFollowMode() async {
    if (_followDialogOpen) {
      return;
    }
    final context = _navigatorKey.currentState?.overlay?.context;
    if (context == null || !context.mounted) {
      return;
    }
    _followDialogOpen = true;
    var accepted = false;
    try {
      accepted = await showAppConfirm(
        context,
        title: '移动主终端已上线',
        message:
            '鸿蒙主终端已上线并接管控制权。\n\n'
            '进入分身模式后，本机作为分身设备接受它的指令（保留主终端实例、不占分身实例）；'
            '移动主终端离线后自动恢复主终端模式。',
        actionLabel: '进入分身模式',
        cancelLabel: '暂不',
      );
    } finally {
      _followDialogOpen = false;
    }
    if (!mounted) {
      return;
    }
    widget.onRespondPrimaryFollow?.call(accepted);
  }

  /// 待机提示条上的手动入口：回应服务端接受进入分身模式。
  void _enterSatelliteMode() {
    if (_enteringSatellite ||
        _followDialogOpen ||
        _primaryState.isSatelliteMode) {
      return;
    }
    setState(() => _enteringSatellite = true);
    widget.onRespondPrimaryFollow?.call(true);
    // 服务端拒绝或连接异常时不让按钮一直卡在「切换中…」。
    Future<void>.delayed(const Duration(seconds: 4), () {
      if (mounted && _enteringSatellite) {
        setState(() => _enteringSatellite = false);
      }
    });
  }

  Future<void> _loadThemeMode() async {
    final key = await AppConfig.instance.readThemeMode();
    if (!mounted) {
      return;
    }
    setState(() => _themeMode = _themeModeFromKey(key));
  }

  Future<void> _setThemeMode(ThemeMode mode) async {
    if (mode == _themeMode) {
      return;
    }
    setState(() => _themeMode = mode);
    await AppConfig.instance.writeThemeMode(_themeModeKey(mode));
  }

  /// 数据目录变了：账号会话与终端凭据都跟着目录走，必须重建控制器。
  void _rebindAccount() {
    _moduleSyncDebounce?.cancel();
    _moduleSync?.dispose();
    _moduleSync = null;
    _account.removeListener(_handleAccountChanged);
    _account.dispose();
    _appCatalogRefreshDebounce?.cancel();
    _appCatalog.removeListener(_handleAppCatalogChanged);
    _appCatalog.dispose();
    _account = AccountController(dataDirectory: _paths.dataDirectory);
    _appCatalog = AppCatalogStore(
      dataDirectory: _paths.dataDirectory,
      account: _account,
    );
    AppCatalogRegistry.current = _appCatalog;
    _appCatalog.addListener(_handleAppCatalogChanged);
    _appInvocation = AppInvocationService(
      _appManager,
      catalogProvider: () => _appCatalog.subscribedApps,
    );
    _accountScopeId = readAccountId(_paths.dataDirectory);
    _account.addListener(_handleAccountChanged);
    unawaited(_account.load());
    unawaited(_appCatalog.load());
  }

  /// 应用目录 / 订阅清单变化：防抖后通知组合根重新上报设备档案。
  ///
  /// Hub 模式不再向旧云端 Room 上报设备档案（应用目录 / 账号订阅仍作为可选
  /// 基础设施独立加载，失败不影响 Hub）。
  void _handleAppCatalogChanged() {
    final policy = HubStartupPolicy(hubEnabled: widget.hubEnabled);
    if (!policy.startRemoteBotAgent) {
      return;
    }
    _appCatalogRefreshDebounce?.cancel();
    _appCatalogRefreshDebounce = Timer(const Duration(milliseconds: 600), () {
      widget.onAppCatalogChanged?.call();
    });
  }

  /// 账号变了：提醒与条件规则按账号目录重新打开，切账号不串数据。
  void _handleAccountChanged() {
    final previous = _accountScopeId;
    final next = _account.user?.id;
    if (next == previous) {
      return;
    }
    _accountScopeId = next;
    unawaited(_handleAccountScopeTransition(previous: previous, next: next));
  }

  Future<void> _handleAccountScopeTransition({
    String? previous,
    String? next,
  }) async {
    // 未登录 → 登录：问一次是否把本机提醒并入这个账号（每个账号只问一次）。
    if (next != null && previous == null) {
      await _maybeOfferMergeLocalReminders(next);
    }
    await _applyAccountModuleScope();
  }

  Future<void> _maybeOfferMergeLocalReminders(String accountId) async {
    final dataDirectory = _paths.dataDirectory;
    if (await localMergeDecided(dataDirectory, accountId)) {
      return;
    }
    final count = await localReminderCount(dataDirectory);
    if (count == 0 || !mounted) {
      return;
    }
    final merge = await showAppConfirm(
      context,
      title: '把本机提醒并入当前账号？',
      message:
          '未登录期间本机有 $count 条提醒。并入后保存在账号目录里，换设备登录同一账号还能看到；不并入则原样留在本机，未登录时仍可见。',
      actionLabel: '并入账号',
      cancelLabel: '留在本机',
    );
    if (merge) {
      final merged = await mergeLocalRemindersIntoAccount(
        dataDirectory: dataDirectory,
        accountId: accountId,
        deviceId: _account.device?.deviceId,
      );
      if (merged > 0) {
        showGlobalAppMessage('已把 $merged 条本机提醒并入账号');
      }
    }
    await markLocalMergeDecided(dataDirectory, accountId);
  }

  Future<void> _applyAccountModuleScope() async {
    await widget.reminders?.rebindStorage();
    final delivery = widget.attentionDelivery;
    delivery?.clear();
    final rules = widget.attentionRules;
    if (rules != null) {
      await rules.updateDirectory(moduleDataRoot(_paths.dataDirectory));
      delivery?.restore(rules.pendingEvents);
    }
    // 顶部面板选择是账号级配置：切号后跟着当前账号的模块目录重新加载。
    await DashboardService.instance.updateDirectory(
      moduleDataRoot(_paths.dataDirectory),
    );
    await WorkdayCalendarService.instance.configure(_paths.dataDirectory);
    // 登录 / 切账号后立刻同步一轮账号级模块配置；未登录或离线会静默跳过。
    unawaited(_moduleSyncService.syncNow());
  }

  /// 懒创建模块同步服务；绑定当前数据目录与账号控制器（闭包读取，切号后仍有效）。
  ModuleSyncService get _moduleSyncService => _moduleSync ??= ModuleSyncService(
    dataDirectory: _paths.dataDirectory,
    authProvider: _moduleSyncAuth,
    reminders: widget.reminders,
    rules: widget.attentionRules,
    dashboard: DashboardService.instance,
  );

  Future<ModuleSyncAuth?> _moduleSyncAuth() async {
    final controller = _account;
    final session = controller.session;
    if (session == null) {
      return null;
    }
    final deviceId = controller.device?.deviceId.trim() ?? '';
    if (deviceId.isEmpty) {
      return null;
    }
    final access = await controller.service.ensureAccess();
    if (access == null || access.trim().isEmpty) {
      return null;
    }
    return ModuleSyncAuth(
      serverUrl: controller.serverUrl,
      accessToken: access,
      accountId: session.user.id,
      deviceId: deviceId,
    );
  }

  /// 信息页手动拉取：只拉提醒模块（最小集合），未登录直接返回 false。
  Future<bool> _pullRemindersNow() async {
    if (!_account.signedIn) {
      return false;
    }
    await _moduleSyncService.pullRemindersNow();
    return true;
  }

  /// 本地提醒 / 条件规则 / 大盘面板配置有变化：防抖后只推本地变更（不额外拉取）。
  void _onModuleDataChanged() {
    if (!_account.signedIn || !mounted) {
      return;
    }
    _moduleSyncDebounce?.cancel();
    _moduleSyncDebounce = Timer(const Duration(seconds: 2), () {
      if (!mounted) {
        return;
      }
      unawaited(_moduleSyncService.syncNow(pull: false));
    });
  }

  /// 按配置启动本机 CLI 只读服务；失败只记日志，不影响保险箱解锁。
  Future<void> _startVaultCli() async {
    final error = await VaultCliService.instance.attach(
      dataDirectory: _paths.dataDirectory,
    );
    if (error != null) {
      AppLogger.instance.warn('VaultCli', error);
    }
  }

  /// 身份依据签名时的宿主确认；界面没就绪时一律按拒绝处理。
  Future<bool> _confirmPluginKeySign(VaultPluginKey key, String challenge) {
    final target = key.target.isEmpty ? '未填写目标' : key.target;
    final preview = challenge.length > 64
        ? '${challenge.substring(0, 64)}…'
        : challenge;
    return showGlobalAppConfirm(
      title: key.isApp ? '本机应用请求签名' : '网站请求签名',
      message:
          '「${key.label}」（$target）请求用身份依据签名。\n'
          '挑战串：$preview\n'
          '确认是本人操作再点「签名」：对方只会拿到签名，拿不到私钥或密码。',
      actionLabel: '签名',
    );
  }

  /// 第一次进入保险箱、备份或回收站时弹出主密码输入框。
  Future<bool> _requestUnlock() {
    if (_isUnlocked) {
      return Future.value(true);
    }
    final pending = _pendingUnlock;
    if (pending != null) {
      return pending;
    }

    final request = _showUnlockDialog();
    _pendingUnlock = request;
    return request.whenComplete(() {
      if (identical(_pendingUnlock, request)) {
        _pendingUnlock = null;
      }
    });
  }

  Future<bool> _showUnlockDialog() async {
    final state = await AppDatabase.inspectFile(_paths);
    if (!mounted) {
      return false;
    }
    final context = _navigatorKey.currentContext;
    if (context == null || !context.mounted) {
      return false;
    }
    final result = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => VaultUnlockDialog(
        setup: state != DatabaseFileState.encrypted,
        onSubmit: _unlockWithPassword,
        onRestoreRequested: () => unawaited(_openDataSecurityDialog()),
      ),
    );
    return result == true && mounted && _isUnlocked;
  }

  Future<void> _openDataSecurityDialog() {
    final context = _navigatorKey.currentContext;
    if (context == null || !context.mounted) {
      return Future.value();
    }
    return showDialog<void>(
      context: context,
      builder: (_) => DataSecurityDialog(
        paths: _paths,
        unlocked: _isUnlocked,
        vaultFolderService: _session?.vaultFolderService,
        onDataDirectoryChanged: _handleDataDirectoryChanged,
        onPrepareDirectorySwitch: _prepareDirectorySwitch,
        onDirectorySwitchCancelled: _resumeAfterDirectorySwitchCancelled,
        onPrepareRestore: _prepareRestore,
        onRestoreCancelled: () async {
          await widget.reminders?.resume();
        },
        onRestored: _handleRestored,
        onLock: () => unawaited(_lockVault()),
      ),
    );
  }

  /// 返回 null 表示解锁成功，否则返回错误信息。
  Future<String?> _unlockWithPassword(String password) async {
    Database? openedDatabase;
    var authenticated = false;
    try {
      final state = await AppDatabase.inspectFile(_paths);
      final database = await AppDatabase.open(
        _paths,
        password: password,
        migratePlaintext: state == DatabaseFileState.plaintext,
      );
      openedDatabase = database;
      await database.rawQuery('SELECT count(*) FROM sqlite_master');
      authenticated = true;
      await _diaryRepository.migrateFromDatabase(database);
      // 一次性把旧日记写法改写成规范格式，随后再搬进 `<date>/<date>.md`。
      // 运行时只认规范格式，旧写法不再做兼容解析。
      final diaryMeta = DiaryMetaDatabase(_paths.diaryDirectory);
      try {
        await DiaryFormatMigration(
          repository: _diaryRepository,
          metaDatabase: diaryMeta,
        ).run();
      } catch (error, stackTrace) {
        // 迁移失败不阻塞解锁：文件保持原样，下次启动继续。
        AppLogger.instance.error(
          'Diary',
          '日记格式迁移失败，已跳过',
          error: error,
          stackTrace: stackTrace,
        );
      } finally {
        await diaryMeta.close();
      }
      // 页模型迁移依赖规范化后的目录布局；把它放在解锁链路里，保证 CLI /
      // 机器人第一次读日记前也看到「一页一碎片」的新格式。
      final pagesMeta = DiaryMetaDatabase(_paths.diaryDirectory);
      try {
        await DiaryPagesMigration(
          repository: _diaryRepository,
          pageIndex: DiaryPageIndexRepository(pagesMeta),
          tagRepository: DiaryTagRepository(pagesMeta),
          metaDatabase: pagesMeta,
        ).run();
      } catch (error, stackTrace) {
        AppLogger.instance.error(
          'Diary',
          '页模型迁移失败，已跳过',
          error: error,
          stackTrace: stackTrace,
        );
      } finally {
        await pagesMeta.close();
      }
      final passwordRepository = PasswordRepository(database);
      VaultCredentialScope.instance.attach(
        passwordRepository,
        database: database,
      );
      VaultPluginKeyConfirmScope.register(_confirmPluginKeySign);
      final builtInConfig = await BackupProviderConfig.loadBundled();
      // 托管文件夹先建好，作为备份的前置刷盘钩子：备份扫描的是密文，
      // 工作目录里还没提交的改动必须先落盘，否则会漏一版。
      final vaultFolderService = VaultFolderService(
        paths: _paths,
        masterPassword: password,
      );
      final backupService = BackupService(
        dataDirectory: _paths.dataDirectory,
        masterPassword: password,
        database: database,
        builtInConfig: builtInConfig,
        beforeSync: vaultFolderService.flushAll,
      );
      try {
        await backupService.initialize();
      } catch (_) {
        backupService.dispose();
        vaultFolderService.dispose();
        rethrow;
      }

      try {
        // 只加载文件夹凭据元数据；明文由用户在保险箱页逐个手动触发。
        await vaultFolderService.loadFolders();
      } catch (error, stackTrace) {
        AppLogger.instance.error(
          'VaultFolder',
          '加载托管文件夹失败，继续解锁其他功能',
          error: error,
          stackTrace: stackTrace,
        );
      }

      try {
        await adoptOrphanVaultFolders(passwordRepository, vaultFolderService);
      } catch (error, stackTrace) {
        AppLogger.instance.warn(
          'VaultFolder',
          '收编未挂载文件夹凭据失败，继续解锁其他功能',
          error: error,
          stackTrace: stackTrace,
        );
      }

      final session = VaultSession(
        database: database,
        passwordRepository: passwordRepository,
        backupService: backupService,
        masterPassword: password,
        vaultFolderService: vaultFolderService,
      );
      openedDatabase = null;

      if (!mounted) {
        await session.dispose();
        return '应用已关闭';
      }
      setState(() => _session = session);
      VaultKeyGuard.unlock(password);
      // 先交备份服务再翻解锁指标：指标触发器同步补跑当天备份时服务已就绪。
      _autoBackup.attach(backupService);
      VaultState.instance.setUnlocked(true);
      // 解锁后才能解密配置里的 LLM Key：立即刷新一次，顶部的 LLM 灯与
      // 智能代理不再停留在「Key 已锁定」的旧快照上。
      await AppConfig.instance.readLlmAgentConfigs();
      // 本机 CLI 访问只在解锁期间可用，失败不阻断解锁。
      await _startVaultCli();
      return null;
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Vault',
        '解锁数据库失败',
        error: error,
        stackTrace: stackTrace,
      );
      final database = openedDatabase;
      if (database != null && database.isOpen) {
        await database.close();
      }
      if (error is DatabaseVersionException) {
        return error.message;
      }
      if (!authenticated) {
        return error is DatabaseException
            ? '主密码错误或数据库文件已损坏'
            : '无法打开数据库，请检查数据目录权限与磁盘空间';
      }
      return '数据库已解锁，但初始化失败，请重试或查看日志';
    }
  }

  Future<void> _disposeVaultSession() async {
    // 先停本机 CLI 服务，再摘掉凭据仓库，避免服务在仓库失效后仍接受请求。
    await VaultCliService.instance.detach();
    VaultCredentialScope.instance.detach();
    VaultPluginKeyConfirmScope.clear();
    VaultKeyGuard.clear();
    VaultState.instance.setUnlocked(false);
    // Key 已不可解密：重新读一次，让 LLM 灯回到「已锁定」而不是继续显示旧值。
    await AppConfig.instance.readLlmAgentConfigs();
    final session = _session;
    _autoBackup.detach();
    if (mounted) {
      setState(() => _session = null);
    } else {
      _session = null;
    }
    if (session != null) {
      await session.dispose();
    }
  }

  Future<void> _lockVault() => _disposeVaultSession();

  Future<bool> _handleDataDirectoryChanged(AppPaths paths) async {
    if (!await UnsavedChangesGuard.flushAll()) {
      if (mounted) {
        context.showAppError('有未保存的修改且保存失败，已取消切换数据目录');
      }
      return false;
    }
    await _disposeVaultSession();
    await LibraryService.sharedFor(_paths.dataDirectory).close();
    await widget.reminders?.updateDirectory(paths.diaryDirectory);
    // 规则文件随数据目录走；先清空内存队列，再从新目录重新加载。
    final delivery = widget.attentionDelivery;
    delivery?.clear();
    await delivery?.setDirectory(paths.dataDirectory);
    await widget.attentionRules?.updateDirectory(
      moduleDataRoot(paths.dataDirectory),
    );
    await DashboardService.instance.updateDirectory(
      moduleDataRoot(paths.dataDirectory),
    );
    await WorkdayCalendarService.instance.configure(paths.dataDirectory);
    if (delivery != null && widget.attentionRules != null) {
      delivery.restore(widget.attentionRules!.pendingEvents);
    }
    await BookmarkService.instance.configure(paths.dataDirectory);

    // 后台的机器人、只读查询、自动化数据源都在启动时绑定了旧目录；
    // 切换后必须重绑，否则界面已经用新目录，机器人还在读旧目录。
    final rebind = widget.onRuntimeDataDirectoryChanged;
    if (rebind != null) {
      try {
        await rebind(paths);
      } catch (error, stackTrace) {
        AppLogger.instance.error(
          'App',
          '切换数据目录后重绑后台服务失败，建议重启应用',
          error: error,
          stackTrace: stackTrace,
        );
        if (mounted) {
          context.showAppError('数据目录已切换，但后台服务重绑失败，请重启应用');
        }
      }
    }

    if (!mounted) {
      return false;
    }
    setState(() {
      _paths = paths;
      _diaryRepository = DiaryRepository(paths.diaryDirectory);
      _projectRepository = ProjectRepository(paths.dataDirectory);
      _appManager = AppManagerService(paths.dataDirectory);
      _appInvocation = AppInvocationService(
        _appManager,
        catalogProvider: () => _appCatalog.subscribedApps,
      );
      _rebindAccount();
      _homeKey++;
    });
    unawaited(_updates.rebindDirectory(paths.dataDirectory));
    return true;
  }

  /// 复制并切换数据目录前释放所有会占用旧目录的句柄。
  ///
  /// 顺序很重要：先 flush 未保存内容，再锁箱/关库，最后暂停提醒调度。
  /// 任一步失败都不会继续复制，避免把半截数据拷到新目录。
  Future<void> _prepareDirectorySwitch() async {
    if (!await UnsavedChangesGuard.flushAll()) {
      throw const BackupException('有未保存的修改且保存失败，已取消切换数据目录');
    }
    await _disposeVaultSession();
    await LibraryService.sharedFor(_paths.dataDirectory).close();
    await WorkspaceDatabase.instance.closeAll();
    await AudioPlaybackService.instance.reset();
    await widget.reminders?.suspend();
  }

  /// 复制失败时恢复提醒调度；保险箱需要用户重新解锁。
  Future<void> _resumeAfterDirectorySwitchCancelled() async {
    await widget.reminders?.resume();
  }

  /// 恢复前释放所有会占用数据目录的连接。
  Future<void> _prepareRestore() async {
    if (!await UnsavedChangesGuard.flushAll()) {
      // DataSecurityDialog 会捕获并展示该异常；此时尚未释放任何连接。
      throw const BackupException('有未保存的修改且保存失败，已取消恢复');
    }
    await _disposeVaultSession();
    await widget.reminders?.suspend();
    // 宿主明文工作库在未解锁状态下也会打开，恢复前必须释放 workspace.db 的
    // 文件句柄，否则 Windows 上无法整体替换数据目录。
    await LibraryService.sharedFor(_paths.dataDirectory).close();
    await WorkspaceDatabase.instance.closeAll();
  }

  /// 备份恢复完成后重建仓库，并用备份密码直接解锁。
  Future<String?> _handleRestored(String password) async {
    await _disposeVaultSession();
    // 恢复流程会整体替换数据目录，即使路径没变也必须重新打开元数据库。
    await widget.reminders?.resume();
    // 恢复会替换目录内容（路径可能不变），规则文件同样要重新读取。
    final delivery = widget.attentionDelivery;
    delivery?.clear();
    await delivery?.setDirectory(_paths.dataDirectory);
    await widget.attentionRules?.updateDirectory(
      moduleDataRoot(_paths.dataDirectory),
    );
    await DashboardService.instance.updateDirectory(
      moduleDataRoot(_paths.dataDirectory),
    );
    await WorkdayCalendarService.instance.configure(_paths.dataDirectory);
    if (delivery != null && widget.attentionRules != null) {
      delivery.restore(widget.attentionRules!.pendingEvents);
    }
    await BookmarkService.instance.reload();
    if (!mounted) {
      return '应用已关闭';
    }
    setState(() {
      _diaryRepository = DiaryRepository(_paths.diaryDirectory);
      _projectRepository = ProjectRepository(_paths.dataDirectory);
      // 恢复会整体替换数据目录内容：账号会话与终端凭据都要重新读。
      _rebindAccount();
      _homeKey++;
    });
    return _unlockWithPassword(password);
  }

  @override
  Widget build(BuildContext context) {
    return RepaintBoundary(
      key: AppScreenshotService.instance.boundaryKey,
      child: MaterialApp(
        title: 'LGroup',
        debugShowCheckedModeBanner: false,
        navigatorKey: _navigatorKey,
        // 提示条统一挂在最外层，任何页面/弹窗都能弹到同一个宿主上。
        scaffoldMessengerKey: appScaffoldMessengerKey,
        theme: buildAppTheme(Brightness.light),
        darkTheme: buildAppTheme(Brightness.dark),
        themeMode: _themeMode,
        home: AppScope(
          dependencies: AppDependencies(
            diaryRepository: _diaryRepository,
            passwordRepository: _session?.passwordRepository,
            projectRepository: _projectRepository,
            backupService: _session?.backupService,
            vaultFolderService: _session?.vaultFolderService,
            dataDirectory: _paths.dataDirectory,
            appPaths: _paths,
            diaryReminders: widget.reminders,
            attentionRules: widget.attentionRules,
            attentionDelivery: widget.attentionDelivery,
            appManager: _appManager,
            appInvocation: _appInvocation,
            appCatalog: _appCatalog,
            accountController: _account,
            appUpdateController: _updates,
            chatServiceProvider: widget.chatServiceProvider,
            networkSupervisorProvider: widget.networkSupervisorProvider,
            hubEnabled: widget.hubEnabled,
            themeMode: _themeMode,
            onThemeModeChanged: (mode) => unawaited(_setThemeMode(mode)),
            onRequestUnlock: _requestUnlock,
            onDataDirectoryChanged: _handleDataDirectoryChanged,
            onPrepareDirectorySwitch: _prepareDirectorySwitch,
            onDirectorySwitchCancelled: _resumeAfterDirectorySwitchCancelled,
            onRestored: _handleRestored,
            onLock: () => unawaited(_lockVault()),
            onPullReminders: _pullRemindersNow,
          ),
          child: Builder(
            builder: (context) {
              final showConsole =
                  _primaryState.isSatelliteMode &&
                  widget.satelliteConsoleBuilder != null;
              return AppUpdateGate(
                controller: _updates,
                enabled: !_primaryState.isSatelliteMode,
                child: PrimaryModeHost(
                  consoleVisible: showConsole,
                  console: showConsole
                      ? widget.satelliteConsoleBuilder!(context)
                      : null,
                  primary: Column(
                    children: <Widget>[
                      AppUpdateBanner(controller: _updates),
                      // 用 Offstage 保持子树位置稳定：模式切换时不重建 HomeShell。
                      Offstage(
                        offstage: !_showStandbyBanner,
                        child: PrimaryStandbyBanner(
                          canEnter:
                              !_followDialogOpen &&
                              widget.onRespondPrimaryFollow != null,
                          entering: _enteringSatellite,
                          onEnterSatellite: _enterSatelliteMode,
                        ),
                      ),
                      Expanded(
                        child: HomeShell(
                          key: ValueKey(_homeKey),
                          initialFiles: widget.initialFiles,
                        ),
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
      ),
    );
  }
}

/// 把尚未被任何账号引用的文件夹凭据收编成一条密码凭据（挂载为 folder 选项）。
///
/// 合并后不再有独立文件夹凭据行；解锁时幂等补齐：已有账号引用该文件夹则跳过，
/// 旧版本遗留的独立文件夹会自动变成一条挂载它的账号凭据，数据不会丢。
Future<void> adoptOrphanVaultFolders(
  PasswordRepository repository,
  VaultFolderService folderService,
) async {
  final entries = await repository.list();
  final attached = <String>{
    for (final entry in entries)
      if (entry.folderId != null) entry.folderId!,
  };
  for (final folder in folderService.folders) {
    if (attached.contains(folder.id)) {
      continue;
    }
    final name = folder.name.trim();
    final title = name.isEmpty ? '文件夹凭据' : name;
    final now = DateTime.now();
    final entry = PasswordEntry(
      id: null,
      title: title,
      username: '',
      password: '',
      notes: '',
      options: <PasswordOption>[PasswordOption.folder(folder.id)],
      createdAt: folder.createdAt,
      updatedAt: now,
    );
    await repository.insert(entry);
    attached.add(folder.id);
    AppLogger.instance.info('VaultFolder', '已将未挂载的文件夹凭据收编到账号凭据：${folder.id}');
  }
}
