import 'dart:async';
import 'dart:io';
import 'dart:ui' show PlatformDispatcher, Rect;

import 'package:lgroup_chat_core/lgroup_chat_core.dart' show ChatClientInfo;
import 'package:lgroup_app_kit/services/ctl/ctl_command_registry.dart'
    show CtlCommand;
import 'package:lgroup_module_core/lgroup_module_core.dart'
    show ReminderRuleRepository;
import 'package:lgroup_reminder_core/lgroup_reminder_core.dart' as core;
import 'package:flutter/foundation.dart' show kDebugMode;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'app.dart';
import 'composition/dashboard_catalog.dart';
import 'composition/plugin_dashboard_bridge.dart';
import 'composition/vision_catalog.dart';

import 'package:lgroup_app_kit/core/app_feedback.dart';
import 'package:lgroup_app_kit/core/app_info.dart';
import 'package:lgroup_app_kit/core/app_lifecycle_tracker.dart';
import 'package:lgroup_app_kit/core/app_logger.dart';
import 'package:lgroup_app_kit/core/editor_context_menu_registry.dart';
import 'package:lgroup_app_kit/core/internal_reminder_api.dart';
import 'package:lgroup_app_kit/core/reminder_sources.dart';
import 'package:lgroup_app_kit/core/secret_protector.dart';
import 'package:lgroup_app_kit/models/chat_models.dart' show ChatPrimaryState;

import 'screens/satellite_mode_console.dart';

import 'package:lgroup_app_kit/data/core_reminder_repository.dart';
import 'package:lgroup_app_kit/data/editor_preferences.dart';
import 'package:lgroup_app_kit/data/reminder_repository.dart';
import 'package:lgroup_app_kit/widgets/project_drop_overlay.dart';
import 'package:lgroup_app_kit/data/agent_memory_store.dart';
import 'package:lgroup_app_kit/data/project_memory_store.dart';
import 'package:lgroup_app_kit/data/app_config.dart';
import 'package:lgroup_app_kit/data/app_paths.dart';
import 'package:lgroup_app_kit/data/diary_repository.dart';
import 'package:lgroup_app_kit/modules/dashboard/application/attention_delivery.dart';
import 'package:lgroup_app_kit/modules/dashboard/application/custom_vision_point_service.dart';
import 'package:lgroup_app_kit/modules/dashboard/application/dashboard_service.dart';
import 'package:lgroup_app_kit/modules/dashboard/application/attention_rule_service.dart';
import 'package:lgroup_app_kit/modules/dashboard/application/reminder_service.dart';
import 'package:lgroup_app_kit/modules/dashboard/domain/reminder_delivery_mapping.dart';
import 'package:lgroup_app_kit/modules/dashboard/data/attention_rule_store.dart';
import 'package:lgroup_app_kit/modules/dashboard/data/reminder_preferences_store.dart';
import 'package:lgroup_app_kit/modules/task/runtime/task_manager.dart';
import 'package:lgroup_app_kit/modules/task/scheduler/task_scheduler.dart';
import 'package:lgroup_app_kit/services/automation/task_scheduler.dart';
import 'package:lgroup_app_kit/services/backup/auto_backup_scheduler.dart';
import 'package:lgroup_app_kit/services/metrics/builtin_metrics.dart';
import 'package:lgroup_calendar_core/lgroup_calendar_core.dart';
import 'package:lgroup_app_kit/services/calendar/workday_calendar_service.dart';
import 'package:lgroup_app_kit/services/calendar/workday_capability_service.dart';
import 'package:lgroup_app_kit/services/calendar/workday_local_collector.dart';
import 'package:lgroup_app_kit/services/chat/chat_server_url.dart';
import 'package:lgroup_app_kit/services/chat/bot_capability_settings.dart';
import 'package:lgroup_app_kit/services/chat/bot_capabilities.dart';
import 'package:lgroup_app_kit/services/chat/bot_write_policy.dart';
import 'package:lgroup_app_kit/services/chat/launch_targets.dart';
import 'package:lgroup_app_kit/services/chat/chat_credentials_store.dart';
import 'package:lgroup_app_kit/services/chat/chat_message_attention.dart';
import 'package:lgroup_app_kit/services/chat/device_identity.dart';
import 'package:lgroup_app_kit/services/chat/pairing_service.dart';
import 'package:lgroup_app_kit/services/chat/remote_bot_agent.dart';
import 'package:lgroup_app_kit/services/cloudflare/owner_bootstrap_service.dart';
import 'package:lgroup_app_kit/services/apps/app_catalog_store.dart';
import 'package:lgroup_app_kit/services/components/browser_window_service.dart';
import 'package:lgroup_app_kit/services/components/cef_browser_bridge.dart';
import 'package:lgroup_app_kit/services/components/media_provider_service.dart';
import 'package:lgroup_app_kit/widgets/browser/browser_provider_chooser.dart';
import 'package:lgroup_app_kit/widgets/media_provider_chooser.dart';
import 'package:lgroup_app_kit/widgets/browser/browser_window.dart';
import 'package:lgroup_app_kit/services/apps/app_config_sync_service.dart';
import 'package:lgroup_app_kit/services/apps/app_invocation_service.dart';
import 'package:lgroup_app_kit/services/plugins/plugin_extension_sync.dart';
import 'package:lgroup_app_kit/services/apps/app_manager_service.dart';
import 'package:lgroup_app_kit/services/data_query/data_query_executor.dart';
import 'package:lgroup_app_kit/services/data_query/diary_query_executor.dart';
import 'package:lgroup_app_kit/services/data_query/terminal_set_authorizer.dart';
import 'package:lgroup_app_kit/services/desktop_notification_service.dart';
import 'package:lgroup_app_kit/services/device_task_registry.dart';
import 'package:lgroup_app_kit/services/file_association_service.dart';
import 'package:lgroup_app_kit/services/hub/hub_startup_policy.dart';
import 'package:lgroup_app_kit/services/llm/llm_trace.dart';
import 'package:lgroup_app_kit/services/plugins/bookmark_service.dart';
import 'package:lgroup_app_kit/services/plugins/plugin_catalog_service.dart';
import 'package:lgroup_plugin_engine/lgroup_plugin_engine.dart';
import 'package:lgroup_app_kit/services/file_open_registry.dart';
import 'package:lgroup_app_kit/services/reminder_core_migration.dart';
import 'package:lgroup_app_kit/services/reminder_inbox.dart';
import 'package:lgroup_app_kit/services/reminder_sound_service.dart';
import 'package:lgroup_app_kit/services/ctl/app_screenshot_service.dart';
import 'package:lgroup_app_kit/services/ctl/data_ctl_commands.dart';
import 'package:lgroup_app_kit/services/ctl/debug_ctl_commands.dart';
import 'package:lgroup_app_kit/services/ctl/hub_ctl_commands.dart';
import 'package:lgroup_app_kit/services/ctl/primary_ctl_service.dart';
import 'package:lgroup_app_kit/services/single_instance_service.dart';
import 'package:lgroup_app_kit/services/startup_service.dart';
import 'package:lgroup_app_kit/services/tray_service.dart';

/// 法定工作日数据包的分发地址：与登录同一套服务端，路径固定。
///
/// 服务端还没上线该端点时请求会 404；同步按周重试，不影响本机数据。
Future<Uri?> _workdayPackageEndpoint(Directory dataDirectory) async {
  try {
    final server = await resolveChatServerUrl(dataDirectory: dataDirectory);
    if (server.isEmpty) {
      return null;
    }
    final base = server.endsWith('/')
        ? server.substring(0, server.length - 1)
        : server;
    return Uri.parse('$base/api/calendar/cn-workdays');
  } catch (_) {
    return null;
  }
}

Future<void> main(List<String> args) async {
  await runZonedGuarded(() => _bootstrap(args), (error, stackTrace) {
    AppLogger.instance.error(
      'Zone',
      '未捕获的启动/异步异常',
      error: error,
      stackTrace: stackTrace,
    );
    stderr.writeln('[LGroup] 未捕获异常：$error');
  });
}

Future<void> _bootstrap(List<String> args) async {
  WidgetsFlutterBinding.ensureInitialized();
  ChatClientInfo.configureForCurrentHost(
    name: 'lgroup-desktop',
    version: AppInfo.clientVersion,
  );
  AppLifecycleTracker.instance.attach();
  BrowserWindowLaunch.launcher = InAppBrowserWindowLauncher();
  final cefBridge = ProcessCefBrowserBridge();
  BrowserCefLaunch.bridge = cefBridge;
  BrowserCefLaunch.launcher = CefBrowserWindowLauncher(bridge: cefBridge);
  BrowserProviderChoice.chooser = InAppBrowserProviderChooser();
  MediaProviderChoice.chooser = InAppMediaProviderChooser();
  // macOS 的密钥需要先拿到钥匙串主密钥，之后读配置才能解密。
  await SecretProtector.initialize();
  _registerMacChannels();
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  // 从命令行带进来的文件，通常是资源管理器里「用 LGroup 打开」触发的。
  final launchFiles = SingleInstanceService.parseFileArguments(
    args,
    ignored: {StartupService.autostartArgument},
  );
  // 开机自启是静默启动：窗口不进前台。这个判断必须在提醒服务初始化之前
  // 就让托盘知道，启动补偿的提醒才能按「后台」投递（托盘 + 系统通知）。
  final startHidden = args.contains(StartupService.autostartArgument);
  TrayService.instance.launchHidden = startHidden;

  // 单实例：已经有实例在运行时，把文件路径转发过去并退出。
  final singleInstance = SingleInstanceService.instance;
  // 主实例收到任何一次启动请求都要把隐藏在托盘的窗口显示出来，包括点击
  // 任务栏固定图标这种不带文件的启动。必须在监听端口开启前登记，否则启动
  // 瞬间到达的请求会被漏掉。
  singleInstance.setActivationHandler(() {
    unawaited(TrayService.instance.showWindow());
  });

  var isPrimary = await singleInstance.tryStartPrimary();
  if (!isPrimary) {
    // 窗口激活与 IPC 转发彻底解耦：先把主窗口拉回前台，用户立刻能看到界面，
    // 转发文件、日志等后续动作再慢慢做。C++ runner 在引擎启动前已做过一次，
    // 这里是幂等的双保险（带文件参数启动、或 C++ 没找到窗口时会走到这里）。
    final activated = await SingleInstanceService.activateRunningWindow();

    // 次实例会提前退出，日志系统还没初始化；这里只解析配置里的数据目录，
    // 不走 AppPaths.resolve()，避免触发它的数据迁移逻辑。
    try {
      final configured = await AppConfig.instance.readDataDirectory();
      await AppLogger.instance.init(
        configured == null
            ? AppConfig.instance.defaultDataDirectory
            : Directory(configured),
      );
    } catch (_) {
      // 日志初始化失败不影响转发。
    }

    final forwarded = await singleInstance.forwardToRunning(launchFiles);
    if (forwarded || activated) {
      AppLogger.instance.info(
        'Instance',
        forwarded ? '启动请求已转发给运行中的实例' : '转发失败，已直接激活已有窗口',
      );
      exit(0);
    }
    // 连窗口都找不到，多半是上次异常退出留下的残留锁，清理后继续正常启动。
    AppLogger.instance.warn('Instance', '未找到运行中的实例，清理残留锁后重新启动');
    isPrimary = await singleInstance.retryAfterStaleLock();
    if (!isPrimary) {
      AppLogger.instance.error('Instance', '单实例锁仍被占用，本次启动结束');
      exit(0);
    }
  }

  final paths = await AppPaths.resolve();
  if (!AppLogger.instance.isReady) {
    await AppLogger.instance.init(paths.dataDirectory);
  }
  var hubEnabled = true;
  try {
    final migrated = await AppConfig.instance.ensureHubEnabledMigrated();
    if (migrated) {
      AppLogger.instance.info('Hub', '旧配置未显式设置 hub.enabled，已迁移为默认开启 Hub 模式');
    }
  } catch (error, stackTrace) {
    AppLogger.instance.warn(
      'Hub',
      '迁移 hub.enabled 默认值失败，按当前配置继续',
      error: error,
      stackTrace: stackTrace,
    );
  }
  try {
    hubEnabled = await AppConfig.instance.readHubEnabled();
  } catch (error, stackTrace) {
    hubEnabled = true;
    AppLogger.instance.warn(
      'Hub',
      '读取 hub.enabled 失败，按默认开启 Hub 模式处理',
      error: error,
      stackTrace: stackTrace,
    );
  }
  final startupPolicy = HubStartupPolicy(hubEnabled: hubEnabled);
  AppLogger.instance.info(
    'Hub',
    hubEnabled ? '主终端模式：Hub（本地主终端服务）' : '主终端模式：兼容旧云端 Room（hub.enabled=false）',
  );
  // 聊天消息提醒：常驻连接到达的新消息在它这里合并成「提示音 + 托盘闪烁」。
  // 必须在建 `RemoteBotAgent` 之前绑定：合并连接一建好就可能收到消息。
  await ChatMessageAttention.instance.bind(paths.dataDirectory);
  // 大模型配置：把旧的单份配置一次性复制到两个内置 agent。锁箱也能迁移
  // （复制的是密文），失败只记日志，不阻塞启动。
  try {
    await AppConfig.instance.ensureLlmAgentsMigrated();
  } catch (error, stackTrace) {
    AppLogger.instance.warn(
      'Config',
      '大模型 agent 配置迁移失败，按旧配置继续',
      error: error,
      stackTrace: stackTrace,
    );
  }
  // 错误处理必须在其余启动步骤之前挂好：后面的配置、数据库、网络初始化
  // 任何一个抛异常，都要能落到日志里。
  _installErrorHandlers();
  // 主终端所有权只需输入一次管理员口令：启动时自动核对 owner，
  // 服务器明确未认领才补 claim，已认领给别的终端不抢占。属于可选云端基础设施：
  // 失败只记日志，不阻塞 Hub 或本地启动。
  if (startupPolicy.startOptionalCloudInfra) {
    unawaited(
      runOptionalCloudInfra(
        () =>
            OwnerBootstrapService(dataDirectory: paths.dataDirectory)
                .ensureOwner()
                .then((_) {}),
        onError: (error, stackTrace) => AppLogger.instance.warn(
          'OwnerBootstrap',
          '启动时核对主终端归属失败（可选云端基础设施，已忽略）',
          error: error,
          stackTrace: stackTrace,
        ),
      ),
    );
  }
  // 大模型请求记录落在日志目录，重启后仍能在插件页翻看上一次的 prompt。
  await LlmTraceStore.instance.init(paths.dataDirectory);
  // 设备能力开关：决定这台设备愿意接哪些只读/写动作，关闭的能力不会上报。
  await BotCapabilitySettings.instance.init(paths.dataDirectory);
  // 写操作信任策略：决定哪些远程写操作可以免确认，默认每次都确认。
  await BotWritePolicy.instance.init(paths.dataDirectory);
  // 可启动程序白名单：远程助手只能启动这里登记的程序。
  await LaunchTargetStore.instance.init(paths.dataDirectory);
  // 书签随数据目录走，启动、切换目录与恢复后都需要重新绑定并读取。
  await BookmarkService.instance.configure(paths.dataDirectory);
  await EditorPreferences.instance.load();
  await FileOpenRegistry.loadCapabilityExtensions();
  AppLogger.instance.info(
    'App',
    'LGroup ${AppInfo.versionLabel} 启动，数据目录：${paths.dataDirectory.path}',
  );

  // 通用任务调度器：提醒、拉取型面板刷新等离散到点动作都注册到这里，
  // 由它统一分发并写执行记录。业务数据仍由各模块自己持久化。
  final taskScheduler = TaskScheduler.instance;

  // 本机设备标识：新建提醒 / 条件规则默认绑定创建它的设备（runOn.one）。
  final deviceIdentity = await DeviceIdentityService(paths.dataDirectory)
      .loadOrCreate();

  // 提醒的事实来源在提醒中心内核（纯 Dart，与 `remind` CLI 共用同一份 JSON 存储）。
  // 首次启动把旧的 SQLite 提醒搬过来；迁移失败时退回 SQLite，宁可旧路径也不丢数据。
  final reminderStore = core.ReminderStore(
    core.ReminderStore.defaultFile(paths.dataDirectory.path),
  );
  final reminderCenter = core.ReminderCenter(store: reminderStore);
  final migrated = await migrateRemindersToCore(
    diaryDirectory: paths.diaryDirectory,
    center: reminderCenter,
  );

  // 切换数据目录时按新目录重建内核存储（旧路径不能继续写）。
  Future<ReminderRepository?> openReminderRepository(
    Directory diaryDirectory,
  ) async {
    final dataDirectory = diaryDirectory.parent;
    final center = core.ReminderCenter(
      store: core.ReminderStore(
        core.ReminderStore.defaultFile(dataDirectory.path),
      ),
    );
    final ok = await migrateRemindersToCore(
      diaryDirectory: diaryDirectory,
      center: center,
    );
    return ok ? CoreReminderRepository(center) : null;
  }

  // 日记提醒的附加提示音在投递服务建好后注入，避免把两者绑成构造期依赖。
  DiaryReminderNotifier? diaryNotifyExtras;
  final reminders = DiaryReminderService(
    directory: paths.diaryDirectory,
    repository: migrated ? CoreReminderRepository(reminderCenter) : null,
    repositoryFactory: openReminderRepository,
    scheduler: taskScheduler,
    deviceId: deviceIdentity.deviceId,
    onNotify: (reminder) async {
      await diaryNotifyExtras?.call(reminder);
    },
  );
  await reminders.initialize();
  // 内部模块统一提醒入口：工程构建等模块通过它投递待确认通知。
  InternalReminders.bind(reminders);
  taskScheduler.start();

  // 构建守望等外部进程投递的提醒：应用没开时文件留在收件箱，启动后补进来，
  // 运行期间每 15s 扫一次；解析与落库都走提醒中心内核。
  final reminderInbox = ReminderInbox(
    directory: Directory(p.join(paths.dataDirectory.path, 'reminder_inbox')),
    reminders: reminders,
    center: reminderCenter,
  );
  reminderInbox.start();

  // 定时备份只依赖配置目录，锁定时也能检查，未满足解锁前置条件的时点会延迟到解锁后补跑。
  final autoBackup = AutoBackupScheduler.instance;
  await autoBackup.initialize();
  // 内置指标单一注册点：状态灯、任务前置条件与后续插件出口统一读这一份。
  registerBuiltinMetrics(
    taskCenter: TaskManager.instance,
    autoBackup: autoBackup,
    config: AppConfig.instance,
  );

  // 第三方应用检测与安装 / 受控调用服务的单一实例，界面与机器人代理共用。
  final appManager = AppManagerService(paths.dataDirectory);
  Iterable<ManagedApp> catalogProvider() =>
      AppCatalogRegistry.current?.subscribedApps ?? const <ManagedApp>[];

  /// 上报投影用的完整应用目录（含未订阅应用，输出 disabledByAccount 状态）。
  Iterable<ManagedApp> reportCatalogProvider() {
    final store = AppCatalogRegistry.current;
    if (store == null) {
      return const <ManagedApp>[];
    }
    return <ManagedApp>[
      for (final definition in store.libraryLatest) managedAppView(definition),
    ];
  }

  /// 账号显式停用的应用：完整目录里未被订阅的应用。
  Set<String>? disabledAppsProvider() {
    final store = AppCatalogRegistry.current;
    if (store == null) {
      return null;
    }
    final subscribed = <String>{for (final app in store.subscribedApps) app.id};
    return <String>{
      for (final definition in store.libraryLatest)
        if (!subscribed.contains(definition.id)) definition.id,
    };
  }

  final appInstallStatuses = <String, AppInstallStatus>{};
  final appInvocation = AppInvocationService(
    appManager,
    catalogProvider: catalogProvider,
  );
  // 应用配置变化即同步账号启用清单：分身的远程调用白名单以账号层为准，
  // 运行选项仍只留在本机。属于可选云端基础设施：失败只记日志，不阻塞 Hub。
  var appConfigSync = AppConfigSyncService(
    apps: appManager,
    dataDirectory: paths.dataDirectory,
    appCatalogProvider: catalogProvider,
  )..start();
  // 插件启用状态与安装版本同步到账号；插件包与密钥仍留在本机。
  // 属于可选云端基础设施：异步执行，失败只记日志，不阻塞 Hub。
  var pluginExtensionSync = PluginExtensionSync(paths.dataDirectory);
  unawaited(
    runOptionalCloudInfra(
      pluginExtensionSync.syncAll,
      onError: (error, stackTrace) => AppLogger.instance.warn(
        'PluginSync',
        '启动时同步插件清单失败（可选云端基础设施，已忽略）',
        error: error,
        stackTrace: stackTrace,
      ),
    ),
  );

  // 统一只读任务快照：机器人与任务页共用同一份归一化视图。
  final taskRegistry = DeviceTaskRegistry(
    scheduler: AutomationTaskScheduler.instance,
    reminders: reminders,
    autoBackup: autoBackup,
  );

  // 只读查询注册表：日记、音乐走配对名额授权 + 本机只读仓库。
  // 资料箱执行器待接入后在此 register，frame 路由无需再改。
  DataQueryRegistry buildDataQueryRegistry(AppPaths targetPaths) {
    final authorizer = TerminalSetAuthorizer(
      loadAllowed: () async {
        final credentials = await ChatCredentialsStore(
          targetPaths.dataDirectory,
        ).read();
        if (credentials == null) {
          return const <String>{};
        }
        final slots = await PairingService().readSlots(
          credentials: credentials,
        );
        return allowedTerminalIdsFromSlots(slots, credentials.terminalId);
      },
    );
    final diaryRepository = DiaryRepository(targetPaths.diaryDirectory);
    return DataQueryRegistry()..register(
      DiaryQueryExecutor(
        repository: diaryRepository,
        authorize: authorizer.allows,
      ),
    );
  }

  // 主终端类别与桌面分身模式状态；数据目录切换后由新代理继续写入同一个 notifier。
  final desktopPrimaryState = ValueNotifier<ChatPrimaryState>(
    ChatPrimaryState.none,
  );

  // 常驻执行代理：绑定某台设备的 remote bot 由它把任务真正做掉。
  // 没申领凭据时不会建连接；申领/换地址后由内部轮询自动接上。
  RemoteBotAgent buildRemoteBotAgent({
    required AppPaths targetPaths,
    required AppManagerService manager,
    required AppInvocationService invocation,
    required DataQueryRegistry registry,
  }) {
    return RemoteBotAgent(
      dataDirectory: targetPaths.dataDirectory,
      appManager: manager,
      appInvocation: invocation,
      appCatalogProvider: catalogProvider,
      installStatusCache: appInstallStatuses,
      capabilities: BotCapabilities(
        dataDirectory: targetPaths.dataDirectory,
        capabilitySettings: BotCapabilitySettings.instance,
        reminderService: reminders,
        taskRegistry: taskRegistry,
        backupServiceProvider: () => autoBackup.backupService,
        appInvocation: invocation,
        appCatalogProvider: catalogProvider,
        appReportCatalogProvider: reportCatalogProvider,
        disabledAppsProvider: disabledAppsProvider,
        installStatusesProvider: () => appInstallStatuses,
      ),
      writePolicy: BotWritePolicy.instance,
      dataQueryRegistry: registry,
      // 主终端大脑侧长期记忆：与聊天页共用同一实例（按路径缓存），
      // 按 bot id 隔离 scope；分身端不装配。
      memoryStore: AgentMemoryStore.shared(config: AppConfig.instance),
      // 工程记忆：远程任务带 projectId 时按工程注入偏好 / 步骤。
      projectMemoryStore: ProjectMemoryStore(
        rootDirectory: targetPaths.dataDirectory,
      ),
      // 主终端：聊天与执行共用一条 socket（roles=agent+chat），首页 / 聊天页
      // 拿到的就是这个 ChatService，不再各自建连接。
      mergeChatConnection: true,
      onPrimaryStateChanged: (state) => desktopPrimaryState.value = state,
      // 消息提醒挂在 App 级常驻连接上：页面没打开也能收到。
      onIncomingMessage: ChatMessageAttention.instance.handleIncoming,
    );
  }

  final dataQueryRegistry = buildDataQueryRegistry(paths);
  RemoteBotAgent? remoteBotAgent;
  if (startupPolicy.startRemoteBotAgent) {
    remoteBotAgent = buildRemoteBotAgent(
      targetPaths: paths,
      manager: appManager,
      invocation: appInvocation,
      registry: dataQueryRegistry,
    );
    try {
      await remoteBotAgent.start();
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'RemoteBot',
        '启动远程机器人代理失败',
        error: error,
        stackTrace: stackTrace,
      );
    }
    // 能力开关变化后重新向服务端注册，让设备名册与实际能力保持一致。
    BotCapabilitySettings.instance.addListener(() {
      unawaited(remoteBotAgent!.refreshRegistration());
    });
    // 可启动程序清单变了，`app.launch` 的说明与参数也要跟着重新上报。
    LaunchTargetStore.instance.addListener(() {
      unawaited(remoteBotAgent!.refreshRegistration());
    });
  } else {
    AppLogger.instance.info(
      'Hub',
      'Hub 模式：跳过旧云端 RemoteBotAgent / 账号聊天连接 / 云端网络监督器与旧 LAN 直连协调器',
    );
  }

  // 自动化任务只依赖配置目录和本地网络；没有任务时不会创建 QuickJS 引擎。
  final automation = AutomationTaskScheduler.instance;
  try {
    automation.notifier = (title, body) {
      showGlobalAppMessage(body.trim().isEmpty ? title : '$title：$body');
    };
    // 日记正文是明文文件，无需解锁保险箱即可只读；脚本用 diary 能力时取这里。
    automation.diaryContentReader = DiaryRepository(paths.diaryDirectory)
        .contentFor;
    // 任务授权 apps 后才能通过 app.invoke / app.status 调用已注册应用。
    automation.appInvocationProvider = () => appInvocation;
    await automation.initialize();
  } catch (error, stackTrace) {
    AppLogger.instance.error(
      'Automation',
      '初始化自动化调度器失败',
      error: error,
      stackTrace: stackTrace,
    );
  }

  // 切换数据目录后，长生命周期服务不能继续指向旧目录。重绑范围包括：
  // 远程机器人（凭据/工程/技能/应用/只读查询）、自动化任务的数据源、
  // 以及三个按数据目录落盘的设置单例。
  Future<void> rebindRuntime(AppPaths newPaths) async {
    try {
      await remoteBotAgent?.stop();
      remoteBotAgent = null;
      await AppLogger.instance.init(newPaths.dataDirectory);
      await PrimaryCtlService.instance.rebind(newPaths.dataDirectory);
      await LlmTraceStore.instance.init(newPaths.dataDirectory);
      await BotCapabilitySettings.instance.init(newPaths.dataDirectory);
      await BotWritePolicy.instance.init(newPaths.dataDirectory);
      await LaunchTargetStore.instance.init(newPaths.dataDirectory);
      await ChatMessageAttention.instance.setDirectory(newPaths.dataDirectory);

      final manager = AppManagerService(newPaths.dataDirectory);
      final invocation = AppInvocationService(
        manager,
        catalogProvider: catalogProvider,
      );
      appConfigSync.dispose();
      appConfigSync = AppConfigSyncService(
        apps: manager,
        dataDirectory: newPaths.dataDirectory,
        appCatalogProvider: catalogProvider,
      )..start();
      pluginExtensionSync.close();
      pluginExtensionSync = PluginExtensionSync(newPaths.dataDirectory);
      unawaited(
        runOptionalCloudInfra(
          pluginExtensionSync.syncAll,
          onError: (error, stackTrace) => AppLogger.instance.warn(
            'PluginSync',
            '数据目录切换后同步插件清单失败（可选云端基础设施，已忽略）',
            error: error,
            stackTrace: stackTrace,
          ),
        ),
      );
      automation.diaryContentReader = DiaryRepository(newPaths.diaryDirectory)
          .contentFor;
      automation.appInvocationProvider = () => invocation;

      if (startupPolicy.startRemoteBotAgent) {
        remoteBotAgent = buildRemoteBotAgent(
          targetPaths: newPaths,
          manager: manager,
          invocation: invocation,
          registry: buildDataQueryRegistry(newPaths),
        );
        await remoteBotAgent!.start();
      }
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Runtime',
        '数据目录切换后重绑后台服务失败',
        error: error,
        stackTrace: stackTrace,
      );
      rethrow;
    }
  }

  unawaited(_syncFileAssociation());

  await TrayService.instance.initialize(startHidden: startHidden);
  if (!startHidden) {
    // Windows runner 在检测到已有实例、或带 --autostart 启动时不会自动显示
    // 窗口。本进程既然走到这里就是主实例，非静默启动必须自己把窗口显示
    // 出来（启动竞态 / 接管残留锁时也靠这一步兜底）；常规启动时这只是
    // 一次幂等的 show + focus。
    await TrayService.instance.showWindow();
  }

  EditorContextMenuRegistry.register(
    EditorContextMenuEntry(
      id: 'open-file',
      label: '打开文件',
      onSelected: (context, selectedText) =>
          openFileAtPath(context, selectedText),
      // 选中文字就是文件路径：无选区时打开空路径没有意义，不显示。
      visibility: EditorContextMenuVisibility.selectionOnly,
    ),
  );

  // 组合根把大盘面板目录、数据源与卡片绑定注入大盘模块，避免服务层
  // 反向依赖界面层；插件只保留工具与配置入口。
  final workday = WorkdayCalendarService.instance;
  await workday.configure(
    paths.dataDirectory,
    packageUrl: await _workdayPackageEndpoint(paths.dataDirectory),
    // 本机优先直接采集 holiday-cn；服务端分发只作失败/离线时的兜底镜像。
    localCollector: WorkdayLocalCollector(),
    // 公钥在构建时固定（--dart-define=CALENDAR_PUBKEY=...），不从分发端动态取，
    // 这样签名才能防住镜像/中间人篡改；未注入时只做 checksum 校验。
    packagePublicKey: const String.fromEnvironment('CALENDAR_PUBKEY'),
  );
  DashboardCatalog.install();
  // 插件脚本的网络 / 通知出口只注册一次：工具页、大盘卡片、千里眼观测点共用，
  // 避免同一份 main.js 只在工具页能联网。
  PluginHostBindings.configure(
    httpFetcher: fetchPluginHttp,
    httpPostFetcher: fetchPluginHttpPost,
    notifier: notifyPluginHost,
  );
  PluginHostBindings.systemNotifier = (title, body) =>
      DesktopNotificationService.instance.notify(title, body);
  // 已安装插件自带的面板由 manifest 动态装配；安装/卸载后自动重建目录。
  await PluginDashboardBridge.install(dataDirectory: paths.dataDirectory);
  // 工作日业务能力由插件提供；插件未安装/不可用时 cn-workday 回落到宿主内置数据。
  final workdayCapability = WorkdayCapabilityService.instance;
  await workdayCapability.refresh(WorkdayCapabilityService.defaultCalendarId);
  // 安装/卸载/启用/禁用提供者插件后重新解析工作日能力（不可用时回落内置数据）。
  PluginCatalogService.instance.addListener(() {
    unawaited(
      workdayCapability.refresh(
        WorkdayCapabilityService.defaultCalendarId,
        force: true,
      ),
    );
  });
  const workdayPluginPointId = WorkdayCalendarService.cnPluginPointId;
  WorkdayCalendar currentWorkdayCalendar() =>
      workdayCapability.calendarFor(
        WorkdayCapabilityService.defaultCalendarId,
      ) ??
      workday.data;
  // 千里眼常驻采集：桌面主终端统一调度，页面/窗口状态不影响规则需求。
  final vision = buildVisionService(
    dataDirectory: paths.dataDirectory,
    producerTerminalId: deviceIdentity.deviceId,
    workdayCalendar: currentWorkdayCalendar(),
    allowExecution: canExecuteVision,
  );
  vision.registerPointData(
    WorkdayCalendarService.sourceId,
    () => workday.data.toJson(),
  );
  PluginHostBindings.configure(
    visionReader: (pointId, refresh) =>
        vision.snapshotPayload(pointId, refresh: refresh),
  );
  DashboardService.instance.attachVision(vision);
  await vision.start();
  await CustomVisionPointService.instance.attach(
    vision: vision,
    dataDirectory: paths.dataDirectory,
    allowExecution: canExecuteVision,
  );
  // 日历数据更新后（本机数据包替换或分发同步落地）立即重算下一次触发，
  // 并补采工作日观测点，避免大盘等到下一个周期才看到新版本。
  workday.addListener(() {
    unawaited(
      workdayCapability.refresh(
        WorkdayCapabilityService.defaultCalendarId,
        force: true,
      ),
    );
    vision.notifyCalendarUpdated(currentWorkdayCalendar());
    unawaited(vision.refreshPoint(WorkdayCalendarService.sourceId));
    unawaited(vision.refreshPoint(workdayPluginPointId));
  });
  workdayCapability.addListener(() {
    vision.notifyCalendarUpdated(currentWorkdayCalendar());
    unawaited(vision.refreshPoint(workdayPluginPointId));
  });
  final ruleReminderCenter = core.ReminderCenter(
    store: core.ReminderStore(
      core.ReminderStore.defaultFile(
        core.moduleDataRoot(paths.dataDirectory).path,
      ),
    ),
  );
  final attentionRules = AttentionRuleService(
    store: AttentionRuleStore(
      core.moduleDataRoot(paths.dataDirectory),
      onError: (message, error, stackTrace) => AppLogger.instance.error(
        'Dashboard',
        message,
        error: error,
        stackTrace: stackTrace,
      ),
    ),
    ruleRepository: ReminderRuleRepository(ruleReminderCenter),
    // 数据源停更超过 3 个刷新周期就不再拿旧值判定；至少给 5 分钟。
    maxMetricAge: () {
      final minutes = DashboardService.instance.refreshMinutes * 3;
      return Duration(minutes: minutes < 5 ? 5 : minutes);
    },
    deviceId: deviceIdentity.deviceId,
  );
  final reminderPreferences = ReminderPreferencesStore(paths.dataDirectory);
  final attentionDelivery = AttentionDelivery(
    isForeground: _isAppForeground,
    onToast: (message) => showGlobalAppMessage(message),
    onTray: (title, message) async {
      TrayService.instance.notifyAttention(title, message);
    },
    onSystemNotify: (title, message) async {
      // 系统通知失败时托盘提示已经在上面写过，这里只补日志，不抛给调度器。
      await DesktopNotificationService.instance.notify(title, message);
    },
    onSound: (path, volume) => ReminderSoundService.instance.play(path, volume),
    onAcknowledge: (event) => attentionRules.acknowledgeEvent(event.id),
    onDelivered: attentionRules.markDelivered,
    preferencesStore: reminderPreferences,
  );
  await attentionDelivery.load();
  // 日记提醒到点：应用内横幅由服务自己排队，这里补后台托盘 / 系统通知 / 提示音。
  diaryNotifyExtras = (reminder) async {
    final sender = ReminderSenderCatalog.resolve(
      reminder.sender,
      reminder.source,
    );
    await attentionDelivery.deliverReminder(
      title: reminder.isNotice ? '信息 · ${sender.displayName}' : '定时信息',
      message: reminder.message,
      delivery: attentionDeliveryOf(reminder.delivery),
      senderId: sender.id,
    );
  };
  attentionRules.setEventSink(attentionDelivery.enqueue);
  DashboardService.instance.addListener(() {
    attentionRules.evaluate(DashboardService.instance.snapshot);
  });
  await attentionRules.load(
    validMetricIds: {
      for (final panel in DashboardService.instance.pagePanels)
        ...panel.metricIds,
    },
  );
  void syncVisionRuleMetrics() {
    DashboardService.instance.setVisionRuleMetricIds(
      attentionRules.rules.map((rule) => rule.metricId),
    );
  }

  attentionRules.addListener(syncVisionRuleMetrics);
  syncVisionRuleMetrics();
  attentionDelivery.restore(attentionRules.pendingEvents);
  attentionRules.evaluate(DashboardService.instance.snapshot);
  // 托盘角标 = 待确认的条件提醒 + 到点未确认 / 待确认的日记提醒与外部通知：
  // 「提醒中心」侧栏角标、托盘菜单与这里保持同一口径。
  void syncTrayAttention() {
    TrayService.instance.setAttentionCount(
      attentionDelivery.pendingCount + reminders.unconfirmedCount,
    );
  }

  attentionDelivery.addListener(syncTrayAttention);
  reminders.addListener(syncTrayAttention);
  syncTrayAttention();
  registerReminderMetrics(reminders: reminders, attention: attentionDelivery);

  final ctl = PrimaryCtlService.instance;
  try {
    ctl.registry.registerAll(
      buildDebugCtlCommands(
        DebugCtlSources(
          appVersion: AppInfo.versionLabel,
          statusExtra: () => <String, Object?>{
            'pid': pid,
            'ctlPort': ctl.port,
            'reminders': <String, Object?>{
              'unconfirmedCount': reminders.unconfirmedCount,
            },
            'dataQueryDomains': dataQueryRegistry.domains().toList(),
          },
          screenshot:
              ({
                required Directory dataDirectory,
                String? outputPath,
                double scale = 1.0,
                String region = 'all',
                Rect? regionRect,
                String? baselinePath,
                String? diffPath,
                double tolerance = 0.002,
              }) => AppScreenshotService.instance.capture(
                dataDirectory: dataDirectory,
                outputPath: outputPath,
                scale: scale,
                region: region,
                regionRect: regionRect,
                baselinePath: baselinePath,
                diffPath: diffPath,
                tolerance: tolerance,
              ),
        ),
      ),
    );
    ctl.registry.registerAll(<CtlCommand>[
      ...buildReminderCtlCommands(() => reminders),
      ...buildTaskCtlCommands(() => TaskManager.instance),
      ...buildBackupCtlCommands(() => autoBackup.backupService),
      ...buildSettingsCtlCommands(),
      ...buildHubCtlCommands(),
    ]);
    await ctl.start(
      dataDirectory: paths.dataDirectory,
      appVersion: AppInfo.versionLabel,
    );
  } on Object catch (error, stackTrace) {
    AppLogger.instance.warn(
      'Ctl',
      '启动本机 CLI 控制端点失败，在线命令不可用',
      error: error,
      stackTrace: stackTrace,
    );
  }

  runApp(
    LGroupApp(
      paths: paths,
      reminders: reminders,
      autoBackup: autoBackup,
      initialFiles: launchFiles,
      appManager: appManager,
      appInvocation: appInvocation,
      attentionRules: attentionRules,
      attentionDelivery: attentionDelivery,
      // 旧云端模式：组合根持有唯一的合并云端连接；数据目录切换后
      // remoteBotAgent 会被替换，闭包读取最新实例。Hub 模式不注入旧连接。
      chatServiceProvider: startupPolicy.useHubClient
          ? null
          : () => remoteBotAgent!.chatService,
      networkSupervisorProvider: startupPolicy.useHubClient
          ? null
          : () => remoteBotAgent!.networkSupervisor,
      hubEnabled: hubEnabled,
      primaryState: desktopPrimaryState,
      onRespondPrimaryFollow: startupPolicy.startRemoteBotAgent
          ? (accepted) =>
                remoteBotAgent!.respondPrimaryFollow(accepted: accepted)
          : null,
      satelliteConsoleBuilder: startupPolicy.startRemoteBotAgent
          ? (context) => SatelliteModeConsole(
              primaryState: desktopPrimaryState,
              taskFeed: remoteBotAgent!.taskFeed,
              delegatedTaskFeed: remoteBotAgent!.delegatedTaskFeed,
              executorConflict: remoteBotAgent!.executorConflict,
              delegatedState: remoteBotAgent!.delegatedState,
              delegatedError: remoteBotAgent!.delegatedError,
              delegatedWorkerVersion: remoteBotAgent!.delegatedWorkerVersion,
              onExit: () =>
                  remoteBotAgent!.respondPrimaryFollow(accepted: false),
            )
          : null,
      onRuntimeDataDirectoryChanged: rebindRuntime,
      onAppCatalogChanged: startupPolicy.startRemoteBotAgent
          ? () => unawaited(remoteBotAgent!.refreshRegistration())
          : null,
    ),
  );
}

/// 应用是否在前台：窗口真实可见、应用生命周期为 resumed 才算。
///
/// 桌面端「窗口藏到托盘」不一定同步到 Flutter 生命周期，托盘自己维护的
/// `isWindowHidden` 也参与判断，否则后台提醒会被误判成用户看得见。
bool _isAppForeground() {
  if (TrayService.instance.isWindowHidden) {
    return false;
  }
  return AppLifecycleTracker.instance.state == AppLifecycleState.resumed;
}

/// 全局异常兜底；必须在启动早期挂好，且只挂一次。
void _installErrorHandlers() {
  FlutterError.onError = (details) {
    AppLogger.instance.error(
      'Flutter',
      '未处理的界面异常：${details.library}',
      error: details.exception,
      stackTrace: details.stack,
    );
    FlutterError.presentError(details);
  };

  PlatformDispatcher.instance.onError = (error, stackTrace) {
    AppLogger.instance.error(
      'Platform',
      '未处理的平台异常',
      error: error,
      stackTrace: stackTrace,
    );
    return true;
  };
}

/// macOS 原生事件：外部打开文件、Dock 重新激活。
void _registerMacChannels() {
  if (!Platform.isMacOS) {
    return;
  }
  const filesChannel = MethodChannel('dobuilder/files');
  const lifecycleChannel = MethodChannel('dobuilder/lifecycle');
  filesChannel.setMethodCallHandler((call) async {
    if (call.method != 'openFiles') {
      return null;
    }
    final args = call.arguments;
    final paths = <String>[
      if (args is List)
        for (final item in args)
          if (item is String && item.trim().isNotEmpty) item,
    ];
    SingleInstanceService.instance.handleExternalFiles(paths);
    return null;
  });
  lifecycleChannel.setMethodCallHandler((call) async {
    if (call.method == 'activate') {
      await TrayService.instance.showWindow();
    }
    return null;
  });
  // 通知原生侧 Dart 已就绪，把启动早期收到的文件补发过来。
  unawaited(filesChannel.invokeMethod<void>('ready').catchError((Object _) {}));
}

/// 启动时同步文件关联状态。
///
/// 调试运行不自动注册，避免把开发中的程序写成系统默认的打开方式；
/// 发布版会在用户开启该选项时把本程序写进右键菜单。
Future<void> _syncFileAssociation() async {
  if (!Platform.isWindows || kDebugMode) {
    return;
  }
  try {
    final enabled = await AppConfig.instance.readFileAssociationEnabled();
    if (!enabled) {
      return;
    }
    final result = FileAssociationService().register();
    AppLogger.instance.info('FileAssociation', result.message);
  } catch (error, stackTrace) {
    AppLogger.instance.error(
      'FileAssociation',
      '同步文件关联失败',
      error: error,
      stackTrace: stackTrace,
    );
  }
}
