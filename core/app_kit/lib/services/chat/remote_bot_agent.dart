import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:lgroup_runtime_core/lgroup_runtime_core.dart';
import 'package:lgroup_task_core/lgroup_task_core.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import 'package:lgroup_platform_core/platform_core.dart';

import '../../core/app_info.dart';
import '../../core/app_lifecycle_tracker.dart';
import '../../core/app_logger.dart';
import '../../core/chat_logger_adapter.dart';
import '../../data/agent_memory_store.dart';
import '../../data/app_config.dart';
import '../../data/project_memory_store.dart';
import '../../data/project_repository.dart';
import '../../models/chat_models.dart';
import '../../models/agent_task_record.dart';
import '../../models/llm_agent.dart';
import '../../models/llm_config.dart';
import '../../models/task_record.dart';
import '../apps/app_invocation_service.dart';
import '../apps/app_manager_service.dart';
import '../apps/app_skill_service.dart';
import '../apps/rustdesk_id_service.dart';
import '../data_query/data_query_executor.dart';
import '../git_status_service.dart';
import '../llm/llm_service.dart';
import '../memory/project_memory_compiler.dart';
import '../../modules/task/records/task_center_service.dart';
import 'agent_memory.dart';
import 'agent_memory_distiller.dart';
import 'bot_capabilities.dart';
import 'bot_write_policy.dart';
import 'chat_bot_runner.dart';
import 'chat_credentials_store.dart';
// ignore: deprecated_member_use
import 'lan_direct_coordinator.dart';
import 'chat_service.dart';
import 'chat_settings_service.dart';
import 'chat_usage_service.dart';
import 'command_reviewer.dart';
import 'runtime_task_feed_adapter.dart';
import '../agent/agent_daemon_bridge.dart';
import '../../core/app_confirm.dart';
import '../agent/delegated_capability_roles.dart';
import '../agent/delegated_executor_supervisor.dart';
import '../library_service.dart';
import '../network/network_channel_supervisor.dart';
import '../satellite/satellite_data_write_relay.dart';
import '../satellite/satellite_data_write_service.dart';
import '../satellite/terminal_write_key_store.dart';
import '../vault/vault_credential_scope.dart';

// 任务记录模型已搬到 models/（控制台也要用）；这里保留导出，避免旧调用方改动。
export '../../models/agent_task_record.dart';

/// 自动克隆工程的目录名：与 worker `safeCloneFolderName` 同规则。
String _safeCloneFolderName(String raw) {
  var cleaned = raw
      .replaceAll(RegExp(r'[<>:"/\\|?*\x00-\x1f]'), '_')
      .replaceAll(RegExp(r'[. ]+$'), '')
      .trim();
  if (cleaned == '.' || cleaned == '..') {
    cleaned = '';
  }
  if (cleaned.length > 80) {
    cleaned = cleaned.substring(0, 80).trim();
  }
  return cleaned.isEmpty ? 'project' : cleaned;
}

/// 常驻的设备助手执行代理。
///
/// 生命周期跟 App 走，不依赖聊天页是否打开：用本机凭据独立开一条 `role=agent`
/// 的 WS，只处理 `bot_task` / `ready.pendingTasks`，执行完把结果交回服务端。
///
/// 两种任务形态：
/// - 结构化任务（带 `actionId`）：主力端拆解好动作与参数，本机只校验并执行。
/// - 自然语言任务（只有 `instruction`）：只有主力端才装配大模型来应答；
///   分身端用 [structuredOnly] 关掉这条路，收到后直接回「只接受结构化任务」。
class RemoteBotAgent {
  RemoteBotAgent({
    required Directory dataDirectory,

    /// 上报用的工程清单来源；默认取 [dataDirectory] 下的 `recent_projects.json`。
    ///
    /// 分身端的工程数据在 `agent/projects/`，与 [dataDirectory] 不是同一层：
    /// 不显式注入就会读错文件、永远上报空清单，远程应用会话会误报「没有上报项目」。
    ProjectRepository? projectRepository,

    /// 读工程远程地址的 Git 服务；测试可注入假实现，避免真的 spawn git。
    GitStatusService? gitStatusService,
    BotCapabilities? capabilities,
    BotWritePolicy? writePolicy,
    AppManagerService? appManager,
    AppInvocationService? appInvocation,
    Iterable<ManagedApp> Function()? appCatalogProvider,

    /// 安装探测缓存（id → 结果）：与 BotCapabilities 的投影生成器共用。
    Map<String, AppInstallStatus>? installStatusCache,
    LlmService? llm,
    Future<LlmConfig?> Function()? configLoader,

    /// 主终端大脑侧长期记忆。分身端（[structuredOnly]）不传；主终端传共享实例，
    /// 按 bot id 隔离 scope，让每个 bot 名额有独立记忆。为 null 时不接记忆。
    AgentMemoryStore? memoryStore,
    ProjectMemoryStore? projectMemoryStore,
    this.taskCenter,
    this.dataQueryRegistry,
    this.mergeChatConnection = false,
    bool structuredOnly = false,
    this.checkInterval = const Duration(seconds: 15),
    this.totalBudget = const Duration(minutes: 15),
    this.agentRunBudget = const Duration(minutes: 65),
    this.confirmTimeout = const Duration(minutes: 9),
    this.onPrimaryStateChanged,

    /// 合并连接上的「新消息到达」回调（消息提醒用）。
    ///
    /// 只在真正建连接时挂到 [ChatService] 上：`stop()` 会销毁并重建服务，
    /// 把回调存成字段才能保证重连后的新实例也带着它。
    this.onIncomingMessage,
  }) : _dataDirectory = dataDirectory,
       _projectRepository =
           projectRepository ?? ProjectRepository(dataDirectory),
       _gitStatusService = gitStatusService ?? GitStatusService(),
       skills = AppSkillService(dataDirectory: dataDirectory),
       _store = ChatCredentialsStore(dataDirectory),
       _appCatalogProvider = appCatalogProvider ?? (() => const <ManagedApp>[]),
       _installStatuses = installStatusCache ?? <String, AppInstallStatus>{},
       _rustdeskIdService = RustdeskIdService(
         dataDirectory,
         apps: appManager,
         appProvider: () => AppCatalog.findApp(
           appCatalogProvider?.call() ?? const <ManagedApp>[],
           'rustdesk',
         ),
       ),
       _writePolicy = writePolicy ?? BotWritePolicy.instance,
       // 分身端不装配模型客户端：没有配置项，也就没有可被误用的 Key。
       _llm = structuredOnly ? null : (llm ?? LlmService()),
       _ownsLlm = !structuredOnly && llm == null,
       _structuredOnly = structuredOnly,
       _configLoader =
           configLoader ??
           (() => AppConfig.instance.readLlmAgentConfig(LlmAgentId.chat)) {
    _capabilities =
        capabilities ??
        BotCapabilities(
          dataDirectory: dataDirectory,
          appInvocation:
              appInvocation ??
              AppInvocationService(
                appManager ?? AppManagerService(dataDirectory),
                catalogProvider: _appCatalogProvider,
              ),
          appCatalogProvider: _appCatalogProvider,
          // P1-4：让 BotCapabilities 能查到当前正在执行的任务数，
          // 供 system.power 的关机前占用检查使用。这里在构造体 body 里，
          // `_inFlightTaskIds` 已经存在，可以被 lambda 捕获。
          activeTaskCountProvider: () => _inFlightTaskIds.length,
        );
    // 主终端才接记忆：分身端没有 LLM，装配了也没消费者。
    // distiller 自建独立 LLM，不共用 runner 的 _llm，避免 run 结束时被误关。
    final store = memoryStore;
    _memoryCompiler = store == null ? null : AgentMemoryCompiler(store);
    _memoryDistiller = store == null
        ? null
        : AgentMemoryDistiller(store: store, configLoader: _configLoader);
    // 工程记忆：主终端才有；任务带 projectId 时注入对应工程。
    _projectMemoryCompiler = projectMemoryStore == null
        ? null
        : ProjectMemoryCompiler(projectMemoryStore);
  }

  final Directory _dataDirectory;

  /// 本机项目清单来源：只上报名称与远程地址，绝不上报绝对路径。
  final ProjectRepository _projectRepository;
  final GitStatusService _gitStatusService;

  /// 规范化远程地址 → 本机项目目录；执行端按它把 projectId 解析成本地路径。
  final Map<String, String> _pathByRemote = <String, String>{};

  /// 上次上报的项目清单签名；没变化就不重复跑 git。
  String? _projectsSignature;

  /// 技能包只从本机 assets/目录读取，不接受设备推送的文本。
  final AppSkillService skills;
  final ChatCredentialsStore _store;

  /// 本机 RustDesk ID 探测器；上报值本身存在 [_rustdeskId]。
  final RustdeskIdService _rustdeskIdService;
  final Iterable<ManagedApp> Function() _appCatalogProvider;

  /// 本机安装态缓存：`_refreshAppStatuses` 填充，能力投影直接消费。
  final Map<String, AppInstallStatus> _installStatuses;
  late final BotCapabilities _capabilities;
  final BotWritePolicy _writePolicy;
  final LlmService? _llm;
  final bool _ownsLlm;

  /// 只执行结构化任务；为 true 时 [_llm] 为空，自然语言任务一律回绝。
  final bool _structuredOnly;

  final Future<LlmConfig?> Function() _configLoader;

  /// 主终端大脑侧长期记忆；分身端为 null，不编译也不提炼。
  /// 用 late final 在构造 body 里一次性赋值（distiller 依赖已初始化的 _configLoader）。
  late final AgentMemoryCompiler? _memoryCompiler;

  /// 工程记忆编译器；分身端 / 未装配存储时为 null。
  late final ProjectMemoryCompiler? _projectMemoryCompiler;
  late final AgentMemoryDistiller? _memoryDistiller;

  /// 主终端模式变化回调（服务端 `primary.state`）：桌面端据此弹确认框/切分身控制台。
  final void Function(ChatPrimaryState state)? onPrimaryStateChanged;

  /// 合并连接上的新消息回调；服务重建时重新挂载。
  final void Function(ChatMessage message, String selfId)? onIncomingMessage;

  /// 最近一次服务端下发的主终端状态。
  ChatPrimaryState _primaryState = ChatPrimaryState.none;
  ChatPrimaryState get primaryState => _primaryState;

  /// 凭据变化/断线后的重试间隔；聊天页正常连接不走这个轮询。
  final Duration checkInterval;

  /// 单条任务的整体预算。比本地机器人宽：写操作要等终端在聊天里点确认，
  /// 这块等待也要算进来（写确认卡有效期 10 分钟，执行端等 9 分钟）。
  final Duration totalBudget;

  /// 一次多步执行（@分身）的整体预算：每步都可能要等人确认，比单条任务宽。
  final Duration agentRunBudget;

  /// 等待终端点「确认/拒绝」的上限。
  ///
  /// 与服务端写确认卡有效期（10 分钟）对齐并留 1 分钟余量：以前只等 100 秒，
  /// 用户在手机上把卡片点开就已经过时，服务端静默丢弃、这里按拒绝收尾。
  ///
  /// 结构化任务超过这个时间仍无答复会转「待确认」暂停，等主终端上线确认后
  /// 再继续执行；其它路径（多步执行 / 自然语言工具）按超时拒绝处理。
  final Duration confirmTimeout;

  /// 等待一次握手落定的上限：比建连超时（15s）留出余量，确保超时失败也落定后再刷新。
  static const Duration _settleTimeout = Duration(seconds: 20);

  ChatService? _service;

  /// 局域网直连协调器（已退役，仅旧云端模式兼容）：只加速任务结果回程，
  /// 派发/审批仍走云端。Hub 模式不会创建 RemoteBotAgent，也就不启动它。
  // ignore: deprecated_member_use
  LanDirectCoordinator? _lanCoordinator;

  /// 内置网络通道统一监督器：纳入云端 WS 与 LAN 直连，统一生命周期、
  /// 恢复入口与诊断快照。
  NetworkChannelSupervisor? _networkSupervisor;

  /// 合并连接模式下由本对象持有的用量服务（首页状态灯通过 ChatService 刷新）。
  ChatUsageService? _mergedUsageService;

  Timer? _timer;
  Timer? _rustdeskTimer;
  Future<void> _queue = Future<void>.value();
  bool _started = false;
  bool _stopped = false;

  /// 上一次观察到的连接态：用于在断线重连时补发仍在等待的确认请求。
  bool _serviceConnected = false;
  bool _ticking = false;
  Completer<void>? _tickDone;
  bool _registrationRefreshing = false;
  bool _registrationRefreshPending = false;

  /// 正在等待终端确认的写操作：确认消息 id → 结果。
  final Map<String, Completer<bool>> _pendingConfirms =
      <String, Completer<bool>>{};

  /// 同一批写操作的上下文，确认通过后用于记录临时授权。
  final Map<String, BotWriteConfirmation> _pendingConfirmDetails =
      <String, BotWriteConfirmation>{};

  /// 主终端长时间未答复时暂停的结构化任务：confirmId → 现场（落盘可恢复）。
  final Map<String, _PausedConfirmTask> _pausedConfirmTasks =
      <String, _PausedConfirmTask>{};

  /// 已通过确认恢复执行时一次性跳过原写确认（key: taskId + '\u0000' + actionId）。
  final Set<String> _approvedConfirmBypass = <String>{};

  /// 确认结果先于暂停记录到达时暂存，待记录落下后立即恢复/失败。
  final Map<String, (bool, String)> _earlyConfirmResults =
      <String, (bool, String)>{};

  /// 暂停任务落盘串行化，避免并发写覆盖。
  Future<void> _pausedConfirmPersistChain = Future<void>.value();

  /// 本机应用状态快照：启动时采集一次，随设备档案上报给主终端展示。
  ///
  /// 只放 id 与安装/平台支持状态，不放绝对路径——快照会广播到房间；
  /// 需要精确位置时走 `app.status` 单查。它不参与 `app.open` 权限判定。
  List<Map<String, Object?>> _appStatuses = const <Map<String, Object?>>[];

  /// 本机 RustDesk ID，随设备档案上报；空串表示没装或没运行。
  String _rustdeskId = '';

  /// 工作台数据源：统一内核（[AgentTaskFeed]）的任务快照投影，新的在前。
  ///
  /// 状态与顺序都以内核里的任务契约为准；指令、结果预览这类展示补充字段由
  /// [_recordFromEntry] 从本机记录里补上，不再维护第二份任务列表。
  late final RuntimeTaskFeedAdapter taskFeed = RuntimeTaskFeedAdapter(
    _runtimeFeed,
    mapper: _recordFromEntry,
  );

  /// 触发者已取消、但还在排队里的任务 id。
  final Set<String> _canceled = <String>{};

  /// 正在排队/执行的远程任务 id：断线重连后服务端补发同一 taskId 时避免重复执行。
  final Set<String> _inFlightTaskIds = <String>{};

  /// 已结束任务的终态回执：重连补发时只重放回执，不再执行一次有副作用的动作。
  final Map<String, _FinishedTaskReply> _finishedTaskReplies =
      <String, _FinishedTaskReply>{};

  /// 落盘串行化：并发写同一文件会让后写的旧快照覆盖新条目。
  Future<void> _finishedReplyPersistChain = Future<void>.value();

  /// 工作台重试时要拿回原始任务（动作与参数）。
  final Map<String, RemoteBotTask> _taskById = <String, RemoteBotTask>{};

  /// 统一内核的任务快照源：工作台展示与 `tasks.list` 共用这一份。
  final AgentTaskFeed _runtimeFeed = AgentTaskFeed();

  /// 内核快照里没有的展示补充字段（指令、结果预览），按 taskId 挂在内存里。
  final Map<String, _TaskDisplay> _taskDisplay = <String, _TaskDisplay>{};

  /// 非空表示执行已暂停（同机已有 daemon 用同一身份执行）；值就是回绝原因。
  String _executionSuspended = '';

  /// 同机双执行保护的探测结果，给分身模式控制台展示；空串表示正常执行。
  final ValueNotifier<String> executorConflict = ValueNotifier<String>('');

  /// 本次分身模式是否已经探测过 daemon：状态帧频繁到达，只探一次。
  bool _guardChecked = false;

  /// 分身模式的委托执行监督器；为空表示仍在进程内执行。
  DelegatedExecutorSupervisor? _delegatedSupervisor;
  SatelliteDataWriteRelay? _dataWriteRelay;
  TerminalWriteKeyStore? _writeKeyStore;
  String _terminalWritePublicKey = '';

  final ValueNotifier<DelegatedExecutorState> _delegatedStateFallback =
      ValueNotifier<DelegatedExecutorState>(DelegatedExecutorState.disabled);
  final ValueNotifier<String> _delegatedErrorFallback = ValueNotifier<String>(
    '',
  );
  final ValueNotifier<String> _delegatedVersionFallback = ValueNotifier<String>(
    '',
  );
  final ValueNotifier<List<AgentTaskRecord>> _delegatedTasksFallback =
      ValueNotifier<List<AgentTaskRecord>>(<AgentTaskRecord>[]);

  /// 控制台展示的委托执行状态。
  ValueListenable<DelegatedExecutorState> get delegatedState =>
      _delegatedSupervisor?.state ?? _delegatedStateFallback;
  ValueListenable<String> get delegatedError =>
      _delegatedSupervisor?.error ?? _delegatedErrorFallback;
  ValueListenable<String> get delegatedWorkerVersion =>
      _delegatedSupervisor?.workerVersion ?? _delegatedVersionFallback;
  ValueListenable<List<AgentTaskRecord>> get delegatedTaskFeed =>
      _delegatedSupervisor?.tasks ?? _delegatedTasksFallback;

  /// 分身模式是否启用「拉起内置 worker 作为唯一 executor」。
  ///
  /// P2 默认关闭，P3 打开 Windows 默认值；debug 可用环境变量强制打开。
  static bool get delegatedExecutionEnabled {
    const release = bool.fromEnvironment(
      'DOBUILDER_DELEGATED_EXECUTION',
      defaultValue: true,
    );
    const override = bool.fromEnvironment(
      'DOBUILDER_DELEGATED_EXECUTION',
      defaultValue: false,
    );
    // Windows 首发默认走委托执行；worker 缺失/版本不匹配时监督器会降级并
    // 回退进程内执行，不会把分身模式卡死。其它平台保持进程内（能力尚未对等）。
    if (!kDebugMode) {
      return release && Platform.isWindows;
    }
    if (override) {
      return true;
    }
    // debug 默认不开：开发机常常没有 worker 产物，避免每次进分身模式都降级。
    return Platform.environment['DOBUILDER_DELEGATED_EXECUTION'] == '1';
  }

  /// 工作台相关的 notifier 是否已经释放（stop 可能被多次调用）。
  bool _notifiersDisposed = false;

  /// 执行侧任务中心落账；未注入时不落账（测试与纯执行场景）。
  final TaskCenterService? taskCenter;

  /// 只读查询执行器注册表，透传给 role=agent 的 ChatService。
  final DataQueryRegistry? dataQueryRegistry;

  /// 主终端模式：把聊天与执行合并到同一条连接（`roles=agent+chat`）。
  ///
  /// 合并后本对象不再持有独立的执行连接，`chatService` 就是首页 / 聊天页
  /// 共用的那一个 ChatService：一套心跳、重连与在线状态。分身端仍走默认的
  /// 独立 `role=agent` 连接（daemon 侧已由 `AgentWsClient` 合并）。
  final bool mergeChatConnection;

  /// 服务端 taskId → 执行记录，保证一条任务只建一次记录。
  final Map<String, TaskRecord> _taskCenterRecords = <String, TaskRecord>{};

  /// 当前是否已连上云端；分身端设置界面用它显示连接状态。
  bool get isConnected => _service?.isConnected ?? false;

  /// 主终端合并连接模式下唯一的 ChatService（与首页 / 聊天页共用）。
  ///
  /// 未启用合并时返回内部 `role=agent` 连接；调用方应按 [mergeChatConnection]
  /// 判断是否把它当聊天连接使用。
  ChatService get chatService => _ensureService();

  /// 已申领的终端 id；没申领时为空串。
  String get terminalId {
    final service = _service;
    if (service == null || !service.hasCredentials) {
      return '';
    }
    return service.credentials.terminalId;
  }

  Future<void> start() async {
    if (_started || _stopped) {
      return;
    }
    _started = true;
    await _loadFinishedTaskReplies();
    await _loadPausedConfirmTasks();
    unawaited(skills.load());
    await _refreshAppStatuses();
    await _loadTerminalWriteKey();
    _ensureService();
    AppLifecycleTracker.instance.addListener(_handleLifecycleChanged);
    // 首次 tick 会读凭据并建立 WebSocket。启动流程在 runApp 之前 await 这里，
    // 网络黑洞时不能让窗口一直等：超时后转入后台定时重试。
    try {
      await _tick().timeout(const Duration(seconds: 8));
    } on TimeoutException catch (error, stackTrace) {
      AppLogger.instance.warn(
        'RemoteBot',
        '首次连接超时，已转入后台重试',
        error: error,
        stackTrace: stackTrace,
      );
    }
    _timer ??= Timer.periodic(checkInterval, (_) => unawaited(_tick()));
    // RustDesk 可能装在后验：启动探一次，之后定时复查，变化后重新注册设备助手。
    unawaited(_refreshRustdeskId());
    _rustdeskTimer ??= Timer.periodic(
      const Duration(minutes: 5),
      (_) => unawaited(_refreshRustdeskId()),
    );
  }

  Future<void> stop() async {
    _stopped = true;
    AppLifecycleTracker.instance.removeListener(_handleLifecycleChanged);
    _timer?.cancel();
    _timer = null;
    _rustdeskTimer?.cancel();
    _rustdeskTimer = null;
    await stopDelegatedExecution();
    final service = _service;
    _service = null;
    service?.removeListener(_handleServiceConnectionChanged);
    _serviceConnected = false;
    for (final completer in _pendingConfirms.values) {
      if (!completer.isCompleted) {
        completer.complete(false);
      }
    }
    _pendingConfirms.clear();
    _pendingConfirmDetails.clear();
    _inFlightTaskIds.clear();
    // 先让排队的落盘写完再清内存，否则最后那次写会把文件覆盖成空表。
    await _finishedReplyPersistChain;
    _finishedTaskReplies.clear();
    await _pausedConfirmPersistChain;
    _pausedConfirmTasks.clear();
    _approvedConfirmBypass.clear();
    _earlyConfirmResults.clear();
    final supervisor = _networkSupervisor;
    _networkSupervisor = null;
    final coordinator = _lanCoordinator;
    _lanCoordinator = null;
    if (supervisor != null) {
      await supervisor.stop();
      supervisor.dispose();
    } else {
      await coordinator?.stop();
    }
    if (service != null) {
      if (supervisor == null) {
        await service.disconnect();
      }
      service.dispose();
    }
    final usage = _mergedUsageService;
    _mergedUsageService = null;
    usage?.dispose();
    if (_ownsLlm) {
      _llm?.close();
    }
    // 记忆提炼器持有独立 LLM，单独释放。
    _memoryDistiller?.close();
    _primaryState = ChatPrimaryState.none;
    // 数据目录切换会换一个 RemoteBotAgent：旧的工作台投影要一并释放。
    // stop 可能被调用多次（显式停止 + tearDown），这里只释放一次。
    if (!_notifiersDisposed) {
      _notifiersDisposed = true;
      taskFeed.dispose();
      unawaited(_runtimeFeed.dispose());
      executorConflict.dispose();
    }
    onPrimaryStateChanged?.call(ChatPrimaryState.none);
  }

  /// 本机能力开关变化后调用：断开当前连接，让重连时的 auth 帧带上新的能力清单。
  ///
  /// 服务端只在 auth 时 upsert 设备名册，不断开的话名册里还是旧能力，
  /// 终端聊天室那边会继续把已关闭的能力派过来（执行端仍会拒绝，但体验不对）。
  Future<void> refreshRegistration() async {
    if (_stopped) {
      return;
    }
    // 设备档案一次刷新会连发多条事件（应用目录 / 启动目标 / 能力开关），
    // 合并成串行刷新：在途时只记一次待办，避免并发 disconnect/connect 互相打断。
    if (_registrationRefreshing) {
      _registrationRefreshPending = true;
      return;
    }
    _registrationRefreshing = true;
    try {
      do {
        _registrationRefreshPending = false;
        await _refreshRegistrationOnce();
      } while (_registrationRefreshPending && !_stopped);
    } finally {
      _registrationRefreshing = false;
    }
  }

  Future<void> _refreshRegistrationOnce() async {
    final service = _service;
    if (service == null || _stopped) {
      return;
    }
    AppLogger.instance.debug('RemoteBot', '收到设备档案刷新请求');
    // 正在握手时 isConnected 还是 false，直接改档案会让这次变更漏掉：
    // 先等连接落定，再断开重连，服务端才会收到新的能力清单。
    await _awaitConnectionSettled(service);
    if (_stopped) {
      return;
    }
    await _refreshAppStatuses();
    if (_stopped) {
      return;
    }
    if (_terminalWritePublicKey.isEmpty) {
      await _loadTerminalWriteKey();
    }
    if (_stopped) {
      return;
    }
    final nextProfile = _buildDeviceProfile();
    if (_sameDeviceProfile(service.deviceProfile, nextProfile)) {
      // 目录/订阅/账号事件经常只是噪声：档案完全一致时不断开，避免
      // connected -> disconnected -> connecting 的状态抖动。
      AppLogger.instance.debug('RemoteBot', '设备档案未变化，跳过重连');
      return;
    }
    AppLogger.instance.info('RemoteBot', '设备档案变化，重新注册设备助手');
    service.updateDeviceProfile(nextProfile);
    if (service.isConnected) {
      await service.disconnect();
    }
    if (_stopped) {
      return;
    }
    await _tick(waitIfBusy: true);
  }

  static bool _sameDeviceProfile(
    Map<String, dynamic>? previous,
    Map<String, dynamic>? next,
  ) {
    return _deepEquals(previous, next);
  }

  static bool _deepEquals(Object? a, Object? b) {
    if (identical(a, b)) {
      return true;
    }
    if (a is Map && b is Map) {
      // 能力报告里的 reportedAt 是每次构建都会变的生成时间戳，不代表档案变化。
      var aLength = 0;
      var bLength = 0;
      for (final entry in a.entries) {
        if (entry.key == 'reportedAt') {
          continue;
        }
        aLength++;
        if (!b.containsKey(entry.key) ||
            !_deepEquals(entry.value, b[entry.key])) {
          return false;
        }
      }
      for (final key in b.keys) {
        if (key != 'reportedAt') {
          bLength++;
        }
      }
      return aLength == bLength;
    }
    if (a is List && b is List) {
      if (a.length != b.length) {
        return false;
      }
      for (var i = 0; i < a.length; i++) {
        if (!_deepEquals(a[i], b[i])) {
          return false;
        }
      }
      return true;
    }
    return a == b;
  }

  /// 等待一次进行中的握手结束（成功或失败都算），最多等 [_settleTimeout]。
  Future<void> _awaitConnectionSettled(ChatService service) {
    if (service.state != ChatConnectionState.connecting) {
      return Future<void>.value();
    }
    final completer = Completer<void>();
    void listener() {
      if (service.state != ChatConnectionState.connecting &&
          !completer.isCompleted) {
        completer.complete();
      }
    }

    service.addListener(listener);
    return completer.future
        .timeout(_settleTimeout, onTimeout: () {})
        .whenComplete(() => service.removeListener(listener));
  }

  /// 回报任务状态，同时更新本机工作台记录。
  void _reportStatus(
    ChatService service,
    RemoteBotTask task, {
    required String status,
    String note = '',
    bool? retryable,
    String phase = '',
    int? seq,
  }) {
    if (status == 'failed' || status == 'timeout' || status == 'canceled') {
      _rememberFinishedTask(
        task.taskId,
        _FinishedTaskReply(status: status, note: note, retryable: retryable),
      );
    }
    service.sendBotTaskStatus(
      taskId: task.taskId,
      status: status,
      note: note,
      phase: phase.isEmpty ? null : phase,
      seq: seq,
    );
    final mapped = agentTaskStatusFromWire(status);
    _record(task, status: mapped, note: note, retryable: retryable);
  }

  void _rememberFinishedTask(String taskId, _FinishedTaskReply reply) {
    _finishedTaskReplies.remove(taskId);
    _finishedTaskReplies[taskId] = reply.at > 0
        ? reply
        : _FinishedTaskReply(
            text: reply.text,
            sessionId: reply.sessionId,
            status: reply.status,
            note: reply.note,
            retryable: reply.retryable,
            at: DateTime.now().millisecondsSinceEpoch,
          );
    while (_finishedTaskReplies.length > 500) {
      _finishedTaskReplies.remove(_finishedTaskReplies.keys.first);
    }
    _schedulePersistFinishedTaskReplies();
  }

  /// 终态回执落盘：分身重启后服务端补发同一 taskId 时仍只重放、不重复执行。
  ///
  /// 只保留 24 小时内记录——关机这类不可逆动作不能被很久之后的重发再执行一次。
  File get _finishedRepliesFile =>
      File(p.join(_dataDirectory.path, 'chat', 'finished_task_replies.json'));

  Future<void> _loadFinishedTaskReplies() async {
    try {
      final file = _finishedRepliesFile;
      if (!await file.exists()) {
        return;
      }
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is! Map) {
        return;
      }
      final cutoff = DateTime.now()
          .subtract(const Duration(hours: 24))
          .millisecondsSinceEpoch;
      var loaded = 0;
      decoded.forEach((key, value) {
        if (value is! Map) {
          return;
        }
        final at = (value['at'] as num?)?.toInt() ?? 0;
        if (at < cutoff) {
          return;
        }
        _finishedTaskReplies['$key'] = _FinishedTaskReply(
          text: value['text'] as String?,
          sessionId: '${value['sessionId'] ?? ''}',
          status: '${value['status'] ?? ''}',
          note: '${value['note'] ?? ''}',
          retryable: value['retryable'] as bool?,
          at: at,
        );
        loaded += 1;
      });
      if (loaded > 0) {
        AppLogger.instance.info('RemoteBot', '已恢复 $loaded 条终态回执');
      }
    } catch (error, stackTrace) {
      AppLogger.instance.warn(
        'RemoteBot',
        '读取终态回执失败，按空缓存继续',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }

  void _schedulePersistFinishedTaskReplies() {
    _finishedReplyPersistChain = _finishedReplyPersistChain.then(
      (_) => _persistFinishedTaskReplies(),
    );
  }

  Future<void> _persistFinishedTaskReplies() async {
    try {
      final file = _finishedRepliesFile;
      await file.parent.create(recursive: true);
      final data = <String, Object?>{};
      _finishedTaskReplies.forEach((key, reply) {
        data[key] = <String, Object?>{
          'text': reply.text,
          'sessionId': reply.sessionId,
          'status': reply.status,
          'note': reply.note,
          'retryable': reply.retryable,
          'at': reply.at,
        };
      });
      await file.writeAsString(jsonEncode(data));
    } catch (error, stackTrace) {
      AppLogger.instance.warn(
        'RemoteBot',
        '写入终态回执失败',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }

  /// 重放已完成任务的终态回执（服务端重连后重发同一 taskId 时）。
  Future<void> _replayFinishedTask(
    RemoteBotTask task,
    _FinishedTaskReply reply,
  ) async {
    final service = _service;
    if (service == null || !service.isConnected) {
      return;
    }
    AppLogger.instance.info('RemoteBot', '重放已完成任务回执：${task.taskId}');
    if (reply.text != null) {
      await _sendResult(service, task, reply.text!, sessionId: reply.sessionId);
    } else if (reply.status.isNotEmpty) {
      _reportStatus(
        service,
        task,
        status: reply.status,
        note: reply.note,
        retryable: reply.retryable,
      );
    }
  }

  /// 同机双执行保护：本机 `dobuilder-agent` daemon 与桌面分身用同一套凭据时，
  /// 只保留一条 `role=agent` 连接（否则同一身份两条连接会抢任务、重复执行）。
  ///
  /// 返回冲突说明；null 表示没有冲突：没有 daemon、daemon 用的是别的身份，
  /// 或控制面读不到 terminalId。判定口径与 `AgentRuntime` 的「有 daemon 就退成
  /// 控制台」一致，区别只是这里先比对身份，避免误伤别的账号/实例。
  Future<String?> detectLocalDaemonConflict() async {
    final AgentDaemonProbe probe;
    try {
      probe = await AgentDaemonBridge.probe();
    } catch (error, stackTrace) {
      AppLogger.instance.warn(
        'RemoteBot',
        '探测本机执行代理失败（按无冲突处理）',
        error: error,
        stackTrace: stackTrace,
      );
      return null;
    }
    if (!probe.isRunning || probe.bridge == null) {
      return null;
    }
    final creds = await _store.read();
    if (creds == null) {
      return null;
    }
    String daemonTerminalId = '';
    try {
      final status = await probe.bridge!.status();
      daemonTerminalId = '${status['terminalId'] ?? ''}';
    } catch (error) {
      AppLogger.instance.warn('RemoteBot', '读取本机执行代理状态失败：$error');
    }
    if (daemonTerminalId.isEmpty || daemonTerminalId != creds.terminalId) {
      return null;
    }
    return '本机已有执行代理（terminal=$daemonTerminalId），不做第二份 role=agent';
  }

  /// 暂停执行（不拆连接）：分身模式检测到同机 daemon 时调用，任务直接回绝。
  void suspendExecution(String reason) {
    if (_executionSuspended == reason) {
      return;
    }
    _executionSuspended = reason;
    AppLogger.instance.warn('RemoteBot', '执行已暂停：$reason');
  }

  /// 恢复执行（离开分身模式或确认无冲突时）。
  void resumeExecution() {
    if (_executionSuspended.isEmpty) {
      return;
    }
    _executionSuspended = '';
    AppLogger.instance.info('RemoteBot', '执行已恢复');
  }

  /// 写入/更新一条工作台记录，并记住原始任务供重试使用。
  ///
  /// 唯一事实来源是统一内核的 [AgentTaskFeed]：状态、顺序与去重都由它负责，
  /// 本机只补展示字段（指令、结果预览）供控制台读取。
  void _record(
    RemoteBotTask task, {
    required AgentTaskStatus status,
    String note = '',
    bool? retryable,
    String? result,
  }) {
    _recordForTaskCenter(task, status: status, note: note, result: result);
    _taskById[task.taskId] = task;
    final existing = _taskDisplay[task.taskId];
    _taskDisplay[task.taskId] = _TaskDisplay(
      instruction: task.instruction,
      requesterId: task.requesterId,
      retryable: retryable ?? existing?.retryable ?? false,
      result: result ?? existing?.result ?? '',
    );
    _runtimeFeed.record(
      AgentTask(
        taskId: task.taskId,
        botId: task.botId,
        actionId: task.actionId,
        instruction: task.instruction,
        requesterId: task.requesterId,
        triggerMessageId: task.triggerMessageId,
        args: const <String, dynamic>{},
      ),
      state: _taskStateOf(status),
      note: note,
    );
  }

  /// 内核任务 → 控制台记录：以契约为准，补上本机记下的指令与结果预览。
  AgentTaskRecord _recordFromEntry(TaskEntry entry) {
    final base = AgentTaskRecord.fromControlPlane(entry.toJson());
    final display = _taskDisplay[entry.id];
    if (display == null) {
      return base;
    }
    return AgentTaskRecord(
      taskId: base.taskId,
      actionId: base.actionId,
      instruction: display.instruction,
      requesterId: display.requesterId,
      status: base.status,
      note: base.note,
      result: display.result,
      updatedAt: base.updatedAt,
      retryable: display.retryable,
    );
  }

  static TaskState _taskStateOf(AgentTaskStatus status) => switch (status) {
    AgentTaskStatus.queued => TaskState.pending,
    AgentTaskStatus.running => TaskState.running,
    AgentTaskStatus.success => TaskState.succeeded,
    AgentTaskStatus.failed => TaskState.failed,
    AgentTaskStatus.timeout => TaskState.timeout,
    AgentTaskStatus.canceled => TaskState.cancelled,
  };

  AgentTaskRecord? _recordFor(String taskId) {
    for (final record in taskFeed.value) {
      if (record.taskId == taskId) {
        return record;
      }
    }
    return null;
  }

  /// 执行侧落账：首次看到任务时写一条「进行中」，终态时收尾并保留结果预览。
  void _recordForTaskCenter(
    RemoteBotTask task, {
    required AgentTaskStatus status,
    required String note,
    String? result,
  }) {
    final center = taskCenter;
    if (center == null) {
      return;
    }
    var record = _taskCenterRecords[task.taskId];
    if (record == null) {
      final service = _service;
      final bot = service == null ? null : _findBot(service, task.botId);
      final title = task.actionId.isNotEmpty
          ? task.actionId
          : task.instruction.trim().isEmpty
          ? '任务'
          : task.instruction.trim();
      record = center.begin(
        source: TaskRecordSource.chatExecution,
        label: title,
        detail: task.instruction,
        initiatorId: task.requesterId,
        initiatorName: service == null
            ? task.requesterId
            : _requesterName(service, task.requesterId),
        targetTerminalId: service != null && service.hasCredentials
            ? service.credentials.terminalId
            : null,
        targetName: bot?.name ?? _deviceName(),
        appId: task.actionId.isEmpty ? null : task.actionId,
        remoteTaskId: task.taskId,
      );
      _taskCenterRecords[task.taskId] = record;
    }
    if (status == AgentTaskStatus.success) {
      if (result != null && result.trim().isNotEmpty) {
        center.setResultPreview(record, result);
      }
      center.completeSuccess(record, detail: note);
      _taskCenterRecords.remove(task.taskId);
    } else if (status == AgentTaskStatus.failed ||
        status == AgentTaskStatus.timeout) {
      center.completeFailed(record, detail: note);
      _taskCenterRecords.remove(task.taskId);
    } else if (status == AgentTaskStatus.canceled) {
      center.completeCancelled(record, detail: note);
      _taskCenterRecords.remove(task.taskId);
    }
  }

  /// 结果回传：≤16KB 内联，>16KB 上传文件 + 2KB 预览，>50MB 只回预览。
  ///
  /// 分身不装配模型，这里只做机械分层，不总结、不裁剪语义。
  Future<void> _sendResult(
    ChatService service,
    RemoteBotTask task,
    String text, {
    String sessionId = '',
  }) async {
    final trimmed = text.trim();
    // 先记回执再发送：即使发送时连接已断开，重连重发也能补上终态。
    _rememberFinishedTask(
      task.taskId,
      _FinishedTaskReply(text: trimmed, sessionId: sessionId),
    );
    if (utf8.encode(trimmed).length <= 16 * 1024) {
      service.sendBotResponse(
        botId: task.botId,
        replyToId: task.triggerMessageId,
        taskId: task.taskId,
        text: trimmed,
        fullText: trimmed,
        sessionId: sessionId,
      );
      return;
    }
    final preview = trimmed.substring(0, 2000);
    ChatFile? file;
    if (utf8.encode(trimmed).length <= 50 * 1024 * 1024) {
      final directory = Directory(p.join(_dataDirectory.path, 'task_outputs'));
      try {
        await directory.create(recursive: true);
        final output = File(p.join(directory.path, '${task.taskId}.txt'));
        await output.writeAsString(trimmed);
        file = await service.uploadFile(output.path);
      } catch (error) {
        AppLogger.instance.warn(
          'RemoteBot',
          '大输出上传失败，只回预览：${task.taskId}',
          error: error,
        );
      } finally {
        try {
          for (final entity in directory.listSync()) {
            if (entity.path.endsWith('${task.taskId}.txt')) {
              await entity.delete();
            }
          }
        } catch (_) {
          // 临时文件清理失败不影响任务结果。
        }
      }
    }
    service.sendBotResponse(
      botId: task.botId,
      replyToId: task.triggerMessageId,
      taskId: task.taskId,
      text: preview,
      preview: preview,
      file: file,
      fullText: trimmed.length <= 64 * 1024 ? trimmed : null,
      sessionId: sessionId,
    );
  }

  /// 工作台「重试」：只读动作在本机再跑一次，结果只记录在工作台。
  ///
  /// 服务端那条任务已是终态，重试不会产生新的聊天回复，避免同一结果广播两次。
  void retryTask(String taskId) {
    final record = _recordFor(taskId);
    final task = _taskById[taskId];
    if (record == null || task == null || !record.retryable || _stopped) {
      return;
    }
    AppLogger.instance.info('RemoteBot', '工作台重试任务：$taskId');
    // 工作台重试是显式的本机重跑，不是服务端补发；不走向「重放终态」分支。
    _finishedTaskReplies.remove(taskId);
    _enqueueTask(task);
  }

  /// 工作台「取消」：排队中的任务不再执行，并回报服务端让触发者同步收敛。
  void cancelTask(String taskId) {
    final record = _recordFor(taskId);
    final task = _taskById[taskId];
    if (record == null || task == null || record.isTerminal) {
      return;
    }
    _canceled.add(taskId);
    _service?.sendBotTaskStatus(
      taskId: taskId,
      status: 'canceled',
      note: '已在设备上取消',
    );
    _record(task, status: AgentTaskStatus.canceled, note: '已在设备上取消');
  }

  ChatService _ensureService() {
    final existing = _service;
    if (existing != null) {
      return existing;
    }
    final merged = mergeChatConnection;
    final service = ChatService(
      store: _store,
      // 主终端合并连接：同一 socket 同时声明 agent + chat；聊天侧还需要
      // 设置回写、任务台账与用量刷新，和首页/聊天页原来那条 chat 连接一致。
      role: merged ? 'chat' : 'agent',
      roles: merged ? const <String>['agent', 'chat'] : null,
      settings: merged ? ChatSettingsService.instance : null,
      usageService: merged
          ? (_mergedUsageService ??= ChatUsageService(store: _store))
          : null,
      taskCenter: merged ? TaskCenterService.instance : null,
      dataQueryRegistry: dataQueryRegistry,
      dataWriteRelay: _dataWriteRelayFor(),
      // 设备档案随 auth 帧上报，服务端据此自动注册这台设备的机器人。
      deviceProfile: _buildDeviceProfile(),
    );
    service.onBotTask = _enqueueTask;
    service.onBotTaskCancel = _handleRemoteCancel;
    service.onBotConfirmResult = _handleConfirmResult;
    service.addListener(_handleServiceConnectionChanged);
    service.onBotParse = _handleBotParse;
    service.onBotPlanParse = _handleBotPlanParse;
    service.onBotPlanComplete = _handleBotPlanComplete;
    service.onPrimaryStateChanged = _handlePrimaryStateChanged;
    service.onIncomingMessage = (message) {
      onIncomingMessage?.call(message, service.self?.id ?? '');
    };
    _service = service;
    // 直连协调器挂到这条会话：只加速结果回程。它内部 start 幂等，
    // 重复 _ensureService 不会重复起 beacon。仅旧云端模式使用。
    // ignore: deprecated_member_use
    final coordinator = _lanCoordinator ??= LanDirectCoordinator(
      service: service,
      logger: const AppLoggerChatLogger(),
      dataDirectory: _dataDirectory,
    );
    coordinator.start();
    service.lanDirectRefresher = () => coordinator.refresh();
    final supervisor = _networkSupervisor ??= NetworkChannelSupervisor(
      channels: <ManagedNetworkChannel>[
        CloudWebSocketChannel(service: service),
        LanDirectChannel(coordinator: coordinator),
      ],
      dataDirectory: _dataDirectory,
    );
    unawaited(supervisor.start());
    return service;
  }

  /// 当前内置网络通道的统一监督器（诊断/界面按需读取）。
  NetworkChannelSupervisor? get networkSupervisor => _networkSupervisor;

  void _handleLifecycleChanged() {
    if (!AppLifecycleTracker.instance.isResumed) {
      return;
    }
    final supervisor = _networkSupervisor;
    if (supervisor == null || !supervisor.isStarted) {
      return;
    }
    // 回到前台/睡眠唤醒后统一刷新各通道；不强制重连云端 WS，交给心跳与
    // 通道自身状态机判断，避免刚连上就被主动断开。
    unawaited(supervisor.handleNetworkChanged());
  }

  void _handlePrimaryStateChanged(ChatPrimaryState state) {
    _primaryState = state;
    AppLogger.instance.info(
      'RemoteBot',
      '主终端状态：kind=${state.selfKind} mode=${state.mode} '
          'prompt=${state.prompt} controller=${state.controllerKind}',
    );
    onPrimaryStateChanged?.call(state);
    unawaited(_syncExecutorGuard(state.isSatelliteMode));
  }

  /// 进入/离开分身模式时维护同机双执行保护；重复状态按「已判定过」跳过。
  ///
  /// P4 迁移期口径：委托 worker 是分身模式的目标执行路径；下面的
  /// [resumeExecution] 分支只用于「worker 未启用/启动失败」的诊断回退，
  /// 不要把它当默认实现继续扩展。
  Future<void> _syncExecutorGuard(bool satelliteMode) async {
    if (!satelliteMode) {
      _guardChecked = false;
      executorConflict.value = '';
      await stopDelegatedExecution();
      resumeExecution();
      return;
    }
    if (_guardChecked) {
      return;
    }
    _guardChecked = true;
    final conflict = await detectLocalDaemonConflict();
    if (conflict != null) {
      // 独立 daemon 已占用同一 terminalId：不能静默顶掉，明确拒绝委托。
      executorConflict.value = conflict;
      AppLogger.instance.warn('RemoteBot', conflict);
      suspendExecution(conflict);
      return;
    }
    if (!delegatedExecutionEnabled) {
      AppLogger.instance.warn('RemoteBot', '分身模式：委托执行未启用，回退进程内执行（诊断路径）');
      executorConflict.value = '';
      resumeExecution();
      return;
    }
    final ok = await startDelegatedExecution();
    if (!ok) {
      AppLogger.instance.warn(
        'RemoteBot',
        '分身模式：委托执行启动失败，回退进程内执行（诊断路径）：'
            '${delegatedError.value}',
      );
      executorConflict.value = '委托执行启动失败：${delegatedError.value}（已回退进程内执行）';
      resumeExecution();
      return;
    }
    executorConflict.value = '';
  }

  /// 进入分身模式：先把合并连接降为纯 chat（释放 executor），再拉起内置
  /// worker，由它接管同一 terminalId 的唯一执行连接。
  Future<bool> startDelegatedExecution() async {
    if (_delegatedSupervisor?.isReady == true) {
      return true;
    }
    final creds = await _store.read();
    final service = _service;
    if (creds == null || service == null) {
      return false;
    }
    await service.updateRoles(roles: const <String>['chat']);
    // 交接窗口内进程内执行先停，失败时再恢复。
    suspendExecution('委托 worker 正在接管执行');
    final supervisor = DelegatedExecutorSupervisor(
      dataDirectory: _dataDirectory,
    );
    _delegatedSupervisor = supervisor;
    final ok = await supervisor.start(
      serverUrl: creds.serverUrl,
      terminalId: creds.terminalId,
      terminalToken: creds.token,
      room: creds.room,
      displayName: creds.displayName,
      host: DelegatedHostBinding(
        registration: _delegatedHostRegistration,
        invoke: _invokeDelegatedHost,
        confirm: _confirmDelegatedWrite,
      ),
    );
    if (!ok) {
      await service.updateRoles(roles: const <String>['agent', 'chat']);
      resumeExecution();
      return false;
    }
    AppLogger.instance.info('RemoteBot', '委托 worker 已接管执行');
    return true;
  }

  /// 退出分身模式：停掉委托 worker 并恢复合并连接。
  Future<void> stopDelegatedExecution() async {
    final supervisor = _delegatedSupervisor;
    if (supervisor == null) {
      return;
    }
    _delegatedSupervisor = null;
    await supervisor.stop();
    final creds = await _store.read();
    final service = _service;
    if (creds != null) {
      await supervisor.revoke(
        serverUrl: creds.serverUrl,
        terminalId: creds.terminalId,
        terminalToken: creds.token,
      );
    }
    await supervisor.dispose();
    if (service != null) {
      await service.updateRoles(roles: const <String>['agent', 'chat']);
    }
  }

  /// 载入（必要时生成）本终端用于解密分身写入信封的 X25519 密钥对。
  /// 公钥随设备档案上报，独立分身据此加密载荷。
  Future<void> _loadTerminalWriteKey() async {
    try {
      final keyStore = _writeKeyStore ??= TerminalWriteKeyStore(_dataDirectory);
      final pair = await keyStore.loadOrCreate();
      _terminalWritePublicKey = pair.publicKey;
    } catch (error, stackTrace) {
      AppLogger.instance.warn(
        'RemoteBot',
        '初始化终端写入密钥失败',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }

  /// 云端写中继：独立分身发来的 E2E 信封在这里解密、确认并落库。
  SatelliteDataWriteRelay _dataWriteRelayFor() {
    final existing = _dataWriteRelay;
    if (existing != null) {
      return existing;
    }
    final keyStore = _writeKeyStore ??= TerminalWriteKeyStore(_dataDirectory);
    final service = SatelliteDataWriteService(
      dataDirectory: _dataDirectory,
      vaultRepositoryProvider: () => VaultCredentialScope.instance.repository,
      libraryServiceProvider: () => LibraryService.sharedFor(_dataDirectory),
      enabledCheck: _capabilities.isEnabled,
      confirmer: (confirmation) {
        final requester = confirmation.requesterName.trim().isEmpty
            ? confirmation.requesterTerminalId
            : confirmation.requesterName;
        return showGlobalAppConfirm(
          title: '分身请求${confirmation.actionLabel}',
          message:
              '${requester.isEmpty ? '另一台终端' : requester} 请求对这台设备执行「${confirmation.actionLabel}」。\n'
              '${confirmation.target}',
          actionLabel: confirmation.actionLabel,
        );
      },
    );
    return _dataWriteRelay = SatelliteDataWriteRelay(
      dataDirectory: _dataDirectory,
      service: service,
      keyStore: keyStore,
    );
  }

  Future<Map<String, Object?>> _delegatedHostRegistration() async {
    final hostSpecs = <Map<String, dynamic>>[
      for (final spec in _capabilities.specs)
        if (isDelegatedHostCapability('${spec['id'] ?? ''}')) spec,
    ];
    final records = await _projectRepository.load();
    final names = <String, String>{
      for (final record in records) record.path: record.displayName,
    };
    final projects = <Map<String, Object?>>[
      for (final entry in _pathByRemote.entries)
        <String, Object?>{
          'id': entry.value,
          'name': names[entry.value] ?? p.basename(entry.value),
          'path': entry.value,
          'remoteUrl': entry.key,
        },
    ];
    return <String, Object?>{
      'capabilities': hostSpecs,
      'projects': projects,
      'writePolicy': <String, Object?>{'mode': 'primary-confirm'},
    };
  }

  Future<String> _invokeDelegatedHost(
    String actionId,
    Map<String, dynamic> args,
  ) {
    return _capabilities.executeAction(
      actionId,
      args: args,
      allowedCapabilities: <String>{actionId},
      writeConfirmer: _requestWriteConfirm,
    );
  }

  Future<bool> _confirmDelegatedWrite(
    String actionId,
    Map<String, dynamic> args,
    Map<String, Object?> context,
  ) {
    return _requestWriteConfirm(
      BotWriteConfirmation(
        actionLabel: actionId,
        actionId: actionId,
        target: '${args['project'] ?? args['path'] ?? args['script'] ?? ''}',
        requesterId: '${context['requesterId'] ?? ''}',
        requesterName:
            '${context['requesterName'] ?? context['requesterId'] ?? '主终端'}',
        taskId: '${context['taskId'] ?? ''}',
        botId: '${context['botId'] ?? ''}',
        topicId: '${context['topicId'] ?? ''}',
      ),
    );
  }

  /// 桌面主终端回应「移动主终端上线，是否进入分身模式」。
  void respondPrimaryFollow({required bool accepted}) {
    final service = _service;
    if (service == null) {
      return;
    }
    service.respondPrimaryFollow(accepted: accepted);
  }

  /// 统一执行内核：能力注册与分发走 `runtime_core`，执行器仍是本机
  /// [BotCapabilities]（写确认、敏感能力、工作目录都留在本进程）。
  ///
  /// 每次按需构造：动作说明与子动作会随应用/插件清单变化，缓存会导致上报过期。
  AgentCapabilities _runtimeCapabilities({BotWriteConfirmer? writeConfirmer}) {
    return AgentCapabilities(
      feed: _runtimeFeed,
      // 三条内置只读能力由本机 BotCapabilities 实现（带开关），内核基线不参与。
      includeBuiltIns: false,
      // 版本标签只用于排查：设备抽屉里一眼看出对面跑的是哪一版。
      statusInfo: () => <String, Object?>{
        'version': AppInfo.version,
        'semanticVersion': AppInfo.version,
      },
      capabilities: _capabilities.toRuntimeCapabilities(
        writeConfirmer: writeConfirmer ?? _requestWriteConfirm,
      ),
    );
  }

  Map<String, dynamic> _buildDeviceProfile() {
    final runtime = _runtimeCapabilities();
    _logDeviceProfile(runtime.actionIds, runtime.specs);
    return <String, dynamic>{
      'name': _deviceName(),
      'platform': Platform.operatingSystem,
      // 产物类型随档案上报：服务端据此区分主力端与分身端，也为后续按产物
      // 过滤派发留出字段（当前只做记录，不影响既有派发逻辑）。
      'artifact': kAppArtifact.id,
      // 版本号只用于排查：设备抽屉里一眼看出对面跑的是哪一版。
      'version': AppInfo.version,
      'capabilities': runtime.actionIds,
      // 能力说明与参数 Schema：主力端据此生成派发表单与决策工具。
      'capabilitySpecs': runtime.specs,
      // 写操作能力单独上报：owner 离线时服务端直接回绝，不放进离线队列。
      'writeCapabilities': runtime.writeActionIds,
      // 默认对话子动作是否开启：关闭时主终端提示「默认对话已关闭」。
      'dialogDefaultEngineEnabled': _capabilities.dialogDefaultEngineEnabled,
      // 主终端写入公钥：独立分身经云端中继写保险箱/资料库时用它加密载荷。
      if (_terminalWritePublicKey.isNotEmpty)
        'terminalWritePublicKey': _terminalWritePublicKey,
      // 远程协助用：同一账号的其他终端据此直接连过来，不必手填 ID。
      'rustdeskId': _rustdeskId,
      // 分身启动时采集的应用状态；旧服务端会忽略未知字段。
      if (_appStatuses.isNotEmpty) 'apps': _appStatuses,
    };
  }

  /// 记录本次要上报的设备档案里与「分身对话」资格相关的关键信息。
  ///
  /// 排查「尚未上报可执行的远程会话动作」时，对照这行日志即可确认：动作
  /// 上报端是否带了目标应用的 `app.invoke` 子动作及三个会话标志、动作源头
  /// 的订阅应用清单里是否包含它、以及应用安装态快照是否把它当作已安装。
  void _logDeviceProfile(
    List<String> actionIds,
    List<Map<String, dynamic>> specs,
  ) {
    final sourceApps = <String>[];
    try {
      for (final app in _appCatalogProvider()) {
        sourceApps.add(app.id);
      }
    } catch (error) {
      sourceApps.add('读取失败:$error');
    }
    final projectionParts = <String>[];
    for (final spec in specs) {
      if ('${spec['id'] ?? ''}' != 'app.invoke') {
        continue;
      }
      final rawApps = spec['apps'];
      if (rawApps is! List) {
        continue;
      }
      for (final item in rawApps) {
        if (item is! Map) {
          continue;
        }
        final detail = '${item['detail'] ?? ''}';
        projectionParts.add(
          '${item['appId'] ?? item['id'] ?? '?'}'
          '(${item['status'] ?? '?'}'
          '${detail.isEmpty ? '' : ':$detail'})',
        );
      }
      final fallback = spec['fallbackEngine'];
      if (fallback is Map) {
        projectionParts.add('dialog(fallback:${fallback['enabled'] == true})');
      }
    }
    final appParts = <String>[
      for (final app in _appStatuses)
        '${app['id']}(installed=${app['installed'] == true}'
            ',unsupported=${app['unsupported'] == true})',
    ];
    AppLogger.instance.info(
      'SatDialog',
      '上报设备档案 artifact=${kAppArtifact.id} '
          'platform=${Platform.operatingSystem} '
          'dialogDefaultEngine=${_capabilities.dialogDefaultEngineEnabled} '
          'capabilities=$actionIds '
          '订阅应用=$sourceApps '
          '投影=[${projectionParts.join('; ')}] '
          'apps=[${appParts.join('; ')}]',
    );
  }

  /// 逐个探测目录里声明了当前平台的应用；只报 id 与两个布尔值。
  Future<void> _refreshAppStatuses() async {
    final platform = AppCatalog.platformKey;
    if (platform == null) {
      _appStatuses = const <Map<String, Object?>>[];
      _installStatuses.clear();
      return;
    }
    final snapshot = <Map<String, Object?>>[];
    for (final app in _appCatalogProvider()) {
      if (app.specFor(platform) == null) {
        continue;
      }
      final status = await AppCatalog.detect(app, platform: platform);
      _installStatuses[app.id] = status;
      snapshot.add(<String, Object?>{
        'id': app.id,
        'installed': status.installed,
        'unsupported': status.unsupported,
      });
    }
    _appStatuses = snapshot;
  }

  /// 上报本机项目清单（名称 + 远程地址）。
  ///
  /// 铁规则：没有远程 Git 地址的项目不上报，也永远不可能被主题绑定。
  Future<void> _syncProjects(ChatService service) async {
    final payload = <Map<String, dynamic>>[];
    final paths = <String, String>{};
    try {
      final records = await _projectRepository.load();
      for (final record in records) {
        final remote = await _gitStatusService.readRemoteUrl(record.path);
        final normalized = normalizeGitRemoteUrl(remote ?? '');
        if (normalized.isEmpty) {
          continue;
        }
        final name = record.alias.trim().isNotEmpty
            ? record.alias.trim()
            : record.name;
        payload.add(<String, dynamic>{
          'name': name.isEmpty ? record.path : name,
          'remoteUrl': (remote ?? '').trim(),
        });
        paths[normalized] = record.path;
      }
    } catch (error, stackTrace) {
      AppLogger.instance.warn(
        'RemoteBot',
        '读取本机项目清单失败',
        error: error,
        stackTrace: stackTrace,
      );
      return;
    }
    _pathByRemote
      ..clear()
      ..addAll(paths);
    final signature = payload
        .map((item) => '${item['name']}|${item['remoteUrl']}')
        .join('\n');
    if (signature == _projectsSignature) {
      return;
    }
    _projectsSignature = signature;
    service.updateAgentProjects(payload);
  }

  /// 确保任务绑定的工程在本机可用：已登记直接返回目录，未下载则按账号里
  /// 记录的远程地址自动克隆到工作目录、登记并补报 presence。
  Future<String> _ensureProjectPath(
    ChatService service,
    String projectId,
  ) async {
    if (projectId.isEmpty) {
      return '';
    }
    final path = await _resolveProjectPath(projectId);
    if (path.isNotEmpty) {
      return path;
    }
    final project = service.projectById(projectId);
    if (project == null) {
      AppLogger.instance.warn('RemoteBot', '自动下载工程失败：账号清单里没有 $projectId');
      return '';
    }
    final remote = normalizeGitRemoteUrl(project.remoteUrl);
    if (remote.isEmpty) {
      AppLogger.instance.warn(
        'RemoteBot',
        '自动下载工程失败：工程 ${project.name} 没有远程地址',
      );
      return '';
    }
    final configured = await AppConfig.instance.readWorkspaceDirectory();
    final root = configured != null && configured.trim().isNotEmpty
        ? Directory(configured.trim())
        : AppConfig.instance.defaultWorkspaceDirectory;
    final folder = _safeCloneFolderName(
      project.name.trim().isNotEmpty ? project.name : p.basename(remote),
    );
    final target = p.normalize(p.join(root.path, folder));
    final targetDir = Directory(target);
    try {
      if (await targetDir.exists()) {
        final existing = normalizeGitRemoteUrl(
          (await _gitStatusService.readRemoteUrl(target)) ?? '',
        );
        if (existing != remote) {
          AppLogger.instance.warn(
            'RemoteBot',
            '自动下载工程失败：目标目录已存在且不是同一仓库 $target',
          );
          return '';
        }
      } else {
        await root.create(recursive: true);
        final result = await Process.run('git', <String>[
          'clone',
          '--',
          project.remoteUrl,
          target,
        ], runInShell: Platform.isWindows).timeout(const Duration(minutes: 10));
        if (result.exitCode != 0) {
          AppLogger.instance.warn(
            'RemoteBot',
            '自动下载工程失败：git exit ${result.exitCode} ${'${result.stderr}'.trim()}',
          );
          return '';
        }
      }
      await _projectRepository.bind(
        path: target,
        name: project.name.trim().isEmpty ? folder : project.name,
      );
      await _syncProjects(service);
      AppLogger.instance.info('RemoteBot', '已自动下载工程 ${project.name} 到 $target');
      return target;
    } on Object catch (error, stackTrace) {
      AppLogger.instance.error(
        'RemoteBot',
        '自动下载工程失败：${project.name}',
        error: error,
        stackTrace: stackTrace,
      );
      return '';
    }
  }

  /// 把任务上的 projectId 解析成本机项目目录；找不到返回空串。
  ///
  /// 只按「本机上报过的远程地址」匹配，不扫描磁盘；自动下载走
  /// [_ensureProjectPath]。
  Future<String> _resolveProjectPath(String projectId) async {
    final remote = _service?.projectById(projectId)?.remoteUrl ?? '';
    final normalized = normalizeGitRemoteUrl(remote);
    if (normalized.isEmpty) {
      return '';
    }
    final cached = _pathByRemote[normalized];
    if (cached != null && cached.isNotEmpty) {
      return cached;
    }
    final service = _service;
    if (service != null) {
      await _syncProjects(service);
    }
    return _pathByRemote[normalized] ?? '';
  }

  /// 探测本机 RustDesk ID；变化后重新注册，让名册里的其他终端拿到新值。
  Future<void> _refreshRustdeskId() async {
    if (_stopped) {
      return;
    }
    final detected = await _rustdeskIdService.readLocalIdFromConfig() ?? '';
    if (_stopped || detected == _rustdeskId) {
      return;
    }
    _rustdeskId = detected;
    await refreshRegistration();
  }

  String _deviceName() {
    final host = Platform.localHostname.trim();
    return host.isEmpty ? 'LGroup 终端' : host;
  }

  /// 凭据可能在运行期变化（首次申领、改 Worker 地址），
  /// 因此定时回读一次，必要时换掉旧连接。
  Future<void> _tick({bool waitIfBusy = false}) async {
    if (_stopped) {
      return;
    }
    if (_ticking) {
      if (!waitIfBusy) {
        return;
      }
      // 设备档案刷新刚 disconnect 完时，可能有一次定时 tick 还在途；
      // 等它收尾后再补跑，避免这次断开没人重连。
      while (_ticking && !_stopped) {
        final done = _tickDone;
        if (done == null) {
          break;
        }
        await done.future;
      }
      if (_stopped || _ticking) {
        return;
      }
    }
    _ticking = true;
    final done = Completer<void>();
    _tickDone = done;
    try {
      final service = _ensureService();
      final creds = await _store.read();
      if (creds == null) {
        if (service.isConnected) {
          await service.disconnect();
        }
        return;
      }
      final current = service.hasCredentials ? service.credentials : null;
      final changed =
          current == null ||
          current.wsUrl != creds.wsUrl ||
          current.terminalId != creds.terminalId ||
          current.token != creds.token ||
          current.room != creds.room;
      if (changed) {
        if (service.isConnected) {
          await service.disconnect();
        }
        service.attachCredentials(creds);
      }
      if (!service.isConnected &&
          service.state != ChatConnectionState.connecting) {
        await service.connect();
      }
      // 项目清单在连上后随 auth 帧一起上报；本机项目变化时补报一次。
      if (service.isConnected) {
        await _syncProjects(service);
      }
    } catch (error, stackTrace) {
      AppLogger.instance.warn(
        'RemoteBot',
        '连接远程机器人代理失败',
        error: error,
        stackTrace: stackTrace,
      );
    } finally {
      _ticking = false;
      if (identical(_tickDone, done)) {
        _tickDone = null;
      }
      if (!done.isCompleted) {
        done.complete();
      }
    }
  }

  /// 服务端转发来的「触发者取消」：排队中的任务不再执行。
  void _handleRemoteCancel(String taskId) {
    // 只是排队里的一串 id；超出上限就整体清空，避免长期运行无限增长。
    if (_canceled.length >= 200) {
      _canceled.clear();
    }
    _canceled.add(taskId);
    final task = _taskById[taskId];
    if (task != null) {
      _record(task, status: AgentTaskStatus.canceled, note: '已取消');
    }
    final pausedBefore = _pausedConfirmTasks.length;
    _pausedConfirmTasks.removeWhere((_, item) => item.task.taskId == taskId);
    if (_pausedConfirmTasks.length != pausedBefore) {
      _schedulePersistPausedConfirmTasks();
    }
    _approvedConfirmBypass.removeWhere(
      (key) => key.startsWith('$taskId\u0000'),
    );
    AppLogger.instance.info('RemoteBot', '任务被触发者取消：$taskId');
  }

  void _enqueueTask(RemoteBotTask task) {
    if (_inFlightTaskIds.contains(task.taskId)) {
      AppLogger.instance.debug('RemoteBot', '忽略重复任务（正在处理）：${task.taskId}');
      return;
    }
    final finished = _finishedTaskReplies[task.taskId];
    _inFlightTaskIds.add(task.taskId);
    _queue = _queue
        .then((_) async {
          if (finished != null) {
            await _replayFinishedTask(task, finished);
            return;
          }
          await _runTask(task);
        })
        .catchError((Object error, StackTrace stackTrace) {
          AppLogger.instance.warn(
            'RemoteBot',
            '执行远程任务异常：${task.taskId}',
            error: error,
            stackTrace: stackTrace,
          );
        })
        .whenComplete(() => _inFlightTaskIds.remove(task.taskId));
  }

  Future<void> _runTask(RemoteBotTask task) async {
    final service = _service;
    if (service == null || !service.isConnected) {
      // 服务端会在下次 ready 时把中断的任务重置后重新下发。
      return;
    }
    // 触发者在排队期间取消了：不再执行，也不再回报（服务端已是终态）。
    if (_canceled.remove(task.taskId)) {
      _record(task, status: AgentTaskStatus.canceled, note: '已取消');
      return;
    }
    // 同机双执行保护：daemon 已用同一身份跑执行时，本进程不再做第二份。
    if (_executionSuspended.isNotEmpty) {
      AppLogger.instance.warn(
        'RemoteBot',
        '拒绝执行（${task.taskId}）：$_executionSuspended',
      );
      _reportStatus(service, task, status: 'failed', note: _executionSuspended);
      return;
    }
    _record(task, status: AgentTaskStatus.queued);
    final creds = await _store.read();
    if (creds == null) {
      _record(task, status: AgentTaskStatus.failed, note: '本机凭据已清除');
      return;
    }
    // 权限由服务端固定：分身只接受主终端调用，本机不再需要「允许远程助手」开关。
    final bot = _findBot(service, task.botId);
    if (bot == null ||
        !bot.isRemote ||
        bot.ownerTerminalId != creds.terminalId) {
      AppLogger.instance.warn(
        'RemoteBot',
        '忽略不属于本机的任务：${task.taskId}（bot=${task.botId}）',
      );
      _record(task, status: AgentTaskStatus.failed, note: '任务不属于本机');
      return;
    }

    if (task.actionId.isEmpty && _structuredOnly) {
      _reportStatus(
        service,
        task,
        status: 'failed',
        note: '分身只接受结构化任务：请在主力端选择要执行的动作',
      );
      return;
    }
    if (task.actionId.isEmpty) {
      await _runInstructionTask(service, task, bot);
      return;
    }
    await _runStructuredTask(service, task, bot);
  }

  /// 自然语言任务：主力端用本机大模型拆解并调用能力工具后回传结果。
  Future<void> _runInstructionTask(
    ChatService service,
    RemoteBotTask task,
    ChatBotDef bot,
  ) async {
    _reportStatus(service, task, status: 'running', note: '正在执行');

    final LlmConfig? config;
    try {
      config = await _configLoader();
    } catch (error, stackTrace) {
      AppLogger.instance.warn(
        'RemoteBot',
        '读取大模型配置失败',
        error: error,
        stackTrace: stackTrace,
      );
      _reportStatus(service, task, status: 'failed', note: '读取大模型配置失败');
      return;
    }
    if (config == null || !config.isConfigured) {
      _reportStatus(
        service,
        task,
        status: 'failed',
        note: config?.keyLocked == true
            ? '本机大模型 Key 已锁定，请先在设备上解锁保险箱'
            : '本机尚未配置大模型',
      );
      return;
    }

    final startedAt = DateTime.now();
    bool isCanceled() => _canceled.contains(task.taskId);
    try {
      final capabilityTools = _capabilities.toolsFor(
        bot,
        requesterId: task.requesterId,
        requesterName: _requesterName(service, task.requesterId),
        taskId: task.taskId,
        botId: bot.id,
        writeConfirmer: _requestWriteConfirm,
        onPhase: (phase, seq, note) {
          service.sendBotTaskStatus(
            taskId: task.taskId,
            status: 'progress',
            note: note,
            phase: phase,
            seq: seq,
          );
        },
        isCanceled: isCanceled,
      );
      final runner = ChatBotRunner(
        service: service,
        llm: _llm,
        configLoader: _configLoader,
        // 主终端才接记忆：按 bot id 隔离 scope，每个分身名额有独立记忆。
        memoryCompiler: _memoryCompiler,
        memoryScope: bot.id,
        // 任务带了云端工程 id 时，把该工程的偏好 / 步骤一并注入。
        projectMemoryCompiler: _projectMemoryCompiler,
        projectMemoryId: task.projectId,
        // 设备助手默认两组能力都开：聊天工具 + 本机能力工具。
        tools: toolsForRemoteBot(
          bot,
          chatTools: <BotTool>[
            ...defaultChatTools,
            ...skillTools(skills, service),
          ],
          capabilityTools: capabilityTools,
        ),
      );
      final text = await runner
          .generateForRemoteTask(
            bot: bot,
            instruction: task.instruction,
            context: task.context,
            config: config,
          )
          .timeout(totalBudget);
      if (text.trim().isEmpty) {
        _reportStatus(service, task, status: 'failed', note: '机器人没有给出有效结果');
        return;
      }
      final reply = text.trim();
      await _sendResult(service, task, reply);
      _record(task, status: AgentTaskStatus.success, note: '已完成', result: text);
      // 任务成功后异步提炼该 bot 的长期记忆；预筛命中才额外调一次大模型，
      // 完全不阻塞回执。distiller 持有独立 LLM，失败静默降级。
      final distiller = _memoryDistiller;
      if (distiller != null &&
          AgentMemoryDistiller.shouldDistill(task.instruction)) {
        unawaited(
          distiller
              .distill(
                instruction: task.instruction,
                reply: reply,
                scope: bot.id,
              )
              .catchError((Object error, StackTrace stack) {
                AppLogger.instance.warn(
                  'AgentMemory',
                  '远程任务后台提炼异常：bot=${bot.id}',
                  error: error,
                  stackTrace: stack,
                );
                return 0;
              }),
        );
      }
      AppLogger.instance.info(
        'RemoteBot',
        '远程任务完成：${task.taskId}，耗时 '
            '${DateTime.now().difference(startedAt).inMilliseconds}ms',
      );
    } on TimeoutException {
      _reportStatus(service, task, status: 'timeout', note: '执行超时');
    } catch (error, stackTrace) {
      AppLogger.instance.warn(
        'RemoteBot',
        '远程任务失败：${task.taskId}',
        error: error,
        stackTrace: stackTrace,
      );
      _reportStatus(service, task, status: 'failed', note: '执行失败：$error');
    } finally {
      _canceled.remove(task.taskId);
    }
  }

  /// 任务群编排请求：主终端 LLM 把一句目标拆成多个子任务，分给群内分身并行跑。
  void _handleBotPlanParse(RemoteBotPlanRequest request) {
    unawaited(_runBotPlanParse(request));
  }

  Future<void> _runBotPlanParse(RemoteBotPlanRequest request) async {
    final service = _service;
    if (service == null || !service.isConnected) {
      return;
    }
    if (!service.holdsControl) {
      AppLogger.instance.info('RemoteBot', '非控制器忽略任务群编排请求：${request.planId}');
      return;
    }
    final onlineTargets = request.targets
        .where((target) => target.online)
        .toList(growable: false);
    final fallbackTargets = onlineTargets.isNotEmpty
        ? onlineTargets
        : request.targets;
    final fallback = <Map<String, String>>[
      for (final target in fallbackTargets)
        <String, String>{
          'targetTerminalId': target.terminalId,
          'instruction': request.instruction,
        },
    ];
    if (fallback.isEmpty) {
      return;
    }
    final llm = _llm;
    if (llm == null || onlineTargets.isEmpty) {
      service.submitBotPlan(planId: request.planId, items: fallback);
      return;
    }
    LlmConfig? config;
    try {
      config = await _configLoader();
    } catch (error, stackTrace) {
      AppLogger.instance.warn(
        'RemoteBot',
        '读取大模型配置失败，编排退回全员广播：${request.planId}',
        error: error,
        stackTrace: stackTrace,
      );
      config = null;
    }
    if (config == null || !config.isConfigured) {
      service.submitBotPlan(planId: request.planId, items: fallback);
      return;
    }
    var items = fallback;
    try {
      final raw = await llm
          .complete(
            config: config,
            messages: <Map<String, String>>[
              <String, String>{
                'role': 'system',
                'content': groupPlanSystemPrompt(request),
              },
              <String, String>{'role': 'user', 'content': request.instruction},
            ],
            maxTokens: 900,
            temperature: 0.2,
            source: '任务群编排',
            agent: LlmAgentId.chat,
          )
          .timeout(const Duration(seconds: 45));
      final parsed = parseGroupPlanItems(raw, onlineTargets);
      if (parsed != null && parsed.isNotEmpty) {
        items = parsed;
      }
    } catch (error, stackTrace) {
      AppLogger.instance.warn(
        'RemoteBot',
        '任务群编排拆分失败，退回全员广播：${request.planId}',
        error: error,
        stackTrace: stackTrace,
      );
    }
    service.submitBotPlan(planId: request.planId, items: items);
  }

  /// 全部子任务收敛后：主终端 LLM 写一段总结，回落到模板也要给出结果。
  void _handleBotPlanComplete(RemoteBotPlanComplete complete) {
    unawaited(_runBotPlanSummary(complete));
  }

  Future<void> _runBotPlanSummary(RemoteBotPlanComplete complete) async {
    final service = _service;
    if (service == null || !service.isConnected) {
      return;
    }
    final lines = <String>[];
    for (final item in complete.items) {
      final name = item.botName.isNotEmpty
          ? item.botName
          : item.targetTerminalId;
      final detail = item.error.isNotEmpty ? item.error : item.output;
      final status = item.status == 'success' ? '完成' : '未完成（${item.status}）';
      lines.add(
        '- $name：$status${detail.isNotEmpty ? ' — ${_clipPlanText(detail, 300)}' : ''}',
      );
    }
    var summary = '目标：${complete.instruction}\n${lines.join('\n')}';
    final llm = _llm;
    LlmConfig? config;
    try {
      config = await _configLoader();
    } catch (_) {
      config = null;
    }
    if (llm != null && config != null && config.isConfigured) {
      try {
        final text = await llm
            .complete(
              config: config,
              messages: <Map<String, String>>[
                <String, String>{
                  'role': 'system',
                  'content':
                      '你是任务群的编排者。根据子任务结果写一段简洁总结：'
                      '先说明目标是否达成，再分条列出各分身做了什么、卡在哪。'
                      '不要编造未给出的结果，150-300 字。',
                },
                <String, String>{'role': 'user', 'content': summary},
              ],
              maxTokens: 500,
              temperature: 0.2,
              source: '任务群汇总',
              agent: LlmAgentId.chat,
            )
            .timeout(const Duration(seconds: 30));
        if (text.trim().isNotEmpty) {
          summary = text.trim();
        }
      } catch (error, stackTrace) {
        AppLogger.instance.warn(
          'RemoteBot',
          '任务群汇总生成失败，使用模板总结：${complete.planId}',
          error: error,
          stackTrace: stackTrace,
        );
      }
    }
    service.finishBotPlan(planId: complete.planId, text: summary);
  }

  /// 主终端 Agent 的解析职责：把 @分身机器人 的自然语言变成一串设备动作。
  ///
  /// 2026-12 起不再「一次解析出一个动作」：主终端接手跑多步循环，每一步都是一
  /// 条单动作任务，拿到结果再决定下一步（多命令、按输出调整都靠这个）。
  /// 审批仍由服务端按名额的审批模式判定，聊天室只看一张进度卡 + 最终结论。
  void _handleBotParse(RemoteBotParseRequest request) {
    unawaited(_runBotParse(request));
  }

  Future<void> _runBotParse(RemoteBotParseRequest request) async {
    final service = _service;
    final llm = _llm;
    if (service == null || llm == null) {
      service?.sendBotParseResult(
        parseId: request.parseId,
        error: '主终端还没有装配大模型',
      );
      return;
    }
    // 收到解析请求时已经由服务端选为控制器；若等待配置期间控制权被移动主
    // 终端收走，不要再建 run/回执。
    if (service.isConnected && !service.holdsControl) {
      return;
    }
    LlmConfig? config;
    try {
      config = await _configLoader();
    } catch (error) {
      service.sendBotParseResult(
        parseId: request.parseId,
        error: '读取大模型配置失败：$error',
      );
      return;
    }
    if (config == null || !config.isConfigured) {
      service.sendBotParseResult(
        parseId: request.parseId,
        error: config?.keyLocked == true
            ? '主终端大模型 Key 已锁定，请先解锁保险箱'
            : '主终端尚未配置大模型',
      );
      return;
    }
    if (service.isConnected && !service.holdsControl) {
      return;
    }
    final runId = 'run_${ChatService.newConfirmId()}';
    // 先回执「接手了」，服务端据此建进度卡；之后的步骤帧挂在同一个 runId 下。
    service.sendBotParseResult(
      parseId: request.parseId,
      runId: runId,
      accepted: true,
    );
    final startedAt = DateTime.now();
    try {
      final agent = _DeviceAgentRun(
        service: service,
        request: request,
        runId: runId,
        llm: llm,
        config: config,
        capabilities: _capabilities,
      );
      final text = await agent.execute().timeout(agentRunBudget);
      if (service.isConnected && !service.holdsControl) {
        AppLogger.instance.info('RemoteBot', '多步执行因控制权切换中止');
        // 服务端可能还没感知到切换，主动回终态收敛进度卡与待审批步骤。
        service.cancelAgentRun(runId: runId, reason: '控制权已切换，这一步没有执行');
        return;
      }
      if (text.trim().isEmpty) {
        service.cancelAgentRun(runId: runId, reason: '没有得出可用结论');
        return;
      }
      service.finishAgentRun(runId: runId, text: text.trim());
      AppLogger.instance.info(
        'RemoteBot',
        '多步执行完成：${request.targetName}，'
            '耗时 ${DateTime.now().difference(startedAt).inSeconds}s',
      );
    } on _AgentRunAborted {
      AppLogger.instance.info('RemoteBot', '多步执行中止：控制权已切换（${request.parseId}）');
      // 不再继续下发步骤，但必须回中止终态：否则服务端 run 会一直停在
      // pending_approval，聊天室的「等待确认」卡片永远不收敛。
      service.cancelAgentRun(runId: runId, reason: '控制权已切换，这一步没有执行');
    } on TimeoutException {
      service.cancelAgentRun(runId: runId, reason: '执行超时');
    } catch (error, stackTrace) {
      AppLogger.instance.warn(
        'RemoteBot',
        '多步执行失败：${request.parseId}',
        error: error,
        stackTrace: stackTrace,
      );
      service.cancelAgentRun(runId: runId, reason: '执行失败：$error');
    }
  }

  /// 结构化任务：动作 id 与参数由主力端给出，本机只校验白名单后执行。
  ///
  /// 不再让分身自己「理解」指令——拆解与选择动作在主力端完成，
  /// 这样分身端可以完全不装配大模型。
  Future<void> _runStructuredTask(
    ChatService service,
    RemoteBotTask task,
    ChatBotDef bot,
  ) async {
    final actionId = task.actionId;
    if (!bot.capabilities.contains(actionId)) {
      _reportStatus(
        service,
        task,
        status: 'failed',
        note: '这台设备的机器人没有开放能力 $actionId',
      );
      return;
    }
    // 写操作失败后不能在本机重试：主力端重新派发才会重新走确认流程。
    final retryable = !bot.writeCapabilities.contains(actionId);
    _reportStatus(
      service,
      task,
      status: 'running',
      note: '正在执行 $actionId',
      retryable: retryable,
    );
    // 主题绑定了项目：先解析本机目录；本机还没下载时自动克隆并登记，
    // 为远程应用会话准备好工作环境。
    final projectPath = await _ensureProjectPath(service, task.projectId);
    if (task.projectId.isNotEmpty && projectPath.isEmpty) {
      _reportStatus(
        service,
        task,
        status: 'failed',
        note: '本机无法准备主题绑定的项目：自动下载失败，请检查项目远程地址或 Git 凭证',
      );
      return;
    }
    final startedAt = DateTime.now();
    final taskArgs = task.script.isEmpty
        ? task.args
        : <String, dynamic>{...task.args, 'script': task.script};
    final budget = actionId == 'runtime.run' || actionId == 'app.invoke'
        ? const Duration(minutes: 65)
        : totalBudget;
    // §6.1：取消探针与进度上报都绑定本次任务；执行结束（含失败/取消）后清掉
    // 取消标记，避免工作台重试同一任务时被误判成已取消。
    bool isCanceled() => _canceled.contains(task.taskId);
    try {
      // 服务端已经批准（人确认 / 主终端 LLM / 完全信任）时可以跳过
      // 聊天确认卡片，但 alwaysConfirm 动作（app.invoke / automation.run
      // / project.push）例外：它们在执行端必须再确认一次，approval 不能
      // 替代本机闸门。
      final runtime = _runtimeCapabilities(
        writeConfirmer:
            _writePolicy.canSkipLocalConfirm(
              actionId: actionId,
              approval: task.approval,
            )
            ? (BotWriteConfirmation _) async => true
            : (confirmation) =>
                  _requestWriteConfirm(confirmation, deferrable: true),
      );
      final result = await runtime
          .execute(
            actionId,
            args: taskArgs,
            // 与 executeAction 相同的双重白名单：本机登记 + 机器人声明。
            allowedCapabilities: bot.capabilities.toSet(),
            context: AgentCapabilityContext(
              topicId: task.topicId,
              projectId: task.projectId,
              sessionId: task.sessionId,
              approval: task.approval,
              requesterId: task.requesterId,
              requesterName: _requesterName(service, task.requesterId),
              taskId: task.taskId,
              botId: bot.id,
              allowedCapabilities: bot.capabilities.toSet(),
              workingDirectory: projectPath,
              // 流式动作（如 OpenCode 远程会话）逐行归一 phase 后回报过程态。
              onPhase: (phase, seq, note) {
                service.sendBotTaskStatus(
                  taskId: task.taskId,
                  status: 'progress',
                  note: note,
                  phase: phase,
                  seq: seq,
                );
              },
              isCanceled: isCanceled,
            ),
          )
          .timeout(budget);
      final text = result.trim();
      if (text.isEmpty) {
        _reportStatus(service, task, status: 'failed', note: '动作没有返回结果');
        return;
      }
      // §6.1：取消后 app.invoke 返回 reason=canceled；不能再当成功结果广播。
      if (_isCanceledInvokeResult(text) || isCanceled()) {
        _reportStatus(
          service,
          task,
          status: 'canceled',
          note: '已取消',
          retryable: retryable,
        );
        return;
      }
      // 远程应用会话的会话 id 与可读回复由 app.invoke 包装统一回传；
      // 解析不到时保留原始结果，避免普通动作/错误信息被吞掉。
      final parsed = parseAppInvokeReply(text);
      if (actionId == 'app.invoke' && parsed.isFailure) {
        _reportStatus(
          service,
          task,
          status: 'failed',
          note: parsed.failureText,
          retryable: retryable,
        );
        _record(task, status: AgentTaskStatus.failed, note: parsed.failureText);
        return;
      }
      final display = parsed.hasReply ? parsed.reply : text;
      await _sendResult(service, task, display, sessionId: parsed.sessionId);
      _record(
        task,
        status: AgentTaskStatus.success,
        note: '已完成',
        result: display,
      );
      AppLogger.instance.info(
        'RemoteBot',
        '结构化任务完成：${task.taskId}（$actionId），耗时 '
            '${DateTime.now().difference(startedAt).inMilliseconds}ms',
      );
    } on _WriteConfirmDeferred catch (deferred) {
      _rememberPausedConfirmTask(
        task,
        deferred.confirmId,
        deferred.confirmation,
        retryable: retryable,
      );
      _reportStatus(
        service,
        task,
        status: 'progress',
        note: '等待主终端确认：${deferred.confirmation.actionLabel}',
      );
      AppLogger.instance.info(
        'RemoteBot',
        '结构化任务转待确认：${task.taskId}（${deferred.confirmation.actionLabel}）',
      );
    } on TimeoutException {
      _reportStatus(
        service,
        task,
        status: 'timeout',
        note: '执行超时',
        retryable: retryable,
      );
    } catch (error, stackTrace) {
      AppLogger.instance.warn(
        'RemoteBot',
        '结构化任务失败：${task.taskId}（$actionId）',
        error: error,
        stackTrace: stackTrace,
      );
      _reportStatus(
        service,
        task,
        status: 'failed',
        note: '执行失败：$error',
        retryable: retryable,
      );
    } finally {
      _canceled.remove(task.taskId);
    }
  }

  /// `app.invoke` 取消结果：JSON 包装里 `reason == 'canceled'`（§6.1）。
  static bool _isCanceledInvokeResult(String text) {
    try {
      final decoded = jsonDecode(text);
      return decoded is Map && decoded['reason'] == 'canceled';
    } catch (_) {
      return false;
    }
  }

  /// 写操作确认：在终端聊天室发一张确认卡片，挂起等任意终端点按钮。
  ///
  /// 本机只负责发起和等待；谁点都一样（单人多终端场景），结果由服务端转发回来。
  ///
  /// [deferrable] 为 true（结构化任务）时，等待超时不再直接拒绝，而是抛出
  /// [_WriteConfirmDeferred] 让任务转「待确认」暂停，等主终端上线确认（含重连/
  /// 重启补发）后再继续执行。
  Future<bool> _requestWriteConfirm(
    BotWriteConfirmation confirmation, {
    bool deferrable = false,
  }) async {
    // 已通过原确认恢复执行：本次动作不再重复弹卡。
    final bypassKey = '${confirmation.taskId}\u0000${confirmation.actionId}';
    if (_approvedConfirmBypass.remove(bypassKey)) {
      AppLogger.instance.info(
        'RemoteBot',
        '使用已通过的确认恢复执行：${confirmation.actionId}',
      );
      return true;
    }
    // 远程应用会话首次确认后，本任务 + 本动作在 10 分钟内免确认；关机/重启这类
    // 不可撤销的动作例外，仍然每次都问。
    if (!BotWritePolicy.everyTimeConfirmActionIds.contains(
          confirmation.actionId,
        ) &&
        _writePolicy.hasComplexGrant(
          topicId: confirmation.topicId,
          actionId: confirmation.actionId,
        )) {
      AppLogger.instance.debug(
        'RemoteBot',
        '远程应用会话免确认窗口内：${confirmation.actionId}（${confirmation.topicId}）',
      );
      return true;
    }
    if (_writePolicy.shouldAutoApprove(
      requesterId: confirmation.requesterId,
      actionId: confirmation.actionId,
    )) {
      AppLogger.instance.info(
        'RemoteBot',
        '写操作按本地信任策略免确认：${confirmation.actionId} '
            '（${confirmation.requesterId}）',
      );
      return true;
    }
    final service = _service;
    if (service == null ||
        !service.isConnected ||
        confirmation.taskId.isEmpty ||
        confirmation.botId.isEmpty) {
      return false;
    }
    final confirmId = ChatService.newConfirmId();
    final completer = Completer<bool>();
    _pendingConfirms[confirmId] = completer;
    _pendingConfirmDetails[confirmId] = confirmation;
    service.sendBotConfirmRequest(
      confirmId: confirmId,
      botId: confirmation.botId,
      taskId: confirmation.taskId,
      actionLabel: confirmation.actionLabel,
      target: confirmation.target,
      requesterId: confirmation.requesterId,
      requesterName: confirmation.requesterName,
    );
    try {
      final approved = await completer.future.timeout(
        confirmTimeout,
        onTimeout: () {
          if (deferrable) {
            throw _WriteConfirmDeferred(confirmId, confirmation);
          }
          return false;
        },
      );
      AppLogger.instance.info(
        'RemoteBot',
        '写操作确认${approved ? '通过' : '未通过'}：${confirmation.actionLabel}',
      );
      return approved;
    } finally {
      _pendingConfirms.remove(confirmId);
      _pendingConfirmDetails.remove(confirmId);
    }
  }

  /// 连接态变化：断线重连后补发仍在等待的写确认请求。
  ///
  /// 请求帧可能在 socket 抖动的瞬间丢失，服务端没建起确认卡；用同一个
  /// `confirmId` 重发，服务端按消息 id 幂等忽略已存在的卡。
  void _handleServiceConnectionChanged() {
    final service = _service;
    if (service == null) {
      return;
    }
    final connected = service.isConnected;
    final reconnected = connected && !_serviceConnected;
    _serviceConnected = connected;
    if (!reconnected ||
        (_pendingConfirms.isEmpty && _pausedConfirmTasks.isEmpty)) {
      return;
    }
    var resent = 0;
    for (final entry in _pendingConfirmDetails.entries) {
      if (!_pendingConfirms.containsKey(entry.key)) {
        continue;
      }
      final confirmation = entry.value;
      service.sendBotConfirmRequest(
        confirmId: entry.key,
        botId: confirmation.botId,
        taskId: confirmation.taskId,
        actionLabel: confirmation.actionLabel,
        target: confirmation.target,
        requesterId: confirmation.requesterId,
        requesterName: confirmation.requesterName,
      );
      resent++;
    }
    // 暂停等待确认的任务：重连/重启后按原 confirmId 补发请求（服务端幂等）。
    for (final entry in _pausedConfirmTasks.entries) {
      final confirmation = entry.value.confirmation;
      service.sendBotConfirmRequest(
        confirmId: entry.key,
        botId: confirmation.botId,
        taskId: confirmation.taskId,
        actionLabel: confirmation.actionLabel,
        target: confirmation.target,
        requesterId: confirmation.requesterId,
        requesterName: confirmation.requesterName,
      );
      resent++;
    }
    if (resent > 0) {
      AppLogger.instance.info('RemoteBot', '重连后补发 $resent 条待确认请求');
    }
  }

  void _handleConfirmResult(
    String confirmId,
    bool approved,
    String responderName,
  ) {
    // 暂停等待确认的任务：恢复或明确失败，不再依赖内存里的 completer。
    final paused = _pausedConfirmTasks.remove(confirmId);
    if (paused != null) {
      _schedulePersistPausedConfirmTasks();
      unawaited(
        _resumePausedConfirmTask(
          confirmId,
          paused,
          approved: approved,
          responderName: responderName,
        ),
      );
    }
    final completer = _pendingConfirms.remove(confirmId);
    final details = _pendingConfirmDetails.remove(confirmId);
    if (completer == null || completer.isCompleted) {
      if (paused == null && completer == null && confirmId.isNotEmpty) {
        // 可能刚好处于「等待超时 → 暂停记录」之间的竞态窗口，暂存结果。
        if (_earlyConfirmResults.length >= 50) {
          _earlyConfirmResults.remove(_earlyConfirmResults.keys.first);
        }
        _earlyConfirmResults[confirmId] = (approved, responderName);
      }
      return;
    }
    if (approved && details != null) {
      unawaited(
        _writePolicy.recordApproval(
          requesterId: details.requesterId,
          actionId: details.actionId,
        ),
      );
      // 远程应用会话：记一条「本任务 10 分钟内同一动作免确认」的窗口。
      if (details.topicId.isNotEmpty) {
        unawaited(
          _writePolicy.recordComplexGrant(
            topicId: details.topicId,
            actionId: details.actionId,
          ),
        );
      }
    }
    AppLogger.instance.debug(
      'RemoteBot',
      '收到确认结果：$confirmId ${approved ? 'approve' : 'reject'} '
          'by ${responderName.isEmpty ? 'terminal' : responderName}',
    );
    completer.complete(approved);
  }

  void _rememberPausedConfirmTask(
    RemoteBotTask task,
    String confirmId,
    BotWriteConfirmation confirmation, {
    required bool retryable,
  }) {
    if (confirmId.isEmpty) {
      return;
    }
    final paused = _PausedConfirmTask(
      task: task,
      confirmation: confirmation,
      retryable: retryable,
      at: DateTime.now().millisecondsSinceEpoch,
    );
    final early = _earlyConfirmResults.remove(confirmId);
    if (early != null) {
      // 结果在暂停记录落盘前就到了：直接按终态处理，不再留下暂停记录。
      unawaited(
        _resumePausedConfirmTask(
          confirmId,
          paused,
          approved: early.$1,
          responderName: early.$2,
        ),
      );
      return;
    }
    _pausedConfirmTasks[confirmId] = paused;
    _schedulePersistPausedConfirmTasks();
  }

  Future<void> _resumePausedConfirmTask(
    String confirmId,
    _PausedConfirmTask paused, {
    required bool approved,
    required String responderName,
  }) async {
    final service = _service;
    final task = paused.task;
    if (approved) {
      if (!BotWritePolicy.everyTimeConfirmActionIds.contains(
        paused.confirmation.actionId,
      )) {
        await _writePolicy.recordApproval(
          requesterId: paused.confirmation.requesterId,
          actionId: paused.confirmation.actionId,
        );
        if (paused.confirmation.topicId.isNotEmpty) {
          await _writePolicy.recordComplexGrant(
            topicId: paused.confirmation.topicId,
            actionId: paused.confirmation.actionId,
          );
        }
      }
      _approvedConfirmBypass.add(
        '${task.taskId}\u0000${paused.confirmation.actionId}',
      );
      AppLogger.instance.info(
        'RemoteBot',
        '待确认任务已获批准，恢复执行：${task.taskId}'
            '${responderName.trim().isEmpty ? '' : '（$responderName）'}',
      );
      _enqueueTask(task);
      return;
    }
    final note = responderName.trim().isEmpty
        ? '主终端未批准或确认已过期，操作没有执行'
        : '$responderName 拒绝了操作，未执行';
    if (service != null) {
      _reportStatus(
        service,
        task,
        status: 'failed',
        note: note,
        retryable: paused.retryable,
      );
    }
    AppLogger.instance.info('RemoteBot', '待确认任务未通过：${task.taskId}：$note');
  }

  Future<void> _loadPausedConfirmTasks() async {
    try {
      final file = _pausedConfirmsFile;
      if (!await file.exists()) {
        return;
      }
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is! Map) {
        return;
      }
      final cutoff = DateTime.now()
          .subtract(const Duration(hours: 24))
          .millisecondsSinceEpoch;
      var loaded = 0;
      decoded.forEach((key, value) {
        if (value is! Map) {
          return;
        }
        final at = (value['at'] as num?)?.toInt() ?? 0;
        if (at < cutoff) {
          return;
        }
        final task = RemoteBotTask.tryParse(value['task']);
        if (task == null) {
          return;
        }
        final raw = value['confirmation'];
        final c = raw is Map ? Map<String, dynamic>.from(raw) : null;
        if (c == null) {
          return;
        }
        _pausedConfirmTasks['$key'] = _PausedConfirmTask(
          task: task,
          confirmation: BotWriteConfirmation(
            actionLabel: '${c['actionLabel'] ?? ''}',
            actionId: '${c['actionId'] ?? ''}',
            target: '${c['target'] ?? ''}',
            requesterId: '${c['requesterId'] ?? ''}',
            requesterName: '${c['requesterName'] ?? ''}',
            taskId: '${c['taskId'] ?? ''}',
            botId: '${c['botId'] ?? ''}',
            topicId: '${c['topicId'] ?? ''}',
          ),
          retryable: value['retryable'] == true,
          at: at,
        );
        loaded += 1;
      });
      if (loaded > 0) {
        AppLogger.instance.info('RemoteBot', '已恢复 $loaded 条待确认任务');
      }
    } catch (error, stackTrace) {
      AppLogger.instance.warn(
        'RemoteBot',
        '读取待确认任务失败，按空缓存继续',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }

  File get _pausedConfirmsFile =>
      File(p.join(_dataDirectory.path, 'chat', 'paused_confirm_tasks.json'));

  void _schedulePersistPausedConfirmTasks() {
    _pausedConfirmPersistChain = _pausedConfirmPersistChain.then(
      (_) => _persistPausedConfirmTasks(),
    );
  }

  Future<void> _persistPausedConfirmTasks() async {
    try {
      final file = _pausedConfirmsFile;
      await file.parent.create(recursive: true);
      final data = <String, Object?>{};
      _pausedConfirmTasks.forEach((key, entry) {
        final c = entry.confirmation;
        final task = entry.task;
        data[key] = <String, Object?>{
          'at': entry.at,
          'retryable': entry.retryable,
          'confirmation': <String, Object?>{
            'actionLabel': c.actionLabel,
            'actionId': c.actionId,
            'target': c.target,
            'requesterId': c.requesterId,
            'requesterName': c.requesterName,
            'taskId': c.taskId,
            'botId': c.botId,
            'topicId': c.topicId,
          },
          'task': <String, Object?>{
            'taskId': task.taskId,
            'botId': task.botId,
            'instruction': task.instruction,
            'requesterId': task.requesterId,
            'triggerMessageId': task.triggerMessageId,
            'topicId': task.topicId,
            'projectId': task.projectId,
            'sessionId': task.sessionId,
            'actionId': task.actionId,
            'args': task.args,
            'script': task.script,
            'context': task.context,
            'approval': task.approval,
          },
        };
      });
      await file.writeAsString(jsonEncode(data));
    } catch (error, stackTrace) {
      AppLogger.instance.warn(
        'RemoteBot',
        '写入待确认任务失败',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }

  ChatBotDef? _findBot(ChatService service, String botId) {
    for (final bot in service.bots) {
      if (bot.id == botId) {
        return bot;
      }
    }
    return null;
  }

  /// 触发者显示名；写操作确认框要显示「谁触发的」，拿不到就回退成终端 id。
  String _requesterName(ChatService service, String requesterId) {
    for (final member in service.members) {
      if (member.id == requesterId && member.name.trim().isNotEmpty) {
        return member.name;
      }
    }
    return requesterId;
  }
}

/// 多步执行里等一步返回的预算。
///
/// 一步可能要连过两道人工确认：服务端审批卡 10 分钟 + 执行端写确认卡 10 分钟，
/// 之后再算执行时间。设备侧 runtime.run / runtime.shell 的 timeoutMs 上限
/// 30 分钟（默认 3 分钟），app.invoke 的子动作最长 5 分钟。外层等待必须覆盖
/// 「两道审批 + 执行」，否则会在设备仍在等人确认时就先判超时。
Duration agentStepWaitBudget(String actionId, Map<String, dynamic> args) {
  const approvalWait = Duration(minutes: 21);
  const margin = Duration(minutes: 3);
  if (actionId == 'runtime.run' || actionId == 'runtime.shell') {
    final raw = args['timeoutMs'];
    final timeoutMs = raw is num ? raw.toInt().clamp(1000, 1800000) : 180000;
    return approvalWait + Duration(milliseconds: timeoutMs) + margin;
  }
  if (actionId == 'runtime.replay' || actionId == 'runtime.rollback') {
    return approvalWait + const Duration(minutes: 30) + margin;
  }
  if (actionId == 'app.invoke') {
    return approvalWait + const Duration(minutes: 5) + margin;
  }
  return approvalWait + const Duration(minutes: 3) + margin;
}

/// 主终端设备代理：一次 @分身 指令的多步执行。
///
/// 每一步都是一个独立的单动作任务（`runtime.run` 包一条 shell，或一个结构化
/// 能力），下发后等设备结果，再让模型决定下一步——「多条命令、按输出调整」
/// 就靠这个循环。审批仍由服务端按名额的审批模式判定，这里只出复核结论。
class _DeviceAgentRun {
  _DeviceAgentRun({
    required this.service,
    required this.request,
    required this.runId,
    required this.llm,
    required this.config,
    required this.capabilities,
  });

  final ChatService service;
  final RemoteBotParseRequest request;
  final String runId;
  final LlmService llm;
  final LlmConfig config;
  final BotCapabilities capabilities;

  /// 最多几轮工具调用：够覆盖十几条命令的排查，又不至于无限打转。
  static const int maxSteps = 8;

  bool get _hasRuntime =>
      request.capabilities.any((spec) => spec.id == 'runtime.run');

  bool get _hasOtherActions =>
      request.capabilities.any((spec) => spec.id != 'runtime.run');

  /// 本机仍是已连接的控制器才允许继续下发步骤；控制权切换后当前多步 run 停止。
  bool _canControl() => service.isConnected && service.holdsControl;

  Future<String> execute() async {
    if (!_canControl()) {
      throw const _AgentRunAborted();
    }
    final tools = <BotTool>[
      if (_hasRuntime) _DeviceCommandTool(this),
      if (_hasOtherActions) _DeviceActionTool(this),
    ];
    final runner = ChatBotRunner(
      service: service,
      llm: llm,
      configLoader: () async => config,
      tools: tools,
      maxIterations: maxSteps,
      requestTimeout: const Duration(seconds: 45),
      totalBudget: const Duration(minutes: 65),
    );
    return runner.generateForAgentRun(
      instruction: request.instruction,
      systemPrompt: _systemPrompt(),
      config: config,
    );
  }

  String _systemPrompt() {
    final buffer = StringBuffer();
    final hasShell = request.capabilities.any(
      (spec) => spec.id == 'runtime.shell',
    );
    final hasClone = request.capabilities.any(
      (spec) => spec.id == 'project.clone',
    );
    buffer
      ..writeln(
        '你是主终端上的任务调度员：把用户的一句需求拆成若干步，逐步在设备'
        '「${request.targetName}」上执行，每拿到一步结果再决定下一步。',
      )
      ..writeln('规则：')
      ..writeln('- 一次只下发一步，必须等结果回来再决定下一步，不要假设或编造结果。');
    if (_hasRuntime) {
      buffer.writeln(
        '- 需要跑 shell 命令时用 device_command（解释器按设备平台选择：'
        'Windows 用 powershell，macOS / Linux 用 bash）。',
      );
    } else if (hasShell) {
      buffer.writeln(
        '- 这台设备没有 device_command；需要跑 shell 命令时用 device_action 调 '
        'runtime.shell（参数 script），说明里写清楚要做什么。',
      );
    }
    if (hasClone) {
      buffer.writeln(
        '- 克隆账号里的工程用 device_action 调 project.clone，传 projectId'
        '（或工程名）；不要自己拼 git clone。',
      );
    }
    buffer
      ..writeln('- 需要读设备状态、操作应用时用 device_action 调对应能力。')
      ..writeln('- 写操作可能会在聊天室里弹出确认卡，等待是正常的。')
      ..writeln(
        '- 目标已达成时不要再调用工具，直接用一两句话总结做了什么、结果如何；'
        '不要复述整段输出，不要声称执行过没有下发的命令。',
      )
      ..writeln(
        '- 某一步失败时说明卡在哪、设备报了什么错；可以换个方式重试，'
        '但同一步骤最多重试两三次。',
      )
      ..writeln('- 不要碰凭据、密钥、备份目录这类敏感文件。');
    final platform = request.targetPlatform.trim();
    buffer.writeln(
      '设备平台：${platform.isEmpty ? '未知' : platform}；'
      '审批模式：${request.approvalMode}。',
    );
    if (request.capabilities.isNotEmpty) {
      buffer.writeln('设备开放的能力：');
      for (final spec in request.capabilities) {
        final params = spec.hasParameters
            ? ' 参数：${jsonEncode(spec.parameters)}'
            : '';
        buffer.writeln(
          '- ${spec.id}${spec.write ? '（写操作）' : ''}：${spec.description}$params',
        );
      }
    }
    if (request.accountProjects.isNotEmpty) {
      buffer
        ..writeln()
        ..writeln('账号里的工程（克隆时用 device_action 调 project.clone，优先传 projectId）：');
      for (final project in request.accountProjects) {
        final alias = project.alias.isNotEmpty && project.alias != project.name
            ? '，别名：${project.alias}'
            : '';
        final group = project.group.isEmpty ? '' : '，分组：${project.group}';
        buffer.writeln(
          '- ${project.name}（id: ${project.id}$alias$group）：'
          '${project.cloneable ? '可克隆' : '无远程地址，不可克隆'}',
        );
      }
      buffer.writeln('- 主题绑定了分身尚未下载的工程时解析会被拒；克隆请在大厅或未绑定工程的主题里发起。');
    }
    if (request.accountProjectGroups.isNotEmpty) {
      buffer
        ..writeln()
        ..writeln(
          '账号里的工程分组（整组下载用 device_action 调 project.group.clone，传 groupId）：',
        );
      for (final group in request.accountProjectGroups) {
        buffer.writeln(
          '- ${group.name}（groupId: ${group.id}，${group.projectIds.length} 个工程）',
        );
      }
      buffer.writeln(
        '- 用户要求下载整个分组时优先用 project.group.clone，不要逐个调用 project.clone。',
      );
    }
    if (request.runtimePolicy.isNotEmpty) {
      buffer
        ..writeln()
        ..writeln('设备运行时策略（路径 jail 与命令白名单），越界会被设备拒绝：')
        ..writeln(jsonEncode(request.runtimePolicy));
    }
    if (request.context.isNotEmpty) {
      buffer
        ..writeln()
        ..writeln('最近聊天记录：')
        ..writeln(request.context.join('\n'));
    }
    return buffer.toString().trim();
  }

  /// 下发一步并等它收敛；返回给模型的永远是一段 JSON 文本。
  Future<String> dispatch({
    required String actionId,
    required Map<String, dynamic> args,
    required String script,
    required String instruction,
    required String reason,
  }) async {
    // 控制权已经切走（移动主终端上线或断线切换）：不再下发后续步骤。
    if (!_canControl()) {
      throw const _AgentRunAborted();
    }
    // runtime.run 等脚本能力把脚本走独立字段（不受 args 大小限制），但能力
    // 契约把 script 列为必填参数：校验前先并回入参，否则本地校验就把这一步拒了。
    final validationArgs = script.isEmpty
        ? args
        : <String, dynamic>{...args, 'script': script};
    final invalid = capabilities.validateParsedTask(
      request.specFor(actionId),
      validationArgs,
      targetPlatform: request.targetPlatform,
    );
    if (invalid != null) {
      return jsonEncode(<String, dynamic>{'ok': false, 'message': invalid});
    }
    final scriptMode = '${args['mode'] ?? ''}'.trim().toLowerCase();
    final runtimeRead = actionId == 'runtime.run' && scriptMode != 'write';
    final spec = request.specFor(actionId);
    var verdict = '';
    var risk = '';
    var grade = '';
    var reviewReason = reason;
    if (request.approvalMode == 'auto') {
      // 只有可能被自动放行的脚本才值得多花一次预检往返。
      Map<String, Object?> preflight = const <String, Object?>{};
      if (request.allowWriteAuto &&
          actionId == 'runtime.run' &&
          script.isNotEmpty &&
          request.capabilities.any((item) => item.id == 'runtime.check')) {
        preflight = preflightFactsOf(
          await service.requestPreflight(
            botId: request.targetBotId,
            actionId: actionId,
            args: args,
            script: script,
            mode: scriptMode,
            timeout: const Duration(seconds: 8),
          ),
        );
      }
      try {
        var review = await CommandReviewer(llm: llm)
            .review(
              CommandReviewRequest(
                instruction: instruction,
                targetName: request.targetName,
                actionId: actionId,
                args: args,
                write: spec?.write == true && !runtimeRead,
                sensitive: spec?.risk == 'sensitive',
                allowWriteAuto: request.allowWriteAuto,
                allowMediumAuto: request.allowMediumAuto,
                script: script,
                scriptMode: scriptMode,
                runtimePolicy: request.runtimePolicy,
                preflight: preflight,
                source: '主终端任务审批',
              ),
            )
            .timeout(const Duration(seconds: 25));
        review = enforceDryRunGrade(
          review,
          preflight,
          allowMediumAuto: request.allowMediumAuto,
        );
        if (review.isReject) {
          return jsonEncode(<String, dynamic>{
            'ok': false,
            'status': 'rejected',
            'message':
                '复核器拒绝了这一步：${review.reason.isEmpty ? '风险不明确' : review.reason}',
          });
        }
        verdict = review.verdict;
        risk = review.risk;
        if (reviewReason.isEmpty) {
          reviewReason = review.reason;
        }
        final dry = preflight['dryRun'];
        grade = dry is Map ? '${dry['grade'] ?? ''}'.trim() : '';
      } catch (error) {
        // 审批调用失败时不能自行放行：降级为人工确认。
        verdict = 'confirm';
        if (reviewReason.isEmpty) {
          reviewReason = '自动审批失败，转人工确认：$error';
        }
      }
    }
    if (!_canControl()) {
      throw const _AgentRunAborted();
    }
    final stepId = service.dispatchAgentStep(
      runId: runId,
      botId: request.targetBotId,
      actionId: actionId,
      args: args,
      script: script,
      instruction: instruction,
      reason: reviewReason,
      verdict: verdict,
      risk: risk,
      grade: grade,
    );
    if (stepId == null) {
      return jsonEncode(<String, dynamic>{
        'ok': false,
        'message': '云端连接已断开，这一步没有下发',
      });
    }
    final result = await service.waitForAgentStepResult(
      stepId,
      timeout: agentStepWaitBudget(actionId, args),
    );
    if (!_canControl()) {
      throw const _AgentRunAborted();
    }
    if (result == null) {
      return jsonEncode(<String, dynamic>{
        'ok': false,
        'status': 'timeout',
        'message': '这一步在预算内没有返回结果',
      });
    }
    // 设备能力常以 `{"ok":false,"message":...}` 表达业务失败（任务传输本身算
    // 成功）。不能只看任务态 success：顶层的 ok/error 要如实反映这一步结果，
    // 否则模型会把「被拒绝 / 参数不合法」当成执行成功继续往下走。
    var ok = result.isSuccess;
    var error = result.error;
    if (ok) {
      final trimmed = result.output.trim();
      if (trimmed.startsWith('{') && !result.truncated) {
        try {
          final decoded = jsonDecode(trimmed);
          if (decoded is Map && decoded['ok'] == false) {
            ok = false;
            final rawMessage = decoded['message'] ?? decoded['error'];
            if (error.isEmpty && rawMessage is String) {
              error = rawMessage.trim();
            }
          }
        } on FormatException {
          // 非 JSON 输出按成功处理，原样交给模型。
        }
      }
    }
    return jsonEncode(<String, dynamic>{
      'ok': ok,
      'status': result.status,
      'output': result.output,
      if (error.isNotEmpty) 'error': error,
      if (result.truncated) 'truncated': true,
    });
  }
}

/// `device_command` 在目标平台上使用的 `exec.script` 解释器。
///
/// Windows 上没有预装 bash：用系统自带的 powershell（Windows PowerShell
/// 5.1，不要求安装 pwsh 7）；其余平台沿用 bash。名字必须出现在执行端的
/// 解释器白名单里（worker `RuntimePolicyFile.execInterpretersFor` 已在
/// Windows 默认白名单中放行 powershell / pwsh）。
String deviceCommandInterpreterFor(String targetPlatform) {
  final normalized = targetPlatform.trim().toLowerCase();
  return normalized == 'windows' ? 'powershell' : 'bash';
}

/// 在目标设备上跑一条 shell 命令（包成 `runtime.run` 的写脚本）。
class _DeviceCommandTool implements BotTool {
  const _DeviceCommandTool(this.run);

  final _DeviceAgentRun run;

  @override
  String get name => 'device_command';

  @override
  String get description =>
      '在目标设备上执行一条 shell 命令，返回退出码、stdout 与 stderr。'
      '解释器按设备平台自动选择：macOS / Linux 用 bash，Windows 用 powershell。'
      '一次一条命令；需要多条就分多次调用，每次按上一条的结果决定下一条。'
      '不传 cwd 时命令在本次运行的沙盒工作区里执行；要动工程请传工程根目录。';

  @override
  Map<String, dynamic> get parameters => <String, dynamic>{
    'type': 'object',
    'properties': <String, dynamic>{
      'command': <String, dynamic>{
        'type': 'string',
        'description': '完整 shell 命令，由设备平台的默认 shell 执行（Windows 为 powershell）',
      },
      'cwd': <String, dynamic>{
        'type': 'string',
        'description': '可选：工作目录（绝对路径），必须落在设备允许的路径里',
      },
      'timeoutSec': <String, dynamic>{
        'type': 'integer',
        'description': '超时秒数，默认 120，最大 1800',
      },
      'note': <String, dynamic>{
        'type': 'string',
        'description': '可选：一句话说明这一步做什么',
      },
    },
    'required': <String>['command'],
  };

  @override
  Future<String> execute(Map<String, dynamic> args, ChatService service) {
    final command = '${args['command'] ?? ''}'.trim();
    if (command.isEmpty) {
      return Future<String>.value(
        jsonEncode(<String, dynamic>{'ok': false, 'message': '缺少 command'}),
      );
    }
    final cwd = '${args['cwd'] ?? ''}'.trim();
    final rawTimeout = args['timeoutSec'];
    final timeoutSec = rawTimeout is num
        ? rawTimeout.toInt().clamp(5, 1800)
        : 120;
    final note = '${args['note'] ?? ''}'.trim();
    final interpreter = deviceCommandInterpreterFor(run.request.targetPlatform);
    final script =
        'const r = await app.exec.script(${jsonEncode(interpreter)}, ${jsonEncode(command)});\n'
        'return {exitCode: r.exitCode, stdout: r.stdout, stderr: r.stderr, '
        'truncated: r.truncated === true};';
    return run.dispatch(
      actionId: 'runtime.run',
      args: <String, dynamic>{
        'mode': 'write',
        'timeoutMs': timeoutSec * 1000,
        if (cwd.isNotEmpty) 'cwd': cwd,
      },
      script: script,
      instruction: note.isEmpty ? '设备命令：$command' : note,
      reason: '多步执行：$command',
    );
  }
}

/// 调用目标设备上的一个结构化能力（读状态、操作应用等）。
class _DeviceActionTool implements BotTool {
  const _DeviceActionTool(this.run);

  final _DeviceAgentRun run;

  @override
  String get name => 'device_action';

  @override
  String get description =>
      '在目标设备上执行一个已开放的能力（动作 id 见设备能力清单），'
      '返回设备给出的结果。参数按能力说明里的 parameters 填写。';

  @override
  Map<String, dynamic> get parameters => <String, dynamic>{
    'type': 'object',
    'properties': <String, dynamic>{
      'action': <String, dynamic>{
        'type': 'string',
        'enum': <String>[
          for (final spec in run.request.capabilities)
            if (spec.id != 'runtime.run') spec.id,
        ],
        'description': '动作 id',
      },
      'args': <String, dynamic>{
        'type': 'object',
        'description': '动作参数；没有参数就传空对象',
      },
      'note': <String, dynamic>{
        'type': 'string',
        'description': '可选：一句话说明这一步做什么',
      },
    },
    'required': <String>['action'],
  };

  @override
  Future<String> execute(Map<String, dynamic> args, ChatService service) {
    final actionId = '${args['action'] ?? ''}'.trim();
    if (actionId.isEmpty) {
      return Future<String>.value(
        jsonEncode(<String, dynamic>{'ok': false, 'message': '缺少 action'}),
      );
    }
    final rawArgs = args['args'];
    final taskArgs = rawArgs is Map
        ? rawArgs.map((key, value) => MapEntry('$key', value))
        : <String, dynamic>{};
    final note = '${args['note'] ?? ''}'.trim();
    return run.dispatch(
      actionId: actionId,
      args: taskArgs,
      script: '',
      instruction: note.isEmpty ? '设备动作：$actionId' : note,
      reason: '多步执行：$actionId',
    );
  }
}

/// 多步执行因控制权切换中止（不是业务失败，但必须回中止终态收敛进度卡）。
class _AgentRunAborted implements Exception {
  const _AgentRunAborted();
}

/// 结构化任务等待写操作确认超时：主终端可能离线，任务转「待确认」暂停。
class _WriteConfirmDeferred implements Exception {
  const _WriteConfirmDeferred(this.confirmId, this.confirmation);

  final String confirmId;
  final BotWriteConfirmation confirmation;

  @override
  String toString() => '等待主终端确认：${confirmation.actionLabel}';
}

/// 暂停等待确认的结构化任务现场（落盘可跨重启恢复）。
class _PausedConfirmTask {
  const _PausedConfirmTask({
    required this.task,
    required this.confirmation,
    required this.retryable,
    required this.at,
  });

  final RemoteBotTask task;
  final BotWriteConfirmation confirmation;
  final bool retryable;
  final int at;
}

/// 内核快照里没有、控制台要展示的字段。
class _TaskDisplay {
  const _TaskDisplay({
    required this.instruction,
    required this.requesterId,
    required this.retryable,
    required this.result,
  });

  final String instruction;
  final String requesterId;
  final bool retryable;
  final String result;
}

/// 已结束任务的终态回执，用于重连后服务端重发同一 taskId 时重放。
class _FinishedTaskReply {
  const _FinishedTaskReply({
    this.text,
    this.sessionId = '',
    this.status = '',
    this.note = '',
    this.retryable,
    this.at = 0,
  });

  /// 成功时的结果正文；null 表示这条是失败/超时/取消状态回报。
  final String? text;
  final String sessionId;
  final String status;
  final String note;
  final bool? retryable;

  /// 记录时刻（毫秒）。0 表示新产生、待 `_rememberFinishedTask` 打时间戳。
  final int at;
}

String _clipPlanText(String text, int limit) {
  final value = text.trim();
  return value.length > limit ? '${value.substring(0, limit)}…' : value;
}

/// 任务群编排的系统提示：约束模型只吐 JSON 子任务清单。
String groupPlanSystemPrompt(RemoteBotPlanRequest request) {
  final buffer = StringBuffer();
  buffer
    ..writeln(
      '你是任务群「${request.topicName}」的编排者：把用户目标拆成若干子任务，'
      '分给群内分身并行执行，之后由你汇总结果。',
    )
    ..writeln('只输出一个 JSON 对象，不要解释文字，不要代码块以外的内容：')
    ..writeln(
      '{"items":[{"targetTerminalId":"<目标终端 id>","instruction":"<子任务指令>"}]}',
    )
    ..writeln('规则：')
    ..writeln('- 每个目标最多一项；targetTerminalId 只能从下面「可用目标」里选。')
    ..writeln('- 子任务指令要具体、可直接交给该分身绑定的智能应用执行。')
    ..writeln('- 可以按平台或职责把同一目标拆给不同分身；不需要拆分时也要给至少一项。')
    ..writeln('- 离线的目标不要选。')
    ..writeln('绑定应用：${request.appId}；动作：${request.actionId}');
  final scope = request.scopeType == 'group' ? '分组' : '工程';
  buffer.writeln(
    '$scope：${request.projectId.isNotEmpty ? request.projectId : request.scopeId}',
  );
  buffer.writeln('可用目标：');
  for (final target in request.targets) {
    final platform = target.platform.trim();
    buffer.writeln(
      '- ${target.botName}（targetTerminalId: ${target.terminalId}'
      '${platform.isNotEmpty ? '，平台：$platform' : ''}）'
      '${target.online ? '' : '[离线，不要选]'}',
    );
  }
  if (request.context.isNotEmpty) {
    buffer
      ..writeln()
      ..writeln('最近聊天记录：')
      ..writeln(request.context.join('\n'));
  }
  return buffer.toString().trim();
}

/// 解析主终端 LLM 给出的子任务计划；只保留合法目标、每目标最多一项。
List<Map<String, String>>? parseGroupPlanItems(
  String raw,
  List<RemoteBotPlanTarget> targets,
) {
  final allowed = <String>{for (final target in targets) target.terminalId};
  var text = raw.trim();
  if (text.startsWith('```')) {
    final lines = text.split('\n');
    if (lines.isNotEmpty && lines.first.trim().startsWith('```')) {
      lines.removeAt(0);
    }
    if (lines.isNotEmpty && lines.last.trim() == '```') {
      lines.removeLast();
    }
    text = lines.join('\n').trim();
  }
  final start = text.indexOf('{');
  final end = text.lastIndexOf('}');
  if (start < 0 || end <= start) {
    return null;
  }
  try {
    final decoded = jsonDecode(text.substring(start, end + 1));
    if (decoded is! Map) {
      return null;
    }
    final rawItems = decoded['items'];
    if (rawItems is! List) {
      return null;
    }
    final items = <Map<String, String>>[];
    final used = <String>{};
    for (final rawItem in rawItems) {
      if (rawItem is! Map) {
        continue;
      }
      final target = '${rawItem['targetTerminalId'] ?? ''}'.trim();
      final instruction = '${rawItem['instruction'] ?? ''}'.trim();
      if (target.isEmpty || instruction.isEmpty) {
        continue;
      }
      if (!allowed.contains(target) || used.contains(target)) {
        continue;
      }
      used.add(target);
      items.add(<String, String>{
        'targetTerminalId': target,
        'instruction': instruction.length > 2000
            ? instruction.substring(0, 2000)
            : instruction,
      });
      if (items.length >= 16) {
        break;
      }
    }
    return items.isEmpty ? null : items;
  } catch (_) {
    return null;
  }
}
