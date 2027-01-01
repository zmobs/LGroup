import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:desktop_drop/desktop_drop.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

import 'package:lgroup_app_kit/core/app_feedback.dart';
import 'package:lgroup_app_kit/core/app_logger.dart';
import 'package:lgroup_app_kit/core/app_surfaces.dart';
import 'package:lgroup_app_kit/core/design_tokens.dart';
import 'package:lgroup_app_kit/composition/app_scope.dart';
import 'package:lgroup_app_kit/widgets/file_editor_session.dart';
import 'package:lgroup_app_kit/widgets/pane_chrome.dart';
import 'package:lgroup_app_kit/widgets/pane_viewport.dart';
import 'package:lgroup_app_kit/core/formatters.dart';
import 'package:lgroup_app_kit/core/nav_sections.dart';
import 'package:lgroup_app_kit/core/pane_placement.dart';
import 'package:lgroup_platform_core/platform_core.dart';
import 'package:lgroup_app_kit/core/workspace_layout.dart';
import 'package:lgroup_app_kit/core/unsaved_changes_guard.dart';
import 'package:lgroup_app_kit/data/app_config.dart';
import 'package:lgroup_app_kit/data/diary_meta_database.dart';
import 'package:lgroup_app_kit/models/diary_reminder.dart';
import 'package:lgroup_app_kit/models/pane_item.dart';
import 'package:lgroup_app_kit/models/quick_tool.dart';
import 'package:lgroup_app_kit/services/library_service.dart';
import 'package:lgroup_app_kit/services/library_screenshot_flow.dart';
import 'package:lgroup_app_kit/services/screen_capture_service.dart';
import 'package:lgroup_app_kit/services/apps/app_manager_service.dart';
import 'package:lgroup_app_kit/services/backup/backup_service.dart';
import 'package:lgroup_app_kit/core/metrics/metric_registry.dart';
import 'package:lgroup_app_kit/services/metrics/builtin_metrics.dart';
import 'package:lgroup_app_kit/services/chat/account_controller.dart';
import 'package:lgroup_app_kit/services/chat/account_service.dart';
import 'package:lgroup_app_kit/services/chat/chat_config_notifier.dart';
import 'package:lgroup_app_kit/services/chat/chat_controller.dart';
import 'package:lgroup_app_kit/services/chat/chat_credentials_store.dart';
import 'package:lgroup_app_kit/services/chat/chat_server_url.dart';
import 'package:lgroup_app_kit/services/chat/chat_service.dart';
import 'package:lgroup_app_kit/services/chat/chat_settings_service.dart';
import 'package:lgroup_app_kit/services/chat/chat_usage_service.dart';
import 'package:lgroup_app_kit/services/hub/hub_chat_controller.dart';
import 'package:lgroup_app_kit/services/hub/hub_pairing_controller.dart';
import 'package:lgroup_app_kit/services/hub/hub_startup_policy.dart';
import 'package:lgroup_app_kit/services/network/network_channel_supervisor.dart';
import 'package:lgroup_app_kit/services/file_open_registry.dart';
import 'package:lgroup_app_kit/data/library_media_types.dart';
import 'package:lgroup_app_kit/models/library_item.dart';
import 'package:lgroup_app_kit/modules/dashboard/application/attention_delivery.dart';
import 'package:lgroup_app_kit/modules/dashboard/application/dashboard_service.dart';
import 'package:lgroup_app_kit/modules/dashboard/presentation/attention/attention_host.dart';
import 'package:lgroup_app_kit/modules/dashboard/presentation/dashboard_manager_dialog.dart';
import 'package:lgroup_app_kit/modules/dashboard/presentation/dashboard_page.dart';
import 'package:lgroup_app_kit/modules/dashboard/presentation/dashboard_panel.dart';
import 'package:lgroup_app_kit/modules/dashboard/presentation/reminders/reminder_banner.dart';
import 'package:lgroup_app_kit/modules/dashboard/presentation/reminders/reminder_center_page.dart';
import 'package:lgroup_app_kit/modules/dashboard/presentation/reminders/reminder_detail_dialog.dart';
import 'package:lgroup_app_kit/modules/dashboard/presentation/reminders/reminder_item_builder.dart';
import 'package:lgroup_app_kit/modules/dashboard/presentation/reminders/reminder_list.dart';
import 'package:lgroup_app_kit/widgets/pending_confirm_host.dart';
import 'package:lgroup_app_kit/modules/task/runtime/task_manager.dart';
import 'package:lgroup_app_kit/services/plugins/keyboard_music_service.dart';
import 'package:lgroup_plugin_engine/lgroup_plugin_engine.dart';
import 'package:lgroup_app_kit/services/plugins/opencode_quota_service.dart';
import 'package:lgroup_app_kit/services/plugins/plugin_account_inventory.dart';
import 'package:lgroup_app_kit/services/plugins/plugin_catalog_service.dart';

import '../composition/plugin_registry.dart';

import 'package:lgroup_app_kit/services/project_file_service.dart';
import 'package:lgroup_app_kit/services/quick_tools_service.dart';
import 'package:lgroup_app_kit/services/script_runner.dart';
import 'package:lgroup_app_kit/services/single_instance_service.dart';
import 'package:lgroup_app_kit/services/tray_service.dart';
import 'package:lgroup_app_kit/widgets/app_sidebar.dart';
import 'package:lgroup_app_kit/widgets/compact_main_header.dart';
import 'package:lgroup_app_kit/widgets/diary_calendar_controller.dart';
import 'package:lgroup_app_kit/widgets/diary_side_panel.dart';
import 'package:lgroup_app_kit/widgets/dual_pane_frame.dart';
import 'package:lgroup_app_kit/widgets/file_viewer_panel.dart';
import 'package:lgroup_app_kit/widgets/home_status_lights.dart';
import 'package:lgroup_app_kit/widgets/locked_section_panel.dart';
import 'package:lgroup_app_kit/widgets/project_drop_overlay.dart';
import 'package:lgroup_app_kit/widgets/quick_tool_log_dialog.dart';
import 'package:lgroup_app_kit/widgets/quick_tools_bar.dart';
import 'package:lgroup_app_kit/widgets/quick_tools_dialogs.dart';
import 'package:lgroup_app_kit/widgets/vault_share_banner.dart';
import 'package:lgroup_app_kit/widgets/workspace_scope.dart';
import 'package:lgroup_app_kit/widgets/workspace_view.dart';

import 'account_page.dart';
import 'apps_page.dart';
import 'assets_page.dart';
import 'backup_page.dart';
import 'cli_access_page.dart';
import 'brain_page.dart';
import 'chat_page.dart';
import 'group_hub_page.dart';
import 'hub_service_banner.dart';
import 'data_security_dialog.dart';
import 'diary_page.dart';
import 'files_page.dart';
import 'library_page.dart';
import 'projects_page.dart';
import 'settings_page.dart';
import 'terminal_platforms_page.dart';
import 'vault_cli_access_dialog.dart';
import 'tasks_page.dart';
import 'tools_page.dart';

/// 关闭带未保存修改的标签时的选择。
enum _UnsavedTabAction { save, discard, cancel }

class HomeShell extends StatefulWidget {
  const HomeShell({super.key, this.initialFiles});

  /// 启动时命令行带进来的文件，会在工作区里开成标签。
  final List<String>? initialFiles;

  @override
  State<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends State<HomeShell> {
  static const double _mainCompactThreshold = 120;
  static const double _mainMinLayoutHeight = 320;

  int _selectedIndex = 0;
  bool _dragging = false;
  bool _capturingScreenshot = false;

  /// 双屏左右落屏与右栏单槽的统一状态（默认双屏开启、右栏落到日记日历）。
  final PanePlacementController _pane = PanePlacementController();

  bool get _dualMode => _pane.dualMode;
  PaneItem? get _rightItem => _pane.rightItem;

  /// 双屏右栏日历的数据桥：日记页写入、右栏渲染。
  final DiaryCalendarController _diaryCalendar = DiaryCalendarController();

  /// 固定「当前分区」时左栏回退到上一次选中的分区。
  int _previousSectionIndex = 0;

  /// 主区宽度低于此值时右栏暂时隐藏（双屏状态与右栏内容保留，拉宽自动恢复）。
  /// 开启双屏与右栏可见性共用窗口宽度阈值，保证侧栏置灰与渲染两端一致。
  static const double _dualMinWindowWidth = 1100;

  final WorkspaceController _workspace = WorkspaceController();

  /// 已经访问过的分区。未访问的分区在 IndexedStack 里只放占位，避免启动时
  /// 把工程页的 Git 扫描、应用页的安装检测、聊天页的终端申领等副作用全部
  /// 跑一遍。
  final Set<NavSectionId> _visitedSections = <NavSectionId>{};

  /// 每个日期的日记页用一个 GlobalKey 缓存，跨日期跳转（话题时间线、
  /// 标签工作区）时才能定位到已经打开的那一天。
  final Map<String, GlobalKey<DiaryPageState>> _diaryPageKeys =
      <String, GlobalKey<DiaryPageState>>{};

  final Map<String, FileEditorSession> _fileSessions =
      <String, FileEditorSession>{};
  final QuickToolsService _quickTools = QuickToolsService.instance;
  late final Listenable _quickToolsListenable = Listenable.merge(<Listenable>[
    _quickTools,
    PluginCatalogService.instance,
    PluginAccountInventory.instance,
    MetricRegistry.instance,
  ]);
  Timer? _pluginInventoryRefreshTimer;
  String _pluginInventoryRefreshKey = '';
  final DashboardService _dashboard = DashboardService.instance;

  /// 从顶部面板跳到数据大盘时要定位的面板 id；定位完成后清空。
  String? _dashboardFocusPanelId;

  /// 从托盘或横幅跳到信息页时要定位的页签：0 = 未来，1 = 待确认。
  int _reminderCenterTab = 0;

  final ToolsPageController _toolsController = ToolsPageController();

  /// 顶部状态灯用：云端 Worker 连通性探测。与设置页各持一个实例，只发起
  /// /health 请求、无持久副作用；数据目录切换时随 State 一起重建。
  ChatUsageService? _cloud;

  /// 顶部「云端」灯与聊天页共享的同一条 WS 连接。聊天页进入时才建立连接，
  /// 但实例由本页持有、不随聊天页销毁，连接状态实时驱动状态灯，二者不再各持
  /// 独立实例。数据目录切换时随本页 State 重建。
  ChatController? _chatService;

  /// 这条 ChatController 是不是本页自己创建的。
  ///
  /// 组合根注入了合并连接（聊天 + 执行共用一条 socket）时归组合根 / 执行代理
  /// 所有，本页只借用，不能 dispose；只有退回旧的自建路径才由本页释放。
  bool _ownsChatService = false;

  /// Hub 模式下由本页创建的网络诊断监督器（把 hub 区块并入 status.json）。
  NetworkChannelSupervisor? _hubNetworkSupervisor;

  /// Hub 模式下顶部「主终端」灯跟随 Hub 控制器刷新。
  Listenable? _hubIndicatorListenable;
  Listenable? _topBarListenableCache;

  Listenable get _topBarListenable =>
      _topBarListenableCache ??= Listenable.merge(<Listenable>[
        _quickToolsListenable,
        ?_hubIndicatorListenable,
      ]);

  /// 共享聊天室通道当前挂接的监督器与账号控制器，用于依赖切换时去重。
  NetworkChannelSupervisor? _sharedRoomChannelSupervisor;
  AccountController? _sharedRoomChannelAccount;

  /// 已挂上账号监听的实例，依赖重建或换账号时先摘掉旧的。
  AccountController? _accountListener;

  /// 会话级指标（云端连接/账号登录态）的注销句柄。
  VoidCallback? _unregisterSessionMetrics;

  /// 已经自动连接过的终端身份；同一身份不重复触发（断线由会话自己重连）。
  String _autoConnectedKey = '';

  /// 数据目录切换/恢复前统一保存文件标签，避免页面重建时静默丢失内容。
  late final VoidCallback _unregisterFlush;

  /// 监听管理台（独立进程）改写过的插件安装态，变化时热加载插件目录。
  LocalManageWatch? _pluginsWatch;

  /// 已经弹过完成提示的运行 id，用于避免同一次运行重复提示。
  ///
  /// 只保留最近若干条：长期运行会不断累积运行 id，不裁剪的话集合会一直涨。
  final Set<String> _notifiedRunIds = <String>{};
  AppDependencies? _dependencies;

  AppDependencies get _deps => _dependencies!;

  AttentionDelivery? get _attentionDelivery => _dependencies?.attentionDelivery;

  bool get _unlocked => _deps.passwordRepository != null;

  /// 当前应在主内容区显示的组落地页。
  ///
  /// 未解锁且选中项落在配了落地页的分组（目前是个人数据）时才出现；
  /// 解锁后或用户切到别的分组就自动消失，不需要额外状态去同步。
  NavSectionGroup? get _landingGroup {
    if (_unlocked) {
      return null;
    }
    final group = kAllNavSections[_selectedIndex].group;
    if (group != null && group.landing == NavSectionGroupLanding.unlock) {
      return group;
    }
    return null;
  }

  /// 云端模块（分身对话 / 用户聊天室）的登录门禁：账号是应用级状态，
  /// 与保险箱无关。没有账号控制器（测试 / 分身宿主裁剪过依赖）时按未登录处理。
  AccountController? get _account => _deps.accountController;

  bool get _signedIn => _account?.signedIn ?? false;

  /// 客户端解析出的 Worker 地址（默认内置域名）：账号对话框展示 / 登录时直接用。
  String _accountServerUrl = '';
  bool _accountServerUrlResolved = false;

  Future<void> _resolveAccountServerUrl() async {
    // 没有注入账号服务（测试 / 分身宿主）时不读配置：省一次文件 IO，
    // 也避免测试去读开发机上的真实 config.json。
    if (_account == null) {
      return;
    }
    final resolved = await resolveChatServerUrl(
      dataDirectory: _deps.dataDirectory,
    );
    if (!mounted) {
      return;
    }
    setState(() => _accountServerUrl = resolved);
  }

  void _handleChatConfigChanged() {
    _accountServerUrlResolved = true;
    unawaited(_resolveAccountServerUrl());
  }

  void _handleAccountConnectionChanged() {
    _refreshPluginInventoryIfNeeded();
    _syncAccountChatConnection();
    if (!mounted || _signedIn) {
      return;
    }
    // 退出登录后不能再停在需要账号的分区（分身/云端等），回到本地分区。
    final current = kAllNavSections[_selectedIndex];
    final rightSection = _rightPaneSectionId;
    final rightLocked =
        rightSection != null &&
        _sectionRequiresAccount(kAllNavSections[_sectionIndex(rightSection)]);
    if (rightLocked) {
      setState(_pane.closeRight);
    }
    if (_sectionRequiresAccount(current)) {
      final fallback = _sectionIndex(NavSectionId.dashboard);
      if (fallback >= 0) {
        setState(() {
          _previousSectionIndex = _selectedIndex;
          _selectedIndex = fallback;
          _visitedSections.add(NavSectionId.dashboard);
        });
      }
    } else if (rightLocked && mounted) {
      setState(() {});
    }
  }

  /// 登录成功且本机终端就绪后，自动建立共享云端长连接。
  ///
  /// 状态灯、终端与终端聊天室读的是同一条 [ChatService]；登录本身只申领终端
  /// 凭据，不会建立 WS，所以这里统一补一次，避免「已登录却处处提示未连接」。
  /// 同一终端身份只自动连一次，掉线交给会话自己的重连退避，避免重复调用。
  void _syncAccountChatConnection() {
    final policy = HubStartupPolicy(hubEnabled: _deps.hubEnabled);
    if (!policy.startAccountChatDriver) {
      // Hub 模式下的连接由本地主终端服务承担，不跟随云端账号登录态。
      return;
    }
    final account = _accountListener;
    final chat = _chatService;
    if (account == null || chat == null) {
      return;
    }
    if (!account.signedIn) {
      final hadAutoConnected = _autoConnectedKey.isNotEmpty;
      _autoConnectedKey = '';
      // 未登录时，共享连接可能是 RemoteBotAgent 用本机终端凭据建立的；
      // 只有本页曾因账号登录自动连接过，才在登出后断开，避免把本机连接误杀。
      if (hadAutoConnected &&
          !account.loading &&
          chat.state != ChatConnectionState.disconnected) {
        unawaited(chat.disconnect());
      }
      return;
    }
    final terminal = account.terminal;
    if (terminal == null) {
      return;
    }
    final key = '${terminal.terminalId}|${terminal.token}|${terminal.wsUrl}';
    if (key == _autoConnectedKey) {
      return;
    }
    // 已经连着的旧连接不会因为换 token 自动重建；先断开再挂新凭据，
    // 避免继续用旧身份（合并连接后这一条同时承载聊天与执行）。
    final previous = chat.hasCredentials ? chat.credentials : null;
    final credentialsChanged =
        previous != null &&
        (previous.terminalId != terminal.terminalId ||
            previous.token != terminal.token ||
            previous.wsUrl != terminal.wsUrl ||
            previous.room != terminal.room);
    final previousKey = _autoConnectedKey;
    _autoConnectedKey = key;
    if ((previousKey.isNotEmpty && previousKey != key) || credentialsChanged) {
      unawaited(() async {
        await chat.disconnect();
        if (!mounted || _autoConnectedKey != key) {
          return;
        }
        chat.attachCredentials(terminal);
        await chat.connect();
      }());
      return;
    }
    chat.attachCredentials(terminal);
    unawaited(chat.connect());
  }

  /// 账号登录且终端凭据就绪后刷新账号插件清单；顶部快捷入口据此跟随账号。
  ///
  /// `force` 为 true 时跳过 30 秒 TTL（插件安装/停用/卸载后立即回读新清单）。
  void _refreshPluginInventoryIfNeeded({bool force = false}) {
    final account = _account;
    if (account == null || !account.signedIn || account.terminal == null) {
      _pluginInventoryRefreshKey = '';
      return;
    }
    final terminal = account.terminal!;
    final key =
        '${account.user?.id ?? ''}|${terminal.terminalId}|${terminal.serverUrl}';
    if (!force && key == _pluginInventoryRefreshKey) {
      return;
    }
    _pluginInventoryRefreshKey = key;
    unawaited(() async {
      try {
        if (force) {
          await account.data.refreshInventory();
        } else {
          await account.data.loadInventory(refresh: true);
        }
      } catch (error, stackTrace) {
        AppLogger.instance.warn(
          'PluginInventory',
          '刷新账号插件清单失败',
          error: error,
          stackTrace: stackTrace,
        );
      }
    }());
  }

  /// 本机插件目录变化后稍等片刻再刷新账号清单：插件管理器/市场先本地落盘
  /// 再异步把状态写回账号，等写回后再回读才不会读到旧状态。
  void _handlePluginCatalogChanged() {
    if (!mounted) {
      return;
    }
    _pluginInventoryRefreshTimer?.cancel();
    _pluginInventoryRefreshTimer = Timer(const Duration(milliseconds: 800), () {
      if (mounted) {
        _refreshPluginInventoryIfNeeded(force: true);
      }
    });
  }

  /// 日记页共用的元数据库连接。有提醒服务时复用它的连接，避免同一个库被
  /// 打开两次；否则由本页负责关闭。
  late final DiaryMetaDatabase _diaryMetaDatabase =
      _deps.diaryReminders?.metaDatabase ??
      DiaryMetaDatabase(_deps.diaryRepository.dataDirectory);
  late final bool _ownsDiaryMetaDatabase = _deps.diaryReminders == null;

  @override
  void initState() {
    super.initState();
    _visitedSections.add(kAllNavSections[_selectedIndex].id);
    _unregisterFlush = UnsavedChangesGuard.register(_flushUnsavedEditors);
    _quickTools.onRunFinalized = _handleRunFinalized;
    _workspace.addListener(_handleWorkspaceChanged);
    PluginCatalogService.instance.addListener(_handlePluginCatalogChanged);
    SingleInstanceService.instance.setOpenFilesHandler(_handleExternalOpen);
    TrayService.instance.onOpenAttention = _openAttentionCenter;
    unawaited(_quickTools.load());
    unawaited(_dashboard.load());
    unawaited(TaskManager.instance.load());
    // 历史配置变更时刷新账号对话框展示的 Worker 地址；本页被 IndexedStack 缓存，
    // 不能只靠重建读一次配置。
    chatConfigRevision.addListener(_handleChatConfigChanged);
    // 预热大模型配置，让顶部状态灯启动即可显示正确状态。
    unawaited(AppConfig.instance.readLlmAgentConfigs());
    final initialFiles = widget.initialFiles;
    if (initialFiles != null && initialFiles.isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        unawaited(_openFilesInWorkspace(initialFiles));
      });
    }
  }

  /// 重建页面前把所有文件标签的未保存内容落盘。
  Future<bool> _flushUnsavedEditors() async {
    for (final session in _fileSessions.values.toList()) {
      if (session.isDirty && !await session.save()) {
        return false;
      }
    }
    return true;
  }

  /// 处理从命令行或资源管理器转发过来的文件。
  void _handleExternalOpen(List<String> paths) {
    if (!mounted) {
      return;
    }
    unawaited(_openFilesInWorkspace(paths));
  }

  /// 把文件开成标签，并跳到日记分区。
  Future<void> _openFilesInWorkspace(List<String> paths) async {
    if (!mounted) {
      return;
    }
    for (final path in paths) {
      if (!File(path).existsSync()) {
        _showMessage('文件不存在：$path');
        continue;
      }
      if (!ProjectFileService.isSupportedFile(path)) {
        final result = await promptOpenUnknownAsText(context, path);
        if (!mounted) {
          return;
        }
        if (result == UnknownFileOpenResult.openAsText) {
          _workspace.openFile(path);
        } else if (result == UnknownFileOpenResult.notText) {
          _showMessage('该文件格式暂不支持打开：${p.basename(path)}');
        }
        continue;
      }
      _workspace.openFile(path);
    }
  }

  /// 有新文件标签打开时切回日记分区，让用户直接看到新标签。
  void _handleWorkspaceChanged() {
    if (!_workspace.consumeOpenedPath()) {
      return;
    }
    if (!mounted || _selectedSection == NavSectionId.diary) {
      return;
    }
    // 日记已经固定在右栏时不再把左栏切走，否则同一分区会在两栏重复挂载。
    if (_dualPaneShown && _rightPaneSectionId == NavSectionId.diary) {
      return;
    }
    _previousSectionIndex = _selectedIndex;
    _visitedSections.add(NavSectionId.diary);
    setState(() => _selectedIndex = _sectionIndex(NavSectionId.diary));
  }

  /// 快捷入口脚本结束后的提示。
  ///
  /// 后台运行的打包脚本没有输出窗口，失败时必须立刻能看日志：失败自动弹出
  /// 日志窗口，成功则弹一条带「查看日志」的提示，任务页也常留日志入口。
  void _handleRunFinalized(ScriptRun run, String? logPath) {
    if (!mounted || _notifiedRunIds.contains(run.id)) {
      return;
    }
    _notifiedRunIds.add(run.id);
    _trimNotifiedRunIds();
    final failed = !run.succeeded && !run.isRunning;
    if (failed && logPath != null) {
      _showError('${run.label} ${run.statusText}，日志已打开');
      unawaited(
        showQuickToolLogDialog(
          context,
          path: logPath,
          title: '${run.label} 运行日志',
        ),
      );
      return;
    }
    if (!mounted) {
      return;
    }
    final logFile = logPath;
    if (logFile == null) {
      _showMessage('${run.label} ${run.statusText}');
      return;
    }
    context.showAppActionMessage(
      '${run.label} ${run.statusText}',
      actionLabel: '查看日志',
      onAction: () {
        if (!mounted) {
          return;
        }
        unawaited(
          showQuickToolLogDialog(
            context,
            path: logFile,
            title: '${run.label} 运行日志',
          ),
        );
      },
    );
  }

  /// 只保留最近的运行 id，避免长时间运行后集合无限增长。
  void _trimNotifiedRunIds() {
    const int keep = 64;
    while (_notifiedRunIds.length > keep) {
      _notifiedRunIds.remove(_notifiedRunIds.first);
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final dependencies = AppScope.of(context);
    final previous = _dependencies;
    _dependencies = dependencies;
    // 插件快捷入口按安装态显隐；首页不经过插件页也要先加载统一目录。
    unawaited(
      PluginCatalogService.instance.load(
        dataDirectory: dependencies.dataDirectory,
      ),
    );
    // 管理台是独立进程：它装/停/卸载插件后，这里按文件签名变化热加载目录。
    _pluginsWatch ??= LocalManageWatch(
      dataDirectory: dependencies.dataDirectory,
      onPluginsChanged: () {
        unawaited(PluginCatalogService.instance.reload());
      },
    )..start();
    if (previous?.backupService != dependencies.backupService) {
      _scheduleInitialBackupRefresh(dependencies.backupService);
    }
    // 组合根注入的合并连接：主终端聊天与执行共用这一条 socket，
    // RemoteBotAgent 也挂同一实例的解析 / 任务回调。
    final policy = HubStartupPolicy(hubEnabled: dependencies.hubEnabled);
    if (_chatService == null) {
      if (policy.useHubClient) {
        // 主终端中心化：聊天页接本地 Hub daemon 回环端点，不依赖云端账号/连接。
        final hub = HubChatController(
          dataDirectory: dependencies.dataDirectory,
        );
        _chatService = hub;
        _hubIndicatorListenable = hub;
        _topBarListenableCache = null;
        _ownsChatService = true;
        unawaited(hub.connect());
        if (_hubNetworkSupervisor == null) {
          final supervisor = NetworkChannelSupervisor(
            channels: const <ManagedNetworkChannel>[],
            dataDirectory: dependencies.dataDirectory,
            hubStatusProvider: hub.diagnosticSnapshot,
          );
          _hubNetworkSupervisor = supervisor;
          unawaited(supervisor.start());
        }
      } else {
        final shared = dependencies.chatServiceProvider?.call();
        if (shared != null) {
          _chatService = shared;
        } else {
          // 没有组合根（测试 / 独立宿主）时退回旧的 chat 连接。
          // 只建立云端探测实例，连通性交给用户点击状态灯触发：避免首页启动即发起
          // 未经请求的网络请求，也规避「探测回调」与「页面锁链」之间的竞争。
          _cloud ??= ChatUsageService(
            store: ChatCredentialsStore(dependencies.dataDirectory),
          );
          // 顶部「云端」灯与聊天页共享同一条 WS：以 _cloud 作为其用量服务实例，
          // 连通性、用量刷新与聊天连接落在同一份状态上；首页不主动 connect()。
          _chatService = ChatService(
            store: ChatCredentialsStore(dependencies.dataDirectory),
            settings: ChatSettingsService.instance,
            usageService: _cloud!,
            taskCenter: TaskManager.instance,
          );
          _ownsChatService = true;
        }
      }
    }
    // 账号登录后自动连共享 WS：登录只申领终端，不会自己建长连接。
    final account = dependencies.accountController;
    if (!identical(_accountListener, account)) {
      _accountListener?.removeListener(_handleAccountConnectionChanged);
      _accountListener?.attachChat(null);
      _accountListener = account;
      account?.addListener(_handleAccountConnectionChanged);
    }
    _syncAccountChatConnection();
    if (policy.startOptionalCloudInfra) {
      _refreshPluginInventoryIfNeeded();
    }
    // 聊天连接下发的设备能力/群列表快照统一写进账号数据读模型。
    // Hub 模式不把主终端 Hub 连接混进云端账号数据（云端通道不参与在线口径）。
    account?.attachChat(
      policy.attachCloudChatToAccountStore ? _chatService : null,
    );
    _syncSharedRoomNetworkChannel();
    // 顶部状态灯只读指标：会话级来源随聊天/账号控制器重绑。
    // Hub 模式顶部只看 Hub / peer Link，不注册云端连接指标。
    _unregisterSessionMetrics?.call();
    final chatController = _chatService;
    _unregisterSessionMetrics =
        chatController == null || !policy.registerCloudSessionMetrics
        ? null
        : registerSessionMetrics(chat: chatController, account: account);
    // 账号对话框要展示 Worker 地址：依赖在这里才可用，所以延后到本回调里读一次。
    if (!_accountServerUrlResolved) {
      _accountServerUrlResolved = true;
      unawaited(_resolveAccountServerUrl());
    }
  }

  /// 把共享聊天室的独立 WS 注册进当前统一网络监督器；换账号/换 supervising
  /// 实例时先注销旧通道，保证诊断快照里只有一条 `shared-room-ws`。
  void _syncSharedRoomNetworkChannel() {
    final policy = HubStartupPolicy(hubEnabled: _deps.hubEnabled);
    if (!policy.registerSharedRoomChannel) {
      // Hub 模式不把旧云端共享聊天室（Room WS）通道注册进统一监督器。
      final previous = _sharedRoomChannelSupervisor;
      if (previous != null) {
        unawaited(previous.unregisterChannel(SharedRoomChannel.channelId));
      }
      _sharedRoomChannelSupervisor = null;
      _sharedRoomChannelAccount = null;
      return;
    }
    final supervisor =
        _hubNetworkSupervisor ?? _deps.networkSupervisorProvider?.call();
    final account = _account;
    if (identical(supervisor, _sharedRoomChannelSupervisor) &&
        identical(account, _sharedRoomChannelAccount)) {
      return;
    }
    final previous = _sharedRoomChannelSupervisor;
    if (previous != null) {
      unawaited(previous.unregisterChannel(SharedRoomChannel.channelId));
    }
    _sharedRoomChannelSupervisor = supervisor;
    _sharedRoomChannelAccount = account;
    if (supervisor != null && account != null) {
      unawaited(
        supervisor.registerChannel(
          SharedRoomChannel(controller: account.sharedRoom),
        ),
      );
    }
  }

  void _scheduleInitialBackupRefresh(BackupService? service) {
    if (service == null) {
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !identical(_dependencies?.backupService, service)) {
        return;
      }
      service.markDirty(delay: Duration.zero);
    });
  }

  void _markBackupDirty() {
    _deps.backupService?.markDirty();
  }

  @override
  void dispose() {
    _unregisterFlush();
    _pluginsWatch?.stop();
    _pluginsWatch = null;
    _pluginInventoryRefreshTimer?.cancel();
    _pluginInventoryRefreshTimer = null;
    PluginCatalogService.instance.removeListener(_handlePluginCatalogChanged);
    chatConfigRevision.removeListener(_handleChatConfigChanged);
    _quickTools.onRunFinalized = null;
    _workspace.removeListener(_handleWorkspaceChanged);
    // 数据目录切换时旧实例会先被销毁，只有回调仍然属于自己时才清空。
    if (identical(
      SingleInstanceService.instance.openFilesHandler,
      _handleExternalOpen,
    )) {
      SingleInstanceService.instance.setOpenFilesHandler(null);
    }
    if (identical(TrayService.instance.onOpenAttention, _openAttentionCenter)) {
      TrayService.instance.onOpenAttention = null;
    }
    for (final session in _fileSessions.values) {
      session.dispose();
    }
    _fileSessions.clear();
    if (_ownsDiaryMetaDatabase) {
      unawaited(_diaryMetaDatabase.close());
    }
    _diaryCalendar.dispose();
    _accountListener?.removeListener(_handleAccountConnectionChanged);
    _accountListener?.attachChat(null);
    _accountListener = null;
    _unregisterSessionMetrics?.call();
    _unregisterSessionMetrics = null;
    if (_ownsChatService) {
      _chatService?.dispose();
    }
    _chatService = null;
    final sharedRoomSupervisor = _sharedRoomChannelSupervisor;
    _sharedRoomChannelSupervisor = null;
    _sharedRoomChannelAccount = null;
    if (sharedRoomSupervisor != null) {
      unawaited(
        sharedRoomSupervisor.unregisterChannel(SharedRoomChannel.channelId),
      );
    }
    final hubSupervisor = _hubNetworkSupervisor;
    _hubNetworkSupervisor = null;
    if (hubSupervisor != null) {
      unawaited(hubSupervisor.stop());
      hubSupervisor.dispose();
    }
    _cloud?.dispose();
    _cloud = null;
    _dependencies?.backupService?.cancelPendingRefresh();
    super.dispose();
  }

  /// 当前分区。跨模块跳转一律用 id，不再写死数字下标。
  NavSectionId get _selectedSection => kAllNavSections[_selectedIndex].id;

  int _sectionIndex(NavSectionId id) =>
      kAllNavSections.indexWhere((section) => section.id == id);

  static const List<LogicalKeyboardKey> _sectionShortcutDigits =
      <LogicalKeyboardKey>[
        LogicalKeyboardKey.digit1,
        LogicalKeyboardKey.digit2,
        LogicalKeyboardKey.digit3,
        LogicalKeyboardKey.digit4,
        LogicalKeyboardKey.digit5,
        LogicalKeyboardKey.digit6,
        LogicalKeyboardKey.digit7,
        LogicalKeyboardKey.digit8,
        LogicalKeyboardKey.digit9,
      ];

  /// Ctrl+1~9 按 [kNavSections] 的顺序生成，分区数量或顺序变化时不用手改
  /// 映射；Ctrl+0 固定打开最后一个分区。
  Map<ShortcutActivator, VoidCallback> _globalShortcutBindings() {
    final sections = kNavSections.take(_sectionShortcutDigits.length).toList();
    return {
      for (var index = 0; index < sections.length; index++)
        SingleActivator(_sectionShortcutDigits[index], control: true): () =>
            unawaited(_selectSection(sections[index].id)),
      const SingleActivator(LogicalKeyboardKey.digit0, control: true): () =>
          unawaited(_selectSection(kNavSections.last.id)),
    };
  }

  Future<bool> _requestUnlock() {
    if (_unlocked) {
      return Future.value(true);
    }
    return _deps.onRequestUnlock?.call() ?? Future.value(false);
  }

  /// 点侧栏「个人数据 已锁定」组头：弹主密码解锁，成功后落到日记页。
  ///
  /// 解锁成功后组合根会重建依赖、_unlocked 变 true，落地页与侧栏锁定态
  /// 自动消失；这里只负责把当前分区切到数据组的默认入口（日记）。
  Future<void> _unlockFromSidebar(NavSectionGroup group) async {
    if (!group.requiresUnlock) {
      return;
    }
    final unlocked = await _requestUnlock();
    if (!unlocked || !mounted) {
      return;
    }
    _visitedSections.add(NavSectionId.diary);
    if (_dualPaneShown && _rightPaneSectionId == NavSectionId.diary) {
      return;
    }
    _previousSectionIndex = _selectedIndex;
    setState(() {
      _selectedIndex = _sectionIndex(NavSectionId.diary);
      if (_dualMode) {
        _pane.setRightItem(const DiaryCalendarPaneItem());
      }
    });
  }

  /// 切换分区。侧栏、顶部栏、快捷键、快捷工具都只传 [NavSectionId]，下标只在
  /// 这里从 [kAllNavSections] 现算一次。
  Future<void> _selectSection(NavSectionId id) async {
    final index = _sectionIndex(id);
    if (index < 0) {
      return;
    }
    final section = kAllNavSections[index];
    if (_dualPaneShown && _rightPaneSectionId == id) {
      // 手动固定到右栏的分区保持旧提示；默认落右屏的分区再点视为已打开。
      if (section.placement == PanePlacement.left) {
        _showMessage('「${section.title}」已固定在右侧，先取消固定再切换');
      }
      return;
    }
    final opensInRight = _pane.opensInRightByDefault(
      section,
      dualVisible: _dualPaneShown,
    );
    if (!opensInRight && _selectedIndex == index) {
      // 已在左栏时再次点日记：把右栏内容换回日记日历（后开覆盖）。
      if (id == NavSectionId.diary && _dualMode) {
        setState(() => _pane.setRightItem(const DiaryCalendarPaneItem()));
      }
      return;
    }
    if (!await _ensureSectionAccess(id) || !mounted) {
      return;
    }
    if (opensInRight) {
      _visitedSections.add(id);
      setState(() => _pane.setRightItem(SectionPaneItem(id)));
      _stopHiddenPluginRuntime();
      return;
    }
    final previousSection = _selectedSection;
    _previousSectionIndex = _selectedIndex;
    _visitedSections.add(id);
    setState(() {
      _selectedIndex = index;
      if (id == NavSectionId.diary && _dualMode) {
        _pane.setRightItem(const DiaryCalendarPaneItem());
      } else if (previousSection == NavSectionId.diary &&
          _rightItem is DiaryCalendarPaneItem) {
        _pane.closeRight();
      }
    });
    _stopHiddenPluginRuntime();
  }

  /// 该分区是否需要云端账号登录；Hub 模式下聊天与分身相关分区由主终端服务承担。
  bool _sectionRequiresAccount(NavSection section) {
    return HubStartupPolicy(hubEnabled: _deps.hubEnabled)
        .sectionRequiresCloudAccount(
          requiresAccount: section.requiresAccount,
          id: section.id,
        );
  }

  /// 解锁 / 登录校验：切换分区与固定到右屏共用同一套门禁。
  Future<bool> _ensureSectionAccess(NavSectionId id) async {
    final index = _sectionIndex(id);
    if (index < 0) {
      return false;
    }
    final section = kAllNavSections[index];
    if (section.requiresUnlock && !_unlocked) {
      final unlocked = await _requestUnlock();
      if (!unlocked || !mounted) {
        return false;
      }
    }
    // 云端模块必须先登录账号。未登录时不弹保险箱，直接弹登录框；登录成功
    // 后由调用方决定是切换还是继续固定。
    if (_sectionRequiresAccount(section) && !_signedIn) {
      if (!mounted) {
        return false;
      }
      await _promptSignIn(id);
      return false;
    }
    return true;
  }

  /// 插件页被保活时收不到 dispose：只有它既不在左栏也不在右栏可见时才停掉
  /// 全局键盘音乐与原生插件，避免快捷键被继续拦截。
  void _stopHiddenPluginRuntime() {
    final pluginVisible =
        _selectedSection == NavSectionId.plugins ||
        _rightPaneSectionId == NavSectionId.plugins;
    if (pluginVisible) {
      return;
    }
    unawaited(KeyboardMusicService.instance.stop(reason: '离开插件分区'));
    unawaited(NativePluginSupervisor.instance.stopAll(reason: '离开插件分区'));
  }

  Future<void> _openSettings() {
    return _pushSettings(SettingsSection.appearance);
  }

  /// 左下角账号入口：未登录时是登录框，已登录时是账号 / 设备 / 退出。
  Future<void> _openAccountDialog() async {
    final account = _account;
    if (account == null) {
      return;
    }
    await showAccountDialog(
      context,
      controller: account,
      serverUrl: _accountServerUrl,
      onOpenCliAccess: () {
        unawaited(_selectSection(NavSectionId.cliAccess));
      },
      closeOnSignIn: true,
    );
  }

  /// 未登录访问云端分区：先弹登录框，登录成功后再放行原目标。
  Future<void> _promptSignIn(NavSectionId target) async {
    context.showAppMessage('网络模块需要先登录账号');
    await _openAccountDialog();
    if (!mounted || !_signedIn) {
      return;
    }
    await _selectSection(target);
  }

  /// 顶部 LLM 状态灯专用：直接落到「智能代理」分区。
  Future<void> _openLlmSettings() => _selectSection(NavSectionId.brain);

  Future<void> _pushSettings(SettingsSection initialSection) {
    return Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => SettingsPage(
          themeMode: _deps.themeMode,
          dataDirectory: _deps.dataDirectory,
          initialSection: initialSection,
          onThemeModeChanged: _deps.onThemeModeChanged,
          startupService: _deps.startupService,
          updateController: _deps.appUpdateController,
          onOpenQuickToolsManager: _openQuickToolsManager,
          onOpenQuickToolRuns: _openQuickToolRuns,
          onOpenDataSecurity: _canOpenDataSecurity
              ? () => unawaited(_openDataSecurity())
              : null,
          accountController: _deps.accountController,
          networkSupervisor:
              _hubNetworkSupervisor ?? _deps.networkSupervisorProvider?.call(),
          hubEnabled: _deps.hubEnabled,
          hubController: _chatService is HubChatController
              ? _chatService as HubChatController
              : null,
          onRequestUnlock: _requestUnlock,
        ),
      ),
    );
  }

  bool get _canOpenDataSecurity =>
      _deps.appPaths != null &&
      _deps.onDataDirectoryChanged != null &&
      _deps.onRestored != null;

  Future<void> _openDataSecurity() {
    final paths = _deps.appPaths;
    final onDataDirectoryChanged = _deps.onDataDirectoryChanged;
    final onRestored = _deps.onRestored;
    if (paths == null || onDataDirectoryChanged == null || onRestored == null) {
      return Future.value();
    }
    return showDialog<void>(
      context: context,
      builder: (dialogContext) => DataSecurityDialog(
        paths: paths,
        unlocked: _unlocked,
        vaultFolderService: _deps.vaultFolderService,
        onDataDirectoryChanged: onDataDirectoryChanged,
        onPrepareDirectorySwitch: _deps.onPrepareDirectorySwitch,
        onDirectorySwitchCancelled: _deps.onDirectorySwitchCancelled,
        onRestored: onRestored,
        onLock: _deps.onLock,
      ),
    );
  }

  Widget _buildSidebar() {
    final service = _deps.backupService;
    void onSelected(NavSectionId id) => unawaited(_selectSection(id));

    return ListenableBuilder(
      listenable: Listenable.merge(<Listenable?>[service, _account]),
      builder: (context, _) {
        return AppSidebar(
          selectedId: _selectedSection,
          onSelected: onSelected,
          // 未解锁时，带门禁的分组（个人数据）在侧栏折叠成可点击的锁定头。
          lockedGroups: _unlocked
              ? const <NavSectionGroup>{}
              : kNavSectionGroups
                    .where((group) => group.requiresUnlock)
                    .toSet(),
          accountLockedSections: _signedIn
              ? const <NavSectionId>{}
              : <NavSectionId>{
                  for (final section in kNavSections)
                    if (_sectionRequiresAccount(section)) section.id,
                },
          onAccountLockedSelected: (id) => unawaited(_promptSignIn(id)),
          onGroupUnlock: (group) => unawaited(_unlockFromSidebar(group)),
          pendingBackup: service?.pendingCount ?? 0,
          trashCount: service?.trashCount ?? 0,
          unreadRooms: (_account?.data.rooms ?? const <SharedRoomInfo>[])
              .where((room) => room.joined)
              .fold<int>(0, (sum, room) => sum + room.unread),
          onOpenSettings: _openSettings,
          accountLabel: _account?.user?.email ?? '',
          accountName: _account?.user?.displayName ?? '',
          accountAvatar: _account?.user?.avatar ?? '',
          accountSignedIn: _signedIn,
          pinnedId: _dualPaneShown ? _rightPaneSectionId : null,
          rightPaneSectionId: _dualPaneShown ? _rightPaneSectionId : null,
          draggableSections: _dualPaneShown,
          onOpenAccount: _account == null
              ? null
              : () => unawaited(_openAccountDialog()),
        );
      },
    );
  }

  Widget _buildLockedPanel({
    required IconData icon,
    required String title,
    required String message,
  }) {
    return LockedSectionPanel(
      icon: icon,
      title: title,
      message: message,
      onUnlock: _deps.onRequestUnlock == null
          ? null
          : () => unawaited(_requestUnlock()),
    );
  }

  Widget _buildAccountLockedPanel(NavSection section) {
    return LockedSectionPanel(
      icon: section.outlinedIcon,
      title: '${section.title}需要登录',
      message: '「${section.title}」的数据来自账号与云端，未登录时不展示任何在线状态或名额信息。登录后即可查看和管理。',
      actionLabel: '登录账号',
      onUnlock: _account == null ? null : () => unawaited(_openAccountDialog()),
    );
  }

  Widget _buildMainArea(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final available = constraints.maxHeight;
        final compact = available < _mainCompactThreshold;
        final layoutHeight = math.max(available, _mainMinLayoutHeight);
        return ClipRect(
          child: Stack(
            fit: StackFit.expand,
            children: [
              OverflowBox(
                alignment: Alignment.topCenter,
                minHeight: layoutHeight,
                maxHeight: layoutHeight,
                child: _buildMainContent(),
              ),
              if (compact) _buildCompactMainHeader(context),
            ],
          ),
        );
      },
    );
  }

  Widget _buildCompactMainHeader(BuildContext context) {
    final landingGroup = _landingGroup;
    if (landingGroup != null) {
      return _buildCompactLandingHeader(landingGroup);
    }
    final index = _selectedIndex >= 0 && _selectedIndex < kAllNavSections.length
        ? _selectedIndex
        : 0;
    return CompactMainHeader(
      workspace: _workspace,
      section: kAllNavSections[index],
      isDiary: _selectedSection == NavSectionId.diary && _unlocked,
    );
  }

  /// 落地页在紧凑布局下的标题：锁图标 + 组名，不显示日记标签名。
  Widget _buildCompactLandingHeader(NavSectionGroup group) {
    final scheme = Theme.of(context).colorScheme;
    return ColoredBox(
      color: scheme.surface,
      child: Align(
        alignment: Alignment.topLeft,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 0),
          child: Row(
            children: [
              Icon(Icons.lock_outlined, size: 18, color: scheme.primary),
              const AppGap.sm(),
              Text(
                '${group.label}已锁定',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: AppTextSizes.heading,
                  fontWeight: FontWeight.w700,
                  color: scheme.onSurface,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildMainContent() {
    final landingGroup = _landingGroup;
    if (landingGroup != null) {
      return _buildGroupLandingPage(landingGroup);
    }
    // 双屏是否实际可见只看窗口宽度，与侧栏置灰、切分区守卫保持同一口径；
    // 窗口太窄时右栏隐藏，右栏内容保留，主区顶部用常驻提示条告知。
    final showRight = _dualPaneShown;
    final rightSectionId = showRight && _rightItem is SectionPaneItem
        ? (_rightItem as SectionPaneItem).sectionId
        : null;
    // IndexedStack 的子项数量保持不变：右栏正在显示的分区换成占位，只在右栏
    // 挂载一份，避免同一页面两套状态、重复跑连接与扫描。
    final left = IndexedStack(
      index: _selectedIndex,
      children: [
        for (var index = 0; index < kAllNavSections.length; index++)
          if (!_visitedSections.contains(kAllNavSections[index].id) ||
              kAllNavSections[index].id == rightSectionId)
            const SizedBox.shrink()
          else
            _buildSectionPage(
              kAllNavSections[index],
              active: index == _selectedIndex,
            ),
      ],
    );
    // 单屏时 DualPaneFrame 仍在树里（right 为 null），开关双屏不会重建左栏。
    // 每个分栏各自包 PaneViewport：模块按分栏自身宽度切布局档位，不看整窗宽度。
    // 分栏角色（main / side / single）随 PaneViewport 注入插件 env.pane。
    return DualPaneFrame(
      left: PaneViewport(
        paneRole: showRight ? PaneRole.main : PaneRole.single,
        child: left,
      ),
      right: showRight
          ? PaneViewport(paneRole: PaneRole.side, child: _buildDualRightPane())
          : null,
    );
  }

  /// 右栏正在显示的分区 id；右栏不是分区页时为 null。
  NavSectionId? get _rightPaneSectionId => _pane.rightSectionId;

  /// 右栏日历是否由当前日记页托管（双屏可见且右栏是日记日历）。
  bool get _calendarHostedExternally =>
      _dualPaneShown && _rightItem is DiaryCalendarPaneItem;

  /// 双屏右栏当前是否可见：窗口够宽且已开启双屏。
  bool get _dualPaneShown =>
      _dualMode && MediaQuery.sizeOf(context).width >= _dualMinWindowWidth;

  /// 双屏开启、窗口太窄导致右栏被折叠、且折叠内容不是日记日历（日记日历会
  /// 回到页内面板，不需要提示条）。
  bool get _rightPaneCollapsed =>
      _dualMode &&
      !_dualPaneShown &&
      _rightItem != null &&
      _rightItem is! DiaryCalendarPaneItem;

  String _rightItemTitle(PaneItem item) => switch (item) {
    SectionPaneItem(:final sectionId) => navSectionFor(sectionId).title,
    DiaryCalendarPaneItem() => '日记日历',
  };

  /// 右栏：单槽内容区，可拖入分区覆盖当前内容。空态给拖拽提示与兜底按钮。
  Widget _buildDualRightPane() {
    final scheme = Theme.of(context).colorScheme;
    final item = _rightItem;
    return DragTarget<NavSectionId>(
      onWillAcceptWithDetails: (_) => true,
      onAcceptWithDetails: (details) => unawaited(_pinSection(details.data)),
      builder: (context, candidates, rejected) {
        final highlighting = candidates.isNotEmpty;
        return Container(
          key: const ValueKey('dual-pane-right'),
          decoration: BoxDecoration(
            border: highlighting
                ? Border.all(color: scheme.primary, width: 1.5)
                : null,
          ),
          child: item == null
              ? _buildDualEmptyState()
              : _buildRightPaneItem(item),
        );
      },
    );
  }

  Widget _buildRightPaneItem(PaneItem item) {
    return switch (item) {
      SectionPaneItem(:final sectionId) => _buildDualPinnedPane(sectionId),
      DiaryCalendarPaneItem() => _buildDiaryCalendarPane(),
    };
  }

  /// 右栏统一外壳：标题栏（图标 + 标题 + 追加动作 + 关闭 + 退出双屏）与内容区。
  Widget _buildRightPaneShell({
    required IconData icon,
    required String title,
    required String closeTooltip,
    required Widget child,
    List<Widget> actions = const <Widget>[],
  }) {
    final scheme = Theme.of(context).colorScheme;
    return Column(
      children: [
        Container(
          height: 40,
          padding: const EdgeInsets.only(left: 12, right: 4),
          decoration: BoxDecoration(
            color: scheme.surfaceContainerLow,
            border: Border(
              bottom: BorderSide(
                color: scheme.outlineVariant.withValues(alpha: 0.45),
              ),
            ),
          ),
          child: Row(
            children: [
              Icon(icon, size: 16, color: scheme.primary),
              const AppGap.sm(),
              Expanded(
                child: Text(
                  title,
                  key: const ValueKey('dual-pane-title'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: AppTextSizes.small,
                    fontWeight: FontWeight.w700,
                    color: scheme.onSurface,
                  ),
                ),
              ),
              for (final action in actions) action,
              IconButton(
                tooltip: closeTooltip,
                iconSize: 17,
                visualDensity: VisualDensity.compact,
                onPressed: _closeRightPane,
                icon: const Icon(Icons.close_rounded),
              ),
              IconButton(
                tooltip: '退出双屏',
                iconSize: 17,
                visualDensity: VisualDensity.compact,
                onPressed: _exitDualScreen,
                icon: const Icon(Icons.close_fullscreen_rounded),
              ),
            ],
          ),
        ),
        Expanded(child: child),
      ],
    );
  }

  Widget _buildDualEmptyState() {
    final scheme = Theme.of(context).colorScheme;
    return Center(
      key: const ValueKey('dual-pane-empty'),
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.vertical_split_rounded,
              size: 34,
              color: scheme.onSurfaceVariant.withValues(alpha: 0.7),
            ),
            const AppGap.md(),
            Text(
              '把左侧分区拖到这里固定；左栏继续切换不受影响',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: AppTextSizes.small,
                height: 1.6,
                color: scheme.onSurfaceVariant,
              ),
            ),
            const AppGap.md(),
            FilledButton.tonal(
              onPressed: () => unawaited(_pinSection(_selectedSection)),
              child: const Text('固定当前分区'),
            ),
          ],
        ),
      ),
    );
  }

  /// 右栏固定分区页：不再套右栏标题栏，由页面自身页头（PageHeader /
  /// PluginPageShell / 自定义页头）承载，宿主经 [PaneShellScope] 注入
  /// 「移到左屏 / 取消固定 / 退出双屏」，避免副屏双页头。
  Widget _buildDualPinnedPane(NavSectionId pinned) {
    final index = _sectionIndex(pinned);
    if (index < 0) {
      return const SizedBox.shrink();
    }
    final section = kAllNavSections[index];
    if (!section.supportsCompactPane) {
      return _buildUnsupportedCompactPane(section, pinned);
    }
    return PaneShellScope(
      actions: PaneHostActions(
        unpinTooltip: section.placement == PanePlacement.left ? '取消固定' : '关闭',
        onUnpin: _closeRightPane,
        onExitDual: _exitDualScreen,
        onMoveLeft: () => _moveSectionToLeft(pinned),
      ),
      child: _buildSectionPage(section, active: true),
    );
  }

  /// 未声明 compact 能力的分区被固定到右屏时，给出明确提示与一键移到左屏，
  /// 避免把宽屏页面硬塞进 360–460 窄栏导致不可用。
  Widget _buildUnsupportedCompactPane(NavSection section, NavSectionId pinned) {
    final scheme = Theme.of(context).colorScheme;
    return _buildRightPaneShell(
      icon: section.outlinedIcon,
      title: section.title,
      closeTooltip: '取消固定',
      actions: <Widget>[
        IconButton(
          tooltip: '移到左屏',
          iconSize: 17,
          visualDensity: VisualDensity.compact,
          onPressed: () => _moveSectionToLeft(pinned),
          icon: const Icon(Icons.keyboard_tab_rounded),
        ),
      ],
      child: Center(
        key: const ValueKey('dual-pane-compact-unsupported'),
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Icon(
                Icons.vertical_split_outlined,
                size: 34,
                color: scheme.onSurfaceVariant.withValues(alpha: 0.7),
              ),
              const AppGap.md(),
              Text(
                '「${section.title}」暂未适配右屏窄栏',
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: AppTextSizes.title,
                  fontWeight: FontWeight.w700,
                  color: scheme.onSurface,
                ),
              ),
              const AppGap.sm(),
              Text(
                '请移到左屏继续使用，或在左屏进入该分区。',
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: AppTextSizes.small,
                  height: 1.6,
                  color: scheme.onSurfaceVariant,
                ),
              ),
              const AppGap.md(),
              FilledButton.tonal(
                onPressed: () => _moveSectionToLeft(pinned),
                child: const Text('移到左屏'),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// 右栏日历：数据来自日记页同步的 [DiaryCalendarController]。
  Widget _buildDiaryCalendarPane() {
    return _buildRightPaneShell(
      icon: Icons.calendar_month_rounded,
      title: '日历',
      closeTooltip: '关闭',
      child: ListenableBuilder(
        listenable: _diaryCalendar,
        builder: (context, _) {
          final state = _diaryCalendar.state;
          if (state == null) {
            return Center(
              key: const ValueKey('diary-calendar-empty'),
              child: Text(
                '日历加载中…',
                style: TextStyle(
                  fontSize: AppTextSizes.small,
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
            );
          }
          return Padding(
            key: const ValueKey('diary-calendar-pane'),
            padding: const EdgeInsets.all(AppSpacing.md),
            child: DiarySidePanel(
              month: state.month,
              selectedDate: state.selectedDate,
              today: state.today,
              entryDates: state.entryDates,
              reminderDates: state.reminderDates,
              busy: state.busy,
              loading: state.loading,
              onGoToday: state.onGoToday,
              onSelectDate: state.onSelectDate,
              onPreviousMonth: state.onPreviousMonth,
              onNextMonth: state.onNextMonth,
              onAddFiles: state.onAddFiles,
              libraryReferences: state.libraryReferences,
              onOpenLibraryReference: state.onOpenLibraryReference,
              onRemoveLibraryReference: state.onRemoveLibraryReference,
              onPickFromLibrary: state.onPickFromLibrary,
              reminders: state.reminders,
              onAddReminder: state.onAddReminder,
              onOpenReminder: state.onOpenReminder,
              onDeleteReminder: state.onDeleteReminder,
            ),
          );
        },
      ),
    );
  }

  /// 被动折叠提示条：窗口太窄收起了右栏，但内容仍保留，拉宽自动恢复。
  Widget _buildRightCollapsedBanner() {
    final scheme = Theme.of(context).colorScheme;
    final item = _rightItem;
    if (item == null) {
      return const SizedBox.shrink();
    }
    final title = _rightItemTitle(item);
    return Container(
      key: const ValueKey('dual-pane-collapsed-banner'),
      padding: const EdgeInsets.only(left: 12, right: 6),
      decoration: BoxDecoration(
        color: scheme.secondaryContainer.withValues(alpha: 0.55),
        border: Border(
          bottom: BorderSide(
            color: scheme.outlineVariant.withValues(alpha: 0.4),
          ),
        ),
      ),
      child: Row(
        children: [
          Icon(Icons.view_sidebar_outlined, size: 15, color: scheme.primary),
          const AppGap.sm(),
          Expanded(
            child: Text(
              '「$title」在右栏，拉宽窗口自动恢复',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: AppTextSizes.small,
                color: scheme.onSurfaceVariant,
              ),
            ),
          ),
          TextButton(
            key: const ValueKey('dual-pane-collapsed-close'),
            onPressed: _closeRightPane,
            child: const Text('关闭'),
          ),
        ],
      ),
    );
  }

  /// 分组未解锁时的落地页：整组门禁 + 隐私说明，点解锁走统一弹窗
  /// （首次使用会自动切到「设置主密码」引导）。
  Widget _buildGroupLandingPage(NavSectionGroup group) {
    return switch (group.landing) {
      NavSectionGroupLanding.unlock => _buildLockedPanel(
        icon: Icons.lock_outlined,
        title: '${group.label}已锁定',
        message:
            '你的日记、音乐、资料库和备份都只储存在这台终端本地，备份位置由你自己设置。'
            '备份写出前已加密、不保存主密码；即使备份到百度网盘，也是写进你自己的账号，'
            '本软件不会读取，也不会上传到本软件的服务器。'
            '首次使用会在下一步引导你设置主密码，之后输入主密码即可解锁，本次运行内都可查看。',
      ),
      NavSectionGroupLanding.none => const SizedBox.shrink(),
    };
  }

  Widget _buildDashboardPage(bool active) {
    return DashboardPage(
      service: _dashboard,
      isActive: active,
      onOpenManager: _openDashboardManager,
      focusPanelId: _dashboardFocusPanelId,
      onFocusConsumed: () {
        if (mounted) {
          setState(() => _dashboardFocusPanelId = null);
        }
      },
    );
  }

  /// 分区 id → 页面。
  ///
  /// 顺序完全由 [kAllNavSections] 决定，这里只按 id 配对，不按下标；新增
  /// [NavSectionId] 时这个 switch 少一个分支会直接编译报错。
  Widget _buildSectionPage(NavSection section, {required bool active}) {
    // 数据组统一门禁，放在渲染层而不是只在 _selectSection 切换时拦截。
    // 冷启动默认落在日记页、外部文件打开强制切回日记等路径会绕过切换门禁，
    // 只有在这里兜底才能保证未解锁时绝不渲染数据组的真实内容。
    if (section.requiresUnlock && !_unlocked) {
      return _buildLockedPanel(
        icon: section.outlinedIcon,
        title: '${section.title}未解锁',
        message: '个人数据只储存在这台终端本地，备份位置由你自己设置。备份写出前已加密、不保存主密码；即使备份到百度网盘，也是写进你自己的账号，本软件不会读取，也不会上传到本软件的服务器。输入主密码即可解锁，本次运行内都可查看。',
      );
    }
    if (_sectionRequiresAccount(section) && !_signedIn) {
      return _buildAccountLockedPanel(section);
    }
    final passwordRepository = _deps.passwordRepository;
    final backupService = _deps.backupService;
    return switch (section.id) {
      NavSectionId.diary => ExcludeFocus(
        excluding: !active,
        child: WorkspaceView(
          controller: _workspace,
          today: dateOnly(DateTime.now()),
          builder: _buildWorkspaceTab,
          onTabClose: _handleTabClose,
          onCopyPath: _copyTabPath,
          onSaveTab: _saveTab,
          onAddToLibrary: _addPathToLibrary,
          isPathInLibrary: _isPathInLibrary,
        ),
      ),
      NavSectionId.reminders => ExcludeFocus(
        excluding: !active,
        child: ReminderCenterPage(
          reminders: _deps.diaryReminders,
          rules: _deps.attentionRules,
          delivery: _deps.attentionDelivery,
          onPull: _deps.onPullReminders,
          initialTab: _reminderCenterTab,
        ),
      ),
      NavSectionId.files => FilesPage(
        isActive: active,
        onOpenWithPlugin: _openPathWithPlugin,
      ),
      NavSectionId.projects => ProjectsPage(
        repository: _deps.projectRepository,
        onChanged: _markBackupDirty,
        gitStatusService: _deps.gitStatusService,
        account: _account,
        onOpenAccount: _account == null
            ? null
            : () => unawaited(_openAccountDialog()),
        dataDirectory: _deps.dataDirectory,
        isActive: active,
        reminders: _deps.diaryReminders,
      ),
      // 数据组的锁定态已由顶部门禁统一拦截；能走到这里说明已解锁，
      // passwordRepository / backupService 必非空（与主壳的 _unlocked 同源）。
      NavSectionId.vault => AssetsPage(
        repository: passwordRepository!,
        vaultFolderService: _deps.vaultFolderService,
        onChanged: _markBackupDirty,
      ),
      NavSectionId.library => LibraryPage(
        dataDirectory: _deps.dataDirectory,
        isActive: active,
        onChanged: _markBackupDirty,
        onOpenTextFile: (path) => _workspace.openFile(path),
        onOpenWithPlugin: _openPathWithPlugin,
      ),
      NavSectionId.plugins => ToolsPage(
        dataDirectory: _deps.dataDirectory,
        controller: _toolsController,
        account: _account,
      ),
      NavSectionId.apps => AppsPage(
        service: _deps.appManager ?? AppManagerService(_deps.dataDirectory),
        account: _account,
        appCatalog: _deps.appCatalog,
      ),
      NavSectionId.tasks => const TasksPage(),
      NavSectionId.backup => BackupPage(
        service: backupService!,
        isActive: active,
      ),
      NavSectionId.cliAccess => CliAccessPage(
        dataDirectory: _deps.dataDirectory,
        account: _deps.accountController,
      ),
      NavSectionId.dashboard => _buildDashboardPage(active),
      NavSectionId.terminalPlatforms => TerminalPlatformsPage(
        dataDirectory: _deps.dataDirectory,
        // 本机在线判定与派发都读这条共享连接：终端页没连云端时本机也会显灰，
        // 所以要把「云端未连接」的原因直接摆在这一页上，而不是让它冒充离线。
        chatService: _chatService,
        networkSupervisor:
            _hubNetworkSupervisor ?? _deps.networkSupervisorProvider?.call(),
        account: _account,
        onOpenAccount: _account == null
            ? null
            : () => unawaited(_openAccountDialog()),
        // 页面不直接读 AppScope：依赖由主壳从这里注入，保持 screens 不向上依赖。
        appInvocation: _deps.appInvocation,
        // 终端里点开远程应用会话：先选中该群，再切到分身对话，复用同一段会话。
        onOpenComplexTask: (topicId) {
          _chatService?.selectGroup(topicId);
          unawaited(_selectSection(NavSectionId.satelliteDialog));
        },
        isActive: active,
      ),
      NavSectionId.cloud => ChatPage(
        dataDirectory: _deps.dataDirectory,
        isActive: active,
        sharedChatService: _chatService,
        accountController: _account,
        onOpenAccount: () => unawaited(_openAccountDialog()),
        onOpenTerminalPlatforms: () =>
            unawaited(_selectSection(NavSectionId.terminalPlatforms)),
        onOpenApps: () => unawaited(_selectSection(NavSectionId.apps)),
      ),
      NavSectionId.satelliteDialog => ChatPage(
        dataDirectory: _deps.dataDirectory,
        isActive: active,
        sharedChatService: _chatService,
        accountController: _account,
        onOpenAccount: () => unawaited(_openAccountDialog()),
        onOpenTerminalPlatforms: () =>
            unawaited(_selectSection(NavSectionId.terminalPlatforms)),
        onOpenApps: () => unawaited(_selectSection(NavSectionId.apps)),
        satelliteDialog: true,
      ),
      NavSectionId.cloudRooms =>
        _account == null
            ? _buildLockedPanel(
                icon: Icons.groups_outlined,
                title: '账号未接入',
                message: '当前宿主没有注入账号服务，来组团不可用。',
              )
            : GroupHubPage(
                controller: _account!,
                isActive: active,
                serverUrl: _accountServerUrl,
                onGoToAccount: () => unawaited(_openAccountDialog()),
              ),
      NavSectionId.brain => BrainPage(onRequestUnlock: () => _requestUnlock()),
    };
  }

  /// 工作区标签对应的内容：日记页与外部文件。
  Widget _buildWorkspaceTab(WorkspaceTab tab) {
    if (tab.isDiary) {
      final dateKey = tab.dateKey ?? formatDateKey(dateOnly(DateTime.now()));
      final pageKey = _diaryPageKeys.putIfAbsent(
        dateKey,
        () => GlobalKey<DiaryPageState>(),
      );
      return DiaryPage(
        key: pageKey,
        repository: _deps.diaryRepository,
        reminders: _deps.diaryReminders,
        onSaved: _markBackupDirty,
        initialDate: DateTime.parse(dateKey),
        onOpenDate: _openDiaryDate,
        onOpenSegmentAtDate: _openDiarySegmentAtDate,
        onDirtyChanged: (dirty) => _workspace.setDirty(tab.id, dirty),
        sharedMetaDatabase: _diaryMetaDatabase,
        dataDirectory: _deps.dataDirectory,
        calendarController: _diaryCalendar,
        calendarHostedExternally: _calendarHostedExternally,
        isActive: _workspace.activeGroup?.activeTab?.id == tab.id,
      );
    }

    final path = tab.path;
    if (path == null) {
      return const SizedBox.shrink();
    }
    final session = _fileSessions.putIfAbsent(
      path,
      () => FileEditorSession(path),
    );
    return FileViewerPanel(
      key: ValueKey(tab.id),
      session: session,
      showHeader: false,
      onAddToLibrary: _addPathToLibrary,
      isPathInLibrary: _isPathInLibrary,
      onDirtyChanged: (dirty) => _workspace.setDirty(tab.id, dirty),
    );
  }

  /// 日历里选了别的日期：把它作为新的顶层日记标签打开。
  void _openDiaryDate(DateTime date) {
    _workspace.openDiary(formatDateKey(dateOnly(date)));
  }

  /// 从话题时间线/标签工作区跳到某天的某条 Segment。
  void _openDiarySegmentAtDate(String dateKey, String segmentId) {
    _workspace.openDiary(dateKey);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) {
        return;
      }
      _diaryPageKeys[dateKey]?.currentState?.openSegmentById(segmentId);
    });
  }

  /// 关闭标签前处理未保存的修改。
  Future<bool> _handleTabClose(WorkspaceTab tab) async {
    if (tab.isDiary) {
      // 日记由 DiaryPage 自己负责保存（dispose 时 flush），这里直接放行。
      // 缓存的 key 一并清掉，下次打开同一天会建新的页面状态。
      if (tab.dateKey != null) {
        _diaryPageKeys.remove(tab.dateKey);
      }
      return true;
    }
    final session = _fileSessions[tab.path ?? ''];
    if (session == null || !session.isDirty) {
      _releaseSession(tab);
      return true;
    }

    final action = await showDialog<_UnsavedTabAction>(
      context: context,
      builder: (dialogContext) {
        return AlertDialog(
          title: const Text('有未保存的修改'),
          content: Text('${tab.title} 的修改尚未保存，是否先保存？'),
          actions: [
            TextButton(
              onPressed: () =>
                  Navigator.of(dialogContext).pop(_UnsavedTabAction.cancel),
              child: const Text('取消'),
            ),
            TextButton(
              onPressed: () =>
                  Navigator.of(dialogContext).pop(_UnsavedTabAction.discard),
              child: const Text('放弃修改'),
            ),
            FilledButton(
              onPressed: () =>
                  Navigator.of(dialogContext).pop(_UnsavedTabAction.save),
              child: const Text('保存并继续'),
            ),
          ],
        );
      },
    );

    if (!mounted) {
      return false;
    }
    if (_fileSessions[tab.path ?? ''] != session) {
      // 页面在弹窗期间被重建，会话已失效。
      return false;
    }

    switch (action) {
      case _UnsavedTabAction.save:
        final saved = await session.save();
        if (!saved) {
          _showError('保存失败，标签未关闭');
          return false;
        }
      case _UnsavedTabAction.discard:
        break;
      case _UnsavedTabAction.cancel:
      case null:
        return false;
    }
    _releaseSession(tab);
    return true;
  }

  /// 标签关闭后释放对应的文件会话。
  void _releaseSession(WorkspaceTab tab) {
    final path = tab.path;
    if (path == null) {
      return;
    }
    final session = _fileSessions.remove(path);
    if (session == null) {
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) => session.dispose());
  }

  Future<void> _saveTab(WorkspaceTab tab) async {
    final path = tab.path;
    if (path == null) {
      return;
    }
    final session = _fileSessions[path];
    if (session == null) {
      return;
    }
    final saved = await session.save();
    if (!saved) {
      _showError('保存失败：${session.lastError ?? '未知错误'}');
    }
  }

  void _copyTabPath(WorkspaceTab tab) {
    final path = tab.path;
    if (path == null) {
      return;
    }
    unawaited(
      Clipboard.setData(ClipboardData(text: path))
          .then((_) => _showMessage('已复制路径：$path')),
    );
  }

  /// 判断一个外部文件是否已经在资料库里。
  Future<bool> _isPathInLibrary(String path) async {
    try {
      final library = LibraryService.sharedFor(_deps.dataDirectory);
      return await library.containsPath(path);
    } catch (error, stackTrace) {
      AppLogger.instance.warn(
        'Library',
        '判断是否已在资料库失败：$path',
        error: error,
        stackTrace: stackTrace,
      );
      return false;
    }
  }

  /// 把工作区里打开的文件加入资料库。
  ///
  /// 目标分类由全局后缀规则决定；与资料库页「导入文件」共用同一条导入链路：
  /// 复制去重，不移动原文件。
  Future<void> _addPathToLibrary(String path) async {
    try {
      final result = await LibraryService.sharedFor(_deps.dataDirectory)
          .importPaths([path]);
      if (!mounted) {
        return;
      }
      final label = result.items.isEmpty
          ? '资料库'
          : result.items.first.bucket.label;
      if (result.added > 0) {
        _markBackupDirty();
        _showMessage('已加入$label：${p.basename(path)}');
      } else if (result.duplicates > 0) {
        _showMessage('已在$label中：${p.basename(path)}');
      } else if (result.failed > 0) {
        _showError('加入资料库失败：${p.basename(path)}');
      } else {
        _showMessage(result.summaryText);
      }
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Library',
        '加入资料库失败：$path',
        error: error,
        stackTrace: stackTrace,
      );
      _showError('加入资料库失败：$error');
    }
  }

  Future<void> _revealOpenedFile(String? path) async {
    if (path == null || !mounted) {
      return;
    }
    await _selectSection(NavSectionId.diary);
    if (!mounted) {
      return;
    }
    _showMessage('已打开：${p.basename(path)}');
  }

  /// 用插件注册的打开方式打开文件：切到插件分区并把路径与动作透传给插件页。
  Future<void> _openPathWithPlugin(
    PluginFileOpenOpener opener,
    String path,
  ) async {
    final hostEligibility = PluginHostEligibility.current;
    if (!hostEligibility.allowed) {
      _showMessage(hostEligibility.message);
      return;
    }
    await _selectSection(NavSectionId.plugins);
    if (!mounted) {
      return;
    }
    _toolsController.openPlugin(
      opener.pluginId,
      params: <String, Object?>{
        'openPath': path,
        'openAction': opener.action,
        'openOpenerId': opener.id,
      },
    );
  }

  Future<void> _dispatchQuickTool(QuickTool tool) async {
    if (!tool.available) {
      final reason = tool.unavailableReason.trim();
      _showMessage(
        reason.isEmpty
            ? '快捷入口「${tool.label}」当前不可用'
            : '快捷入口「${tool.label}」当前不可用：$reason',
      );
      return;
    }
    switch (tool.kind) {
      case QuickToolKind.script:
        await _runScriptTool(tool);
      case QuickToolKind.opencodeCleaner:
        await _openOpencodeCleaner();
      case QuickToolKind.plugin:
        await _openPluginQuickTool(tool);
      case QuickToolKind.section:
        await _openSectionQuickTool(tool);
      case QuickToolKind.dualScreen:
        _toggleDualScreen();
      case QuickToolKind.screenshot:
        await _takeScreenshotQuickTool();
    }
  }

  /// 快捷入口「截图」：截整屏 → 选区浮层 → 存进资料库根目录或复制到剪贴板。
  Future<void> _takeScreenshotQuickTool() async {
    if (_capturingScreenshot) {
      _showMessage('正在截图，请先完成当前选区');
      return;
    }
    _capturingScreenshot = true;
    try {
      final outcome = await captureScreenshotToLibrary(
        context: context,
        screenCapture: const ScreenCaptureService(),
        library: LibraryService.sharedFor(_deps.dataDirectory),
      );
      if (!mounted) {
        return;
      }
      if (outcome.savedToLibrary) {
        _markBackupDirty();
      }
    } finally {
      _capturingScreenshot = false;
    }
  }

  /// 内置分区快捷入口：按稳定 id 跳转，找不到时给出可读提示。
  Future<void> _openSectionQuickTool(QuickTool tool) async {
    final raw = tool.sectionId;
    final section = raw == null ? null : navSectionIdByName(raw);
    if (section == null) {
      _showMessage('快捷入口「${tool.label}」指向的分区不存在');
      return;
    }
    await _selectSection(section);
  }

  /// 快捷入口「双屏」：默认开启，点击切换退出/重新开启。
  void _toggleDualScreen() {
    if (_dualMode) {
      _exitDualScreen();
      return;
    }
    if (MediaQuery.sizeOf(context).width < _dualMinWindowWidth) {
      _showMessage('窗口太窄，先拉宽窗口再开启双屏');
      return;
    }
    setState(() {
      _pane.enableDual(
        _selectedSection == NavSectionId.diary
            ? const DiaryCalendarPaneItem()
            : null,
      );
    });
    _showMessage('双屏已开启：拖动左侧分区到右屏固定');
  }

  /// 退出双屏：右栏整体隐藏，右栏内容随之关闭（主动关闭语义）。
  void _exitDualScreen() {
    setState(_pane.exitDual);
    _stopHiddenPluginRuntime();
    _showMessage('已退出双屏');
  }

  /// 主动关闭右栏当前内容：回到空态，双屏保持开启。
  void _closeRightPane() {
    if (_rightItem == null) {
      return;
    }
    setState(_pane.closeRight);
    _stopHiddenPluginRuntime();
  }

  /// 把分区固定到右栏（拖拽/「固定当前分区」）；固定的是当前分区时左栏回退。
  Future<void> _pinSection(NavSectionId id) async {
    if (!await _ensureSectionAccess(id) || !mounted) {
      return;
    }
    final index = _sectionIndex(id);
    if (index < 0) {
      return;
    }
    var leftIndex = _selectedIndex;
    if (leftIndex == index) {
      leftIndex = _fallbackSectionIndexExcluding(index);
    }
    _visitedSections.add(id);
    if (leftIndex >= 0) {
      _visitedSections.add(kAllNavSections[leftIndex].id);
    }
    setState(() {
      _pane.openSectionInRight(id);
      if (leftIndex >= 0) {
        _selectedIndex = leftIndex;
      }
    });
    _stopHiddenPluginRuntime();
  }

  /// 把右栏分区移到左屏：左右内容交换。左栏当前分区若不具备 compact 形态，
  /// 不把它塞进右屏窄栏，右栏回到空态（日记例外，回到日记日历）。
  void _moveSectionToLeft(NavSectionId id) {
    final index = _sectionIndex(id);
    if (index < 0) {
      return;
    }
    final previousLeft = _selectedSection;
    _pane.leftDockedSections.add(id);
    _visitedSections.add(id);
    _previousSectionIndex = _selectedIndex;
    setState(() {
      _selectedIndex = index;
      if (previousLeft != id) {
        _pane.leftDockedSections.remove(previousLeft);
      }
      _pane.setRightItem(
        _pane.rightItemAfterMoveLeft(movedId: id, previousLeftId: previousLeft),
      );
    });
    _stopHiddenPluginRuntime();
  }

  /// 左栏回退目标：优先上一次选中的分区，其次第一个与固定项不同的分区。
  int _fallbackSectionIndexExcluding(int pinnedIndex) {
    final previous = _previousSectionIndex;
    if (previous >= 0 &&
        previous < kAllNavSections.length &&
        previous != pinnedIndex) {
      return previous;
    }
    for (var index = 0; index < kAllNavSections.length; index++) {
      if (index != pinnedIndex) {
        return index;
      }
    }
    return -1;
  }

  Future<void> _runScriptTool(QuickTool tool) async {
    late final ScriptRun run;
    try {
      run = await _quickTools.runScript(tool);
    } on ScriptException catch (error, stackTrace) {
      AppLogger.instance.error(
        'Home',
        '脚本运行失败：${tool.label}',
        error: error,
        stackTrace: stackTrace,
      );
      _showError(error.message);
      return;
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Home',
        '启动脚本失败：${tool.label}',
        error: error,
        stackTrace: stackTrace,
      );
      _showError('启动脚本失败：$error');
      return;
    }
    if (!tool.runInBackground) {
      if (!mounted) {
        return;
      }
      _notifiedRunIds.add(run.id);
      await showQuickToolRunDialog(context, _quickTools, run);
      return;
    }
    _showMessage('${tool.label} 已在后台运行，可在左侧「任务」或 设置 → 运行记录 查看状态');
  }

  Future<void> _openOpencodeCleaner() async {
    if (!PluginHostEligibility.current.allowed) {
      _showMessage(PluginHostEligibility.current.message);
      return;
    }
    const pluginId = OpencodeQuotaService.marketPluginId;
    final catalog = PluginCatalogService.instance;
    await catalog.load(dataDirectory: _deps.dataDirectory);
    if (!mounted) {
      return;
    }
    final entry = catalog.entryFor(pluginId);
    if (entry == null) {
      _showMessage('请先在插件市场安装「OpenCode 额度」');
      return;
    }
    if (!entry.usable) {
      _showMessage(
        entry.disabledReason.isEmpty
            ? '「OpenCode 额度」当前不可用'
            : '「OpenCode 额度」不可用：${entry.disabledReason}',
      );
      return;
    }
    await _selectSection(NavSectionId.plugins);
    if (!mounted) {
      return;
    }
    _toolsController.openPlugin(pluginId);
  }

  Future<void> _openPluginQuickTool(QuickTool tool) async {
    final hostEligibility = PluginHostEligibility.current;
    if (!hostEligibility.allowed) {
      _showMessage(hostEligibility.message);
      return;
    }
    final pluginId = tool.pluginId;
    if (pluginId == null || pluginId.isEmpty) {
      _showMessage('该快捷入口未绑定插件');
      return;
    }
    final plugin = PluginRegistry.byId(pluginId);
    if (plugin == null) {
      // 随包分发/市场安装的声明式插件没有 AppPlugin 绑定，交给插件页
      // 按统一目录打开；未安装时插件页会提示，不会回退到旧 Dart 页面。
      await _selectSection(NavSectionId.plugins);
      if (!mounted) {
        return;
      }
      _toolsController.openPlugin(pluginId);
      return;
    }
    if (!plugin.supports(
      currentTerminalRole(),
      currentTerminalPlatform()?.id,
    )) {
      _showMessage('「${plugin.title}」不支持当前终端或平台');
      return;
    }
    if (plugin.buildPage != null) {
      await _selectSection(NavSectionId.plugins);
      if (!mounted) {
        return;
      }
      _toolsController.openPlugin(pluginId);
      return;
    }
    final configure = plugin.configure;
    if (configure != null) {
      await configure(context);
      return;
    }
    await plugin.activate?.call(context);
  }

  void _openQuickToolRuns() {
    unawaited(showQuickToolRunsDialog(context, _quickTools));
  }

  void _openQuickToolsManager() {
    unawaited(showQuickToolsManagerDialog(context, _quickTools));
  }

  void _openDashboardManager() {
    unawaited(showDashboardManagerDialog(context, _dashboard));
  }

  /// 托盘「待确认提醒」入口：优先定位到还有待确认内容的那一块。
  Future<void> _openAttentionCenter() async {
    if (!mounted) {
      return;
    }
    final hasReminders = (_deps.diaryReminders?.unconfirmedCount ?? 0) > 0;
    final hasAttention = (_deps.attentionDelivery?.pendingCount ?? 0) > 0;
    // 有待确认内容就直接落到「待确认」，否则看「未来」。
    setState(() => _reminderCenterTab = hasReminders || hasAttention ? 1 : 0);
    await _selectSection(NavSectionId.reminders);
  }

  /// 顶部面板点击：切到数据大盘并让目标卡片滚动到可见区域。
  Future<void> _openDashboardPanel(String panelId) async {
    if (!mounted) {
      return;
    }
    setState(() => _dashboardFocusPanelId = panelId);
    await _selectSection(NavSectionId.dashboard);
  }

  /// 顶部提醒横幅：数据来自提醒服务的应用内通知队列。
  Widget _buildDiaryReminderBanner() {
    final service = _deps.diaryReminders;
    if (service == null) {
      return const SizedBox.shrink();
    }
    return ReminderBanner(
      service: service,
      onOpen: (notice) => unawaited(_openReminderFromBanner(notice)),
    );
  }

  /// 点击横幅：关闭该条横幅，切到信息页并打开这条信息的详情。
  ///
  /// 待确认的（到点/通知）落到「待确认」页签；提前提醒落到「未来」页签；
  /// 汇总横幅（启动补偿）不指向具体一条，直接落到「待确认」列表。
  Future<void> _openReminderFromBanner(DiaryReminderNotice notice) async {
    final service = _deps.diaryReminders;
    if (service == null) {
      return;
    }
    service.dismissNotice(notice.id);
    final reminder = notice.reminder;
    final now = DateTime.now();
    final awaiting =
        notice.isSummary ||
        reminder.isAwaitingAck ||
        (!reminder.isNotice &&
            !reminder.isDone &&
            !reminder.scheduledAt.isAfter(now));
    setState(() => _reminderCenterTab = awaiting ? 1 : 0);
    await _selectSection(NavSectionId.reminders);
    if (!mounted || notice.isSummary) {
      return;
    }
    ReminderListItem resolveItem() {
      final latest =
          service.reminders
              .where((item) => item.id == reminder.id)
              .firstOrNull ??
          reminder;
      return reminderListItemFromReminder(
        latest,
        _deps.attentionDelivery?.preferences,
        DateTime.now(),
      );
    }

    await showReminderDetail(
      context,
      item: resolveItem(),
      reminders: service,
      rules: _deps.attentionRules,
      delivery: _deps.attentionDelivery,
      dashboard: DashboardService.instance,
      resolveItem: resolveItem,
    );
  }

  void _showMessage(String message) {
    if (!mounted) {
      return;
    }
    context.showAppMessage(message);
  }

  /// 失败提示。走包装方法而不是直接用 context，避免跨 await 使用 BuildContext。
  void _showError(String message) {
    if (!mounted) {
      return;
    }
    context.showAppError(message);
  }

  Future<void> _handleGlobalDrop(DropDoneDetails details) async {
    // 音频文件不进文件查看器：统一加入资料库（不复制原文件位置之外的任何宿主专属概念）。
    final audioPaths = <String>[
      for (final item in details.files)
        if (item.path.isNotEmpty &&
            LibraryMediaTypes.kindForPath(item.path) == LibraryMediaKind.audio)
          item.path,
    ];
    if (audioPaths.isNotEmpty) {
      await _importAudioDrops(audioPaths);
      return;
    }

    if (details.files.length != 1) {
      _showMessage('一次只能拖入一个文件');
      return;
    }

    final item = details.files.single;
    if (item is DropItemDirectory) {
      _showMessage('该文件无法打开：不支持文件夹');
      return;
    }
    if (item.path.isEmpty) {
      _showMessage('该文件无法打开：无法读取文件路径');
      return;
    }

    if (!mounted) {
      return;
    }
    await _revealOpenedFile(
      await openFileAtPath(context, item.path, controller: _workspace),
    );
  }

  /// 把拖进来的音频文件加入资料库（通用资料库导入，不区分宿主/插件归属）。
  Future<void> _importAudioDrops(List<String> paths) async {
    try {
      final result = await LibraryService.sharedFor(_deps.dataDirectory)
          .importPaths(paths);
      if (!mounted) {
        return;
      }
      final duplicateNote = result.duplicates > 0
          ? '，跳过重复 ${result.duplicates} 首'
          : '';
      _showMessage(
        result.added > 0
            ? '已加入资料库 ${result.added} 首$duplicateNote'
            : '这些音频已经在资料库里了',
      );
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Home',
        '加入资料库失败',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        _showError('加入资料库失败：$error');
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final mainBackgroundBottom = Color.lerp(
      scheme.surface,
      AppSurfaces.panel(scheme),
      0.45,
    )!;
    return WorkspaceScope(
      controller: _workspace,
      child: CallbackShortcuts(
        bindings: _globalShortcutBindings(),
        child: Focus(
          autofocus: true,
          child: DropTarget(
            onDragEntered: (_) => setState(() => _dragging = true),
            onDragExited: (_) => setState(() => _dragging = false),
            onDragDone: (details) {
              setState(() => _dragging = false);
              unawaited(_handleGlobalDrop(details));
            },
            child: Stack(
              fit: StackFit.expand,
              children: [
                Scaffold(
                  backgroundColor: scheme.surface,
                  body: DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight,
                        colors: <Color>[scheme.surface, mainBackgroundBottom],
                      ),
                    ),
                    child: Row(
                      children: [
                        _buildSidebar(),
                        Expanded(
                          child: Column(
                            children: [
                              VaultShareBanner(
                                onManage: () => unawaited(
                                  showVaultCliAccessDialog(
                                    context,
                                    dataDirectory: _deps.dataDirectory,
                                  ),
                                ),
                              ),
                              ListenableBuilder(
                                listenable: _topBarListenable,
                                builder: (context, _) {
                                  final hubController =
                                      _chatService is HubPairingController
                                      ? _chatService as HubPairingController
                                      : null;
                                  final indicators = buildHomeTopBarIndicators(
                                    onRequestUnlock: _requestUnlock,
                                    onOpenSettings: () =>
                                        unawaited(_openLlmSettings()),
                                    onOpenVault: () => unawaited(
                                      _selectSection(NavSectionId.vault),
                                    ),
                                    onOpenChat: () => unawaited(
                                      _selectSection(NavSectionId.cloud),
                                    ),
                                    onOpenHub: () => unawaited(
                                      _selectSection(
                                        NavSectionId.terminalPlatforms,
                                      ),
                                    ),
                                    onOpenReminders: () => unawaited(
                                      _selectSection(NavSectionId.reminders),
                                    ),
                                    onOpenTasks: () => unawaited(
                                      _selectSection(NavSectionId.tasks),
                                    ),
                                    hubEnabled: _deps.hubEnabled,
                                    hubController: hubController,
                                  );
                                  return QuickToolsBar(
                                    tools: _quickTools.tools,
                                    runningCount: _quickTools.runningCount,
                                    activeSectionId: _selectedSection,
                                    onToolTap: (tool) =>
                                        unawaited(_dispatchQuickTool(tool)),
                                    onOpenRuns: _openQuickToolRuns,
                                    countIndicators: indicators.countIndicators,
                                    statusIndicators:
                                        indicators.statusIndicators,
                                  );
                                },
                              ),
                              if (_deps.hubEnabled &&
                                  _chatService is HubChatController)
                                Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: AppSpacing.md,
                                  ),
                                  child: HubServiceBanner(
                                    controller:
                                        _chatService as HubChatController,
                                    onOpenTerminal: () => unawaited(
                                      _selectSection(
                                        NavSectionId.terminalPlatforms,
                                      ),
                                    ),
                                  ),
                                ),
                              DashboardHomePanel(
                                service: _dashboard,
                                onOpenPanel: _openDashboardPanel,
                              ),
                              if (_rightPaneCollapsed)
                                _buildRightCollapsedBanner(),
                              Expanded(child: _buildMainArea(context)),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                // 提醒提示条走底部浮层，不再插在 Column 顶部把页面挤下去。
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 0,
                  child: _buildDiaryReminderBanner(),
                ),
                if (_attentionDelivery != null)
                  AttentionHost(delivery: _attentionDelivery!),
                if (_chatService != null)
                  PendingConfirmHost(
                    controller: _chatService,
                    dataDirectory: _deps.dataDirectory,
                  ),
                if (_dragging) const ProjectDropOverlay(),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
