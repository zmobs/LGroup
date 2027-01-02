import 'dart:async';
import 'dart:io';

import 'package:lgroup_task_core/lgroup_task_core.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../../core/app_logger.dart';
import '../../core/internal_reminder_api.dart';
import '../../data/app_config.dart';
import '../../data/project_repository.dart';
import '../../models/chat_models.dart';
import '../apps/app_catalog_store.dart';
import '../apps/app_invocation_service.dart';
import '../apps/app_manager_service.dart';
import '../automation/task_scheduler.dart';
import '../chat/bot_capabilities.dart';
import '../chat/bot_capability_settings.dart';
import '../chat/bot_write_policy.dart';
import '../chat/chat_controller.dart';
import '../chat/launch_targets.dart';
import '../chat/chat_credentials_store.dart';
import '../chat/device_identity.dart';
import '../chat/chat_service.dart';
import '../chat/chat_settings_service.dart';
import '../chat/daemon_chat_controller.dart';
import '../chat/pairing_service.dart';
import '../chat/remote_bot_agent.dart';
import '../device_task_registry.dart';
import '../../modules/dashboard/application/reminder_service.dart';
import '../git_status_service.dart';
import '../plugins/plugin_actions.dart';
import '../project_capability_service.dart';
import '../project_file_service.dart';
import '../quick_tools_service.dart';
import '../remote_version_service.dart';
import '../../modules/task/runtime/task_manager.dart';
import '../../modules/task/scheduler/task_scheduler.dart';
import 'agent_daemon_bridge.dart';
import 'agent_notifier.dart';
import 'agent_provisioner.dart';
import 'agent_settings.dart';

/// 分身端当前状态，给设置界面显示。
class AgentStatus {
  const AgentStatus({
    required this.serverUrl,
    required this.displayName,
    required this.terminalId,
    required this.connected,
    required this.reminderCount,
    required this.capabilities,
    this.version = '',
  });

  final String serverUrl;
  final String displayName;
  final String terminalId;
  final bool connected;
  final int reminderCount;
  final List<String> capabilities;

  /// daemon 上报的构建标签（`0.1.0+<sha7>.<yyyyMMdd>`）；旧 daemon 未上报时为空。
  final String version;

  bool get hasCredentials => terminalId.isNotEmpty;
}

/// 分身构建与产物服务最新 agent 产物的比对结论。
///
/// 状态取值与 `upgrade --check --json` 的 `state` 一致：
/// `upToDate` / `updateAvailable` / `unknownRunning` / `noRelease`；
/// 另外 UI 侧补充 `unavailable`（没有 daemon 或检查失败）。
class AgentUpgradeStatus {
  const AgentUpgradeStatus({
    required this.state,
    required this.message,
    this.runningVersion = '',
    this.latestShortSha = '',
    this.latestBuiltAt,
  });

  final String state;
  final String message;
  final String runningVersion;
  final String latestShortSha;
  final DateTime? latestBuiltAt;

  bool get isUpToDate => state == 'upToDate';
  bool get isUpdateAvailable => state == 'updateAvailable';

  factory AgentUpgradeStatus.unavailable(String message) {
    return AgentUpgradeStatus(state: 'unavailable', message: message);
  }

  factory AgentUpgradeStatus.fromControlPlane(Map<String, dynamic> data) {
    if (data['ok'] == false) {
      final error = '${data['error'] ?? ''}'.trim();
      return AgentUpgradeStatus.unavailable(
        data['code'] == 'unsupported'
            ? '本机 daemon 版本过旧，不支持检查最新构建'
            : (error.isEmpty ? '检查最新构建失败' : error),
      );
    }
    final latest = data['latest'];
    var latestShortSha = '';
    DateTime? latestBuiltAt;
    if (latest is Map) {
      latestShortSha = '${latest['shortSha'] ?? ''}';
      final builtAt = latest['builtAt'];
      if (builtAt is num && builtAt > 0) {
        latestBuiltAt = DateTime.fromMillisecondsSinceEpoch(builtAt.toInt());
      }
    }
    return AgentUpgradeStatus(
      state: '${data['state'] ?? ''}',
      message: '${data['message'] ?? ''}',
      runningVersion: '${data['runningVersion'] ?? ''}',
      latestShortSha: latestShortSha,
      latestBuiltAt: latestBuiltAt,
    );
  }
}

/// daemon 通过控制面 `pair.claim` 完成配对后的结果摘要。
///
/// 不含 token：凭据由 daemon 写进自己的配置目录，UI 只拿到终端标识与
/// 「需要重启才生效」的提示，不能也不会在 UI 侧再造一份身份。
class DaemonPairResult {
  const DaemonPairResult({
    required this.terminalId,
    required this.displayName,
    required this.restartRequired,
  });

  final String terminalId;
  final String displayName;
  final bool restartRequired;

  factory DaemonPairResult.fromControlPlane(Map<String, dynamic> data) {
    return DaemonPairResult(
      terminalId: '${data['terminalId'] ?? ''}',
      displayName: '${data['displayName'] ?? ''}',
      restartRequired: data['restartRequired'] == true,
    );
  }
}

/// 分身端的组合根：装配云端、任务、应用、插件、提醒与本机工程六组能力。
///
/// 这里刻意不出现 `VaultSession`、`BackupService`、`AutoBackupScheduler`、
/// `DiaryRepository`、`AlbumLibraryService`——分身不持有主力端用户数据，也不备份。
/// 工程的清单、任务记录与脚本日志落在 agent 自己的 `projects/` 子目录，
/// 与主力端数据目录隔离。组合根就是这条边界的唯一实现处，改这里等于改产物定义。
class AgentRuntime {
  AgentRuntime({
    required this.settings,
    GitStatusService? projectGitStatus,
    Future<AgentDaemonBridge?> Function()? probeDaemon,
    Future<AgentDaemonProbe> Function()? probeDaemonState,
    this.embeddedExecutionEnabled = false,
  }) : _probeDaemon =
           probeDaemonState ??
           _bridgeProbeAdapter(probeDaemon) ??
           AgentDaemonBridge.probe {
    projectDataDirectory = Directory(p.join(dataDirectory.path, 'projects'));
    _projectConfig = AppConfig(rootDirectory: projectDataDirectory);
    _projectTaskCenter = TaskManager(config: _projectConfig);
    _projectQuickTools = QuickToolsService(
      config: _projectConfig,
      taskCenter: _projectTaskCenter,
    );
    _projectRepository = ProjectRepository(projectDataDirectory);
    _projectCapabilities = ProjectCapabilityService(
      repository: _projectRepository,
      quickTools: _projectQuickTools,
    );
    // 测试可注入假 runner，避免 widget 测试里真的 spawn git 进程。
    _projectGitStatus = projectGitStatus ?? GitStatusService();
  }

  final AgentSettings settings;

  /// 是否允许 UI 在没有 daemon 时自建 `role=agent` 内嵌执行。
  ///
  /// 默认关闭：分身 UI 只是 daemon 的界面，能力入口只在无头 Agent。关闭且没有
  /// daemon 时 UI 不执行任务，只显示「未检测到本机执行代理」。保留参数只为了
  /// 测试与极端逃生场景，不作为正常使用路径。
  final bool embeddedExecutionEnabled;

  /// 探测本机 daemon；测试可注入假实现，生产默认走控制面探测。
  ///
  /// 结果带「没启动 / 握手失败」的区分，界面据此给错误码而不是笼统降级。
  final Future<AgentDaemonProbe> Function() _probeDaemon;

  /// 最近一次探测结果；未探测时是 [AgentDaemonProbe.notRunning] 的空壳。
  AgentDaemonProbe _daemonProbe = const AgentDaemonProbe.notRunning();

  /// daemon 可用性信号：值表示「本机是否有可用 daemon」。
  ///
  /// 20 秒轮询探测到变化时翻转它，界面据此自动在「不可用错误态」与
  /// 「控制台」之间切换，不需要用户手动刷新或重启窗口。
  final ValueNotifier<bool> daemonAvailability = ValueNotifier<bool>(false);

  /// `start()` 是否已经探过一次：界面用它区分「启动中」与「确实不可用」。
  bool _probeCompleted = false;

  /// 测试兼容：把「只回 bridge / null」的旧探测函数包成带状态的探测结果。
  static Future<AgentDaemonProbe> Function()? _bridgeProbeAdapter(
    Future<AgentDaemonBridge?> Function()? probe,
  ) {
    if (probe == null) {
      return null;
    }
    return () async {
      final bridge = await probe();
      return bridge == null
          ? const AgentDaemonProbe.notRunning()
          : AgentDaemonProbe.running(bridge);
    };
  }

  /// 分身自己的终端凭据文件（`chat/credentials.json`）。
  late final ChatCredentialsStore credentialsStore = ChatCredentialsStore(
    settings.dataDirectory,
  );

  /// 进程内聊天会话：**懒建**。daemon 托管时不建，也就不读本机 chat 凭据。
  ChatService? _localChat;

  /// 分身端也有一条 `role=chat` 的连接：它代表「这台终端的人」，用来展示
  /// 房间历史、接收广播，并允许人工在分身窗口里直接发消息。
  ///
  /// 只在内嵌执行逃生路径（[embeddedExecutionEnabled]）里使用；默认形态下
  /// 聊天与执行都归 daemon，本进程不建 `role=chat`，避免同机两条连接抢同一身份。
  ///
  /// 与 [RemoteBotAgent] 内部那条 `role=agent` 连接是两个身份：服务端按 role
  /// 定向投递任务，成员名册里只显示这条 chat 连接，所以同一个 terminalId
  /// 不会同时以人和助手的身份出现两次。
  ChatService get chatService => _localChat ??= ChatService(
    store: credentialsStore,
    settings: ChatSettingsService.instance,
  );

  /// 是否已经建过进程内会话（daemon 托管时应为 false）。
  bool get hasLocalChatSession => _localChat != null;

  /// daemon 托管时的聊天控制器：UI 只读写控制面，不再自建 `role=chat`。
  DaemonChatController? _daemonChat;

  /// UI 面对的分身聊天控制器：只有 daemon 在线（或显式打开内嵌执行的逃生路径）
  /// 才有值；默认形态下没有 daemon 时返回 null，界面必须给「不可用 + 错误码」，
  /// 不能偷偷退回进程内会话——那样聊天就不经 daemon，状态也会与真实执行脱节。
  ChatController? get chatController =>
      _daemonChat ?? (embeddedExecutionEnabled ? chatService : null);

  /// 发现 daemon 后把聊天也交出去：建控制器并断开本地 `role=chat`。
  ///
  /// 同一台机器两条 `role=chat` 会抢同一个成员身份（读游标、成员名都按
  /// terminalId 记），所以本地那条必须先断（建过才断，没建过就不建）。
  void _ensureDaemonChat(AgentDaemonBridge daemon) {
    if (_daemonChat != null) {
      return;
    }
    final controller = DaemonChatController(
      transport: SocketChatControlTransport(daemon.socketPath),
    );
    _daemonChat = controller;
    unawaited(controller.connect());
    unawaited(_localChat?.disconnect());
    AppLogger.instance.info(
      'Agent',
      '聊天改由本机 daemon 承载（${daemon.socketPath}），UI 只做前端',
    );
  }

  /// 配对接口客户端：分身只在这里发配对请求，不自己申领终端。
  final PairingService pairing = PairingService();

  final AgentNotifier notifier = AgentNotifier();

  /// 工程能力的独立数据根。
  ///
  /// 放在 `agent/projects/` 子目录而不是 agent 根：根目录的 `config.json`
  /// 归 [AgentSettings]（Worker 地址、房间、显示名）专用，AppConfig 写到这里
  /// 会互相覆盖。recent_projects.json / task_records.json / 脚本日志全部落在这个
  /// 子目录，分身执行工程能力不会碰主力端的数据目录，也不碰自己的接入配置。
  // 这些服务构造很轻（只算路径、不读文件），在构造函数体里一次性建好且共享
  // 同一组实例：既避免工程页与能力编排各持一个 QuickToolsService，也避免
  // 用户没打开工程页就退出时 dispose 撞上 late 字段未初始化。
  late final Directory projectDataDirectory;
  late final AppConfig _projectConfig;
  late final TaskManager _projectTaskCenter;
  late final QuickToolsService _projectQuickTools;
  late final ProjectRepository _projectRepository;
  late final ProjectCapabilityService _projectCapabilities;
  late final GitStatusService _projectGitStatus;
  final RemoteVersionService _projectRemoteVersions = RemoteVersionService();

  // 下面这组是「内嵌执行宿主」才需要的服务：只在没有 daemon 且显式打开
  // embeddedExecutionEnabled 时初始化。默认 UI 形态不跑自动化、提醒调度与
  // 本机能力，避免出现第二条能力宿主。
  TaskScheduler? _taskScheduler;
  DiaryReminderService? _reminders;
  AutomationTaskScheduler? _scheduler;
  late final AgentProvisioner _provisioner;
  BotCapabilities? _capabilities;
  RemoteBotAgent? _agent;
  bool _started = false;

  /// 可启动程序清单变化时只需要挂一次重新注册的监听。
  bool _launchTargetListenerAttached = false;

  /// 本机已有 `dobuilder-agent` daemon 时，UI 退化为控制台：不再自建
  /// `role=agent`（同一台机器只能有一条 role=agent，否则会抢任务/重复执行）。
  AgentDaemonBridge? _daemon;
  AgentDaemonSubscription? _daemonSubscription;

  /// 内嵌执行期间的 daemon 轮询（发现即降级成控制台）。
  Timer? _daemonWatch;
  Map<String, dynamic> _daemonStatus = const <String, dynamic>{};

  /// 是否 Hub 模式分身：本机存在 `hub/pin.json`，或 daemon 状态带 `hub` 区块。
  bool _hubSatellite = false;

  bool get isHubSatellite => _hubSatellite;

  /// 常驻代理还没启动时的空任务列表，让界面无需判空。
  final ValueNotifier<List<AgentTaskRecord>> _emptyTasks =
      ValueNotifier<List<AgentTaskRecord>>(const <AgentTaskRecord>[]);

  /// 控制台模式下从 daemon 拉到的任务快照；本地执行模式不使用。
  final ValueNotifier<List<AgentTaskRecord>> _daemonTasks =
      ValueNotifier<List<AgentTaskRecord>>(const <AgentTaskRecord>[]);

  DateTime? _startedAt;
  String _lastError = '';

  String get lastError => _lastError;
  DateTime? get startedAt => _startedAt;
  bool get isRunning => _agent != null;

  /// 是否处于「daemon 执行 + UI 控制台」模式（P3 的终态 A）。
  bool get isDaemonConsole => _daemon != null;

  /// 是否处于「daemon 不可用」形态：已经探测过、没有 daemon，且内嵌执行开关关闭。
  ///
  /// 分身后端是 daemon 硬依赖：此时界面整窗进入不可用状态（聊天、任务、能力全部
  /// 关闭），只保留错误码、诊断信息与重试入口；不再降级到进程内聊天/执行。
  /// 还没探测过（启动中）不算不可用，避免首帧闪一下错误页。
  bool get isDaemonUnavailable =>
      _probeCompleted && !embeddedExecutionEnabled && _daemon == null;

  /// 旧名保留给既有调用点：与 [isDaemonUnavailable] 同义。
  bool get isExecutionPaused => isDaemonUnavailable;

  /// 最近一次控制面探测结果（界面展示错误码、候选地址与失败原因）。
  AgentDaemonProbe get daemonProbe => _daemonProbe;

  /// daemon 不可用时的稳定错误码；可用或未探测时为 null。
  String? get daemonErrorCode => isDaemonUnavailable ? _daemonProbe.code : null;

  /// 控制台模式下 daemon 的运行态快照（只读）。
  Map<String, dynamic> get daemonStatus => _daemonStatus;

  /// 控制台只读：取消/重试要回到 daemon 的审批链路，这里不提供。
  bool get canControlTasks => _daemon == null;

  Directory get dataDirectory => settings.dataDirectory;

  /// 分身本机的任务台账（只读展示用）；未 start 时为空。
  AutomationTaskScheduler? get scheduler => _started ? _scheduler : null;

  /// 工程能力：所有服务都由组合根持有，界面只消费，不自行创建。
  /// 数据落在 agent 自己的 projects/ 子目录，与主力端完全隔离。
  ProjectRepository get projectRepository => _projectRepository;
  ProjectCapabilityService get projectCapabilities => _projectCapabilities;
  QuickToolsService get projectQuickTools => _projectQuickTools;
  GitStatusService get projectGitStatus => _projectGitStatus;
  RemoteVersionService get projectRemoteVersions => _projectRemoteVersions;

  /// 启动顺序：先建能力，再连云端。凭据缺失时 [RemoteBotAgent] 不会建连接，
  /// 等用户在设置页申领后由内部轮询自动接上。
  Future<void> start() async {
    if (_started) {
      return;
    }
    _started = true;
    await dataDirectory.create(recursive: true);
    _hubSatellite = await _detectHubSatellite();

    // 工程数据目录独立建；脚本入口与构建日志全部写在 agent 目录内。
    await projectDataDirectory.create(recursive: true);
    await ProjectFileService.loadCustomTextExtensions(config: _projectConfig);
    await _projectQuickTools.load();
    await _projectTaskCenter.load();

    _provisioner = AgentProvisioner(dataDirectory: dataDirectory);
    await LaunchTargetStore.instance.init(dataDirectory);
    if (!_launchTargetListenerAttached) {
      _launchTargetListenerAttached = true;
      LaunchTargetStore.instance.addListener(() {
        unawaited(_agent?.refreshRegistration() ?? Future<void>.value());
      });
    }

    // 先判 daemon：控制台形态绝不初始化本机自动化/提醒调度与能力表，
    // 否则 UI 会在后台跑第二条执行链。
    final probe = await _probeDaemon();
    _daemonProbe = probe;
    _probeCompleted = true;
    final daemon = probe.bridge;
    daemonAvailability.value = daemon != null;
    if (daemon != null) {
      _daemon = daemon;
      _startedAt = DateTime.now();
      await _refreshDaemonConsole();
      unawaited(_watchDaemon());
      // 聊天也归 daemon：UI 不再自建 role=chat，只经控制面读写。
      _ensureDaemonChat(daemon);
      AppLogger.instance.info(
        'Agent',
        '检测到本机 daemon（${daemon.socketPath}），分身 UI 切到控制台模式，'
            '不自建 role=agent 连接，也不初始化本机调度器',
      );
      return;
    }

    // 没有 daemon 且内嵌执行关闭：daemon 是硬依赖，本窗口整体不可用。
    // 不建 role=chat、不建 role=agent、不初始化调度器：聊天与执行都只能走 daemon。
    if (!embeddedExecutionEnabled) {
      _startedAt = DateTime.now();
      // 保留轮询：用户启动 daemon 后自动恢复，无需重启窗口。
      _startDaemonWatch();
      AppLogger.instance.warn(
        'Agent',
        '未检测到可用 daemon（${probe.code}）：分身窗口进入不可用状态，'
            '不建立本地 role=chat / role=agent 连接',
      );
      return;
    }

    // 逃生路径：显式打开内嵌执行时才装配本机能力宿主。
    final appManager = AppManagerService(dataDirectory);
    final appCatalog = AppCatalogStore(dataDirectory: dataDirectory);
    await appCatalog.load();
    final appInvocation = AppInvocationService(
      appManager,
      catalogProvider: () => appCatalog.subscribedApps,
    );

    // 分身端只保留一个 tick 源：提醒与自动化都注册到它，避免各自起 Timer。
    final taskScheduler = TaskScheduler();
    _taskScheduler = taskScheduler;
    taskScheduler.start();

    // 提醒单独放在 reminders/ 目录：只为了复用日记提醒的存储与调度，
    // 不创建 diary/，分身端不该出现任何日记内容。
    final deviceIdentity = await DeviceIdentityService(dataDirectory)
        .loadOrCreate();
    final reminders = DiaryReminderService(
      directory: Directory(p.join(dataDirectory.path, 'reminders')),
      deviceId: deviceIdentity.deviceId,
      onNotify: (reminder) => notifier.notify('提醒', reminder.message),
      scheduler: taskScheduler,
    );
    _reminders = reminders;
    await reminders.initialize();
    InternalReminders.bind(reminders);

    final scheduler = AutomationTaskScheduler(
      store: AutomationTaskStore(
        rootDirectory: dataDirectory,
        onWarn: (message, error, stackTrace) => AppLogger.instance.warn(
          'Automation',
          message,
          error: error,
          stackTrace: stackTrace,
        ),
      ),
      scheduler: taskScheduler,
    );
    _scheduler = scheduler;
    scheduler.notifier = (title, body) =>
        notifier.message(body.trim().isEmpty ? title : '$title：$body');
    // 任务脚本里的 apps 能力指向分身自己的应用注册表。
    scheduler.appInvocationProvider = () => appInvocation;
    await scheduler.initialize();

    final taskRegistry = DeviceTaskRegistry(
      scheduler: scheduler,
      reminders: reminders,
    );

    final capabilitySettings = BotCapabilitySettings(forceAll: true);
    await capabilitySettings.init(dataDirectory);

    final writePolicy = BotWritePolicy();
    await writePolicy.init(dataDirectory);

    final pluginActions = PluginActionRegistry();
    final capabilities = BotCapabilities(
      dataDirectory: dataDirectory,
      capabilitySettings: capabilitySettings,
      reminderService: reminders,
      taskRegistry: taskRegistry,
      appInvocation: appInvocation,
      appCatalogProvider: () => appCatalog.subscribedApps,
      automationScheduler: scheduler,
      pluginActions: pluginActions,
      // 工程动作必须指向 agent 自己的 projects/ 子目录，而不是 agent 根目录；
      // 全能力开放后 project.list / project.push 会走这里。
      projectRepository: _projectRepository,
      gitStatusService: _projectGitStatus,
      notifier: notifier.message,
    );
    _capabilities = capabilities;

    _agent = RemoteBotAgent(
      dataDirectory: dataDirectory,
      // 工程页、上报端与工程能力共用同一份清单（`agent/projects/`）：
      // 以前上报端读的是 agent 根目录，工程页写进去的工程永远报不上去。
      projectRepository: _projectRepository,
      gitStatusService: _projectGitStatus,
      appManager: appManager,
      appInvocation: appInvocation,
      capabilities: capabilities,
      writePolicy: writePolicy,
      taskCenter: TaskManager.instance,
      // 分身不装配大模型：只执行主力端下发的结构化任务。
      structuredOnly: true,
    );
    try {
      await _agent!.start();
      _startedAt = DateTime.now();
    } catch (error, stackTrace) {
      _lastError = '启动失败：$error';
      AppLogger.instance.error(
        'Agent',
        '启动分身代理失败',
        error: error,
        stackTrace: stackTrace,
      );
    }
    // 聊天连接随进程常驻：即便用户没打开云端分区，广播与人工消息也在收。
    // 没凭据时 connects 只是空转不发连接，等配对下发凭据后由聊天页重连。
    unawaited(chatService.connect());
    // daemon 可能在 UI 之后才启动（systemd 重启、用户手动起）：内嵌执行期间
    // 定期再看一眼，发现就降级成控制台，避免长期并存两条 role=agent。
    _startDaemonWatch();
    AppLogger.instance.info(
      'Agent',
      '分身已启动，能力 ${capabilities.actionIds.length} 项：'
          '${capabilities.actionIds.join('、')}',
    );
  }

  /// 判断当前分身是否走 Hub 模式：安装脚本在 Hub 模式写入 `hub/pin.json`，
  /// daemon 状态里也会带 `hub` 区块。
  Future<bool> _detectHubSatellite() async {
    try {
      final pin = File(p.join(dataDirectory.path, 'hub', 'pin.json'));
      if (await pin.exists()) {
        return true;
      }
    } on Object {
      // 路径读取失败时退回 daemon 状态判断。
    }
    final hub = _daemonStatus['hub'];
    return hub is Map;
  }

  /// 启动周期性 daemon 探测（内嵌执行与收敛形态共用）。
  void _startDaemonWatch() {
    _daemonWatch?.cancel();
    _daemonWatch = Timer.periodic(
      const Duration(seconds: 20),
      (_) => unawaited(refreshDaemonPresence()),
    );
  }

  /// 释放内嵌执行宿主（`role=agent`、能力表、提醒、自动化与 tick 源）。
  ///
  /// daemon 接管后必须调用：只停 `_agent` 而留着本机调度器，会让 UI 进程继续
  /// 触发提醒与自动化，形成第二条执行链（重复提醒、重复调度）。
  Future<void> _stopEmbeddedExecution() async {
    await _agent?.stop();
    _agent = null;
    _reminders?.dispose();
    _reminders = null;
    _scheduler?.dispose();
    _scheduler = null;
    _taskScheduler?.dispose();
    _taskScheduler = null;
    _capabilities = null;
  }

  /// 重新判断「本机有没有 daemon」。
  ///
  /// - 已经是控制台：刷新一次快照，返回 true；
  /// - 内嵌执行中：探测到 daemon 就停掉 [RemoteBotAgent] 并切控制台，返回 true；
  /// - 都没有：返回 false。
  Future<bool> refreshDaemonPresence() async {
    final current = _daemon;
    if (current != null) {
      await _refreshDaemonConsole();
      return true;
    }
    final probe = await _probeDaemon();
    _daemonProbe = probe;
    _probeCompleted = true;
    final daemon = probe.bridge;
    daemonAvailability.value = daemon != null;
    if (daemon == null) {
      return false;
    }
    await _stopEmbeddedExecution();
    _daemon = daemon;
    _daemonWatch?.cancel();
    _daemonWatch = null;
    // 后启动的 daemon 也接管聊天：本地角色连接先断，避免两条 role=chat。
    _ensureDaemonChat(daemon);
    AppLogger.instance.warn(
      'Agent',
      '启动后发现本机 daemon（${daemon.socketPath}）：停用内嵌执行，切到控制台，'
          '避免与本机 worker 抢任务',
    );
    await _refreshDaemonConsole();
    unawaited(_watchDaemon());
    return true;
  }

  /// 设置页保存后调用：凭据可能刚变化，让连接按新档案重新注册一次。
  Future<void> refreshConnection() async {
    await _agent?.refreshRegistration();
  }

  /// 控制台模式：从 daemon 拉一次状态与任务快照。
  Future<void> _refreshDaemonConsole() async {
    final daemon = _daemon;
    if (daemon == null) {
      return;
    }
    try {
      _daemonStatus = await daemon.status();
      _daemonTasks.value = await daemon.tasks(limit: 20);
      if (!_hubSatellite && _daemonStatus['hub'] is Map) {
        _hubSatellite = true;
      }
    } catch (error, stackTrace) {
      AppLogger.instance.warn(
        'Agent',
        '读取 daemon 控制面失败',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }

  /// 控制台模式：订阅 daemon 推送；每次变化后重拉一次快照（逻辑最简单，
  /// 也不会因为丢帧积累出不一致的状态）。
  Future<void> _watchDaemon() async {
    final daemon = _daemon;
    if (daemon == null) {
      return;
    }
    try {
      final subscription = await daemon.subscribe();
      _daemonSubscription = subscription;
      subscription.events.listen(
        (_) => unawaited(_refreshDaemonConsole()),
        onError: (Object error) =>
            AppLogger.instance.warn('Agent', 'daemon 事件流异常：$error'),
        onDone: () => AppLogger.instance.info('Agent', 'daemon 事件流已关闭'),
      );
    } catch (error, stackTrace) {
      AppLogger.instance.warn(
        'Agent',
        '订阅 daemon 事件失败（仍可手动刷新）',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }

  /// 手动刷新控制台视图（下拉刷新/打开页面时用）。
  Future<void> refreshConsole() => _refreshDaemonConsole();

  /// 控制台模式：daemon 注册的能力清单；本地执行模式返回空。
  Future<List<Map<String, dynamic>>> capabilities() async {
    final daemon = _daemon;
    if (daemon == null) {
      return const <Map<String, dynamic>>[];
    }
    try {
      return await daemon.capabilities();
    } catch (error) {
      AppLogger.instance.warn('Agent', '读取 daemon 能力失败：$error');
      return const <Map<String, dynamic>>[];
    }
  }

  /// 控制台模式：daemon 的 canonical 能力目录（完整 spec + 可用性）。
  ///
  /// 与 `capabilities.catalog` 同构；旧 daemon 不支持时返回空列表。
  Future<List<Map<String, dynamic>>> capabilityCatalog() async {
    final daemon = _daemon;
    if (daemon == null) {
      return const <Map<String, dynamic>>[];
    }
    try {
      return await daemon.capabilityCatalog();
    } catch (error) {
      AppLogger.instance.warn('Agent', '读取 daemon 能力目录失败：$error');
      return const <Map<String, dynamic>>[];
    }
  }

  /// 控制台模式：直接调用 daemon 的一个能力。
  ///
  /// 写操作必须由界面确认后传 [confirmed]；daemon 会拒绝未确认的写。
  Future<Map<String, dynamic>> invokeCapability(
    String id, {
    Map<String, dynamic> args = const <String, dynamic>{},
    bool confirmed = false,
  }) async {
    final daemon = _daemon;
    if (daemon == null) {
      throw StateError('未检测到本机 daemon，无法直接调用能力');
    }
    return daemon.invokeCapability(id, args: args, confirmed: confirmed);
  }

  /// 控制台模式：daemon 的日志尾部；本地执行模式下返回空（日志在 AppLogger 里）。
  Future<List<String>> consoleLogs({int limit = 100}) async {
    final daemon = _daemon;
    if (daemon == null) {
      return const <String>[];
    }
    try {
      return await daemon.logLines(limit: limit);
    } catch (error) {
      AppLogger.instance.warn('Agent', '读取 daemon 日志失败：$error');
      return const <String>[];
    }
  }

  /// 任务工作台的数据源：最近若干条任务，新的在前。
  ValueListenable<List<AgentTaskRecord>> get tasks =>
      _daemon != null ? _daemonTasks : (_agent?.taskFeed ?? _emptyTasks);

  /// 工作台重试 / 取消，只作用于本机记录。
  ///
  /// 控制台模式下这是空操作：任务归 daemon 执行，取消/重试要回主终端重新派发。
  void retryTask(String taskId) => _agent?.retryTask(taskId);

  void cancelTask(String taskId) => _agent?.cancelTask(taskId);

  /// 控制台模式下的配对：把配对串转交给 daemon，由它认领终端、写自己的
  /// 配置与凭据。UI 不碰凭据文件，避免造出第二条身份。
  ///
  /// daemon 的运行中连接绑定的是启动时的凭据，所以返回 [DaemonPairResult]
  /// 里的 `restartRequired` 提示用户重启 daemon 才会换身份；本窗口的 `role=chat`
  /// 读另一份凭据（`agent/chat/credentials.json`），不会因这次配对自动切换。
  Future<DaemonPairResult> pairViaDaemon(PairingLink link) async {
    final daemon = _daemon;
    if (daemon == null) {
      throw StateError('未检测到本机 daemon，无法转交配对');
    }
    _lastError = '';
    try {
      final data = await daemon.claimPairing(link.encode());
      AppLogger.instance.info(
        'Agent',
        '配对已转交 daemon：${data['terminalId'] ?? ''}',
      );
      return DaemonPairResult.fromControlPlane(data);
    } catch (error, stackTrace) {
      _lastError = '$error';
      AppLogger.instance.error(
        'Agent',
        '转交 daemon 配对失败',
        error: error,
        stackTrace: stackTrace,
      );
      rethrow;
    }
  }

  /// 用主终端下发的配对串绑定这台分身（本地执行模式）。
  ///
  /// 分身不填 Worker 地址、也不自己申领终端：地址和一次性码都在配对串里，
  /// 服务端在配对成功时才替它创建终端记录。凭据落到分身目录后，
  /// `role=chat` 与 `role=agent` 两条连接都换到新身份——前者立刻重连，
  /// 后者由常驻代理的定时回读重建。控制台模式下请改用 [pairViaDaemon]。
  Future<ChatCredentials> pair(PairingLink link) async {
    if (_daemon != null) {
      throw StateError('本机已由 dobuilder-agent daemon 托管，请通过控制台配对（转交 daemon）');
    }
    // daemon 硬依赖：默认形态下本地配对等于伪造第二条身份，直接拒绝。
    if (!embeddedExecutionEnabled && _probeCompleted) {
      throw StateError(
        '未检测到可用 daemon（${_daemonProbe.code ?? 'AGENT_DAEMON_NOT_RUNNING'}）：'
        '分身配对必须由本机 daemon 完成，先启动 dobuilder-agent serve',
      );
    }
    _lastError = '';
    try {
      final displayName = await settings.readDisplayName();
      final credentials = await pairing.claim(
        link: link,
        displayName: displayName,
        store: credentialsStore,
      );
      await settings.saveConnection(
        serverUrl: credentials.serverUrl,
        displayName: displayName,
        room: credentials.room,
      );
      chatService.attachCredentials(credentials);
      await chatService.disconnect();
      unawaited(chatService.connect());
      await refreshConnection();
      AppLogger.instance.info('Agent', '分身已完成配对：${credentials.terminalId}');
      return credentials;
    } catch (error, stackTrace) {
      _lastError = '$error';
      AppLogger.instance.error(
        'Agent',
        '分身配对失败',
        error: error,
        stackTrace: stackTrace,
      );
      rethrow;
    }
  }

  Future<ChatCredentials?> credentials() async {
    // start() 之前 _provisioner 还是未初始化的 late final，直接读会抛
    // LateInitializationError；这里按「还没启动 = 没凭据」处理。
    if (!_started) {
      return null;
    }
    return _provisioner.read();
  }

  Future<void> disconnect() async {
    await _provisioner.forget();
    await refreshConnection();
  }

  Future<AgentStatus> status() async {
    final daemon = _daemon;
    if (daemon != null) {
      try {
        _daemonStatus = await daemon.status();
      } catch (error) {
        _lastError = '读取 daemon 状态失败：$error';
      }
      final capabilities = _daemonStatus['capabilities'];
      return AgentStatus(
        serverUrl: '${_daemonStatus['serverUrl'] ?? ''}',
        displayName: '${_daemonStatus['displayName'] ?? ''}',
        terminalId: '${_daemonStatus['terminalId'] ?? ''}',
        connected: _daemonStatus['connected'] == true,
        reminderCount:
            _reminders?.reminders.where((item) => !item.isCondition).length ??
            0,
        capabilities: capabilities is List
            ? <String>[for (final item in capabilities) '$item']
            : const <String>[],
        version: '${_daemonStatus['version'] ?? ''}',
      );
    }
    final credentials = _started ? await _provisioner.read() : null;
    // 收敛形态没有执行宿主：即便有历史凭据也不宣称在线与执行能力，
    // 否则主终端会把这个 UI 当成一条可执行设备档案。
    final paused = isExecutionPaused;
    return AgentStatus(
      serverUrl: credentials?.serverUrl ?? await settings.readServerUrl(),
      displayName: credentials?.displayName ?? await settings.readDisplayName(),
      terminalId: paused ? '' : (credentials?.terminalId ?? ''),
      connected: paused ? false : (_agent?.isConnected ?? false),
      reminderCount:
          _reminders?.reminders.where((item) => !item.isCondition).length ?? 0,
      capabilities: paused || !_started
          ? const <String>[]
          : (_capabilities?.actionIds ?? const <String>[]),
    );
  }

  /// 控制台模式：让 daemon 用自身凭据查询最新产物并比对提交号。
  ///
  /// 只读检查，不下载也不替换二进制；没有 daemon 或请求失败时返回可展示的
  /// 降级结论，不抛异常打断设置页。
  Future<AgentUpgradeStatus> checkUpgrade() async {
    final daemon = _daemon;
    if (daemon == null) {
      return AgentUpgradeStatus.unavailable('本机未运行 daemon，无法检查最新构建');
    }
    try {
      final data = await daemon.upgradeCheck();
      return AgentUpgradeStatus.fromControlPlane(data);
    } on Object catch (error) {
      AppLogger.instance.warn('Agent', '检查最新构建失败：$error');
      return AgentUpgradeStatus.unavailable('检查最新构建失败：$error');
    }
  }

  Future<void> dispose() async {
    _daemonWatch?.cancel();
    _daemonWatch = null;
    await _daemonSubscription?.close();
    _daemonSubscription = null;
    await _stopEmbeddedExecution();
    _daemonChat?.dispose();
    _daemonChat = null;
    _localChat?.dispose();
    _localChat = null;
    daemonAvailability.dispose();
    pairing.close();
    // 组合根拥有的工程服务在这里统一释放；ProjectsPage 只解监听不 dispose。
    _projectCapabilities.dispose();
    _projectQuickTools.dispose();
    _projectTaskCenter.dispose();
  }
}
