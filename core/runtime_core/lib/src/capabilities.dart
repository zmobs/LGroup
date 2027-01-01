import 'dart:convert';
import 'dart:io';

import 'package:lgroup_capability_core/capability_core.dart';

import 'metrics.dart';
import 'protocol.dart';
import 'task_feed.dart';

class CapabilityException implements Exception {
  const CapabilityException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// 行式进度回报：`phase` 为归一阶段，`seq` 单调，`note` 为短摘要（≤80 字）。
typedef AgentPhaseReporter = void Function(String phase, int seq, String note);

/// 结构化运行事件回调（§3.3）：kind/seq/phase/text/tool/summary。
typedef AgentRunEventReporter = void Function(
  String kind,
  int seq,
  String phase,
  String text,
  String tool,
  String summary,
  Map<String, dynamic>? interaction,
  Map<String, dynamic>? artifact,
);

/// 执行端交互输入监听注册：宿主收到 `bot_task_input` 后调用已注册的监听。
typedef AgentInputListenerRegistrar = void Function(
  void Function(String interactionId, String answer) listener,
);

/// 交互卡过期通知监听：服务端推送 `bot_task_interaction_expired` 时回调。
typedef AgentInteractionExpiredListener = void Function(String interactionId);

/// 执行端需要用户在浏览器打开登录链接时的回调（如 WorkBuddy CLI 未登录）。
///
/// 凭证轮询与落盘留在执行端本机；宿主只负责把链接展示/打开给用户。
typedef AgentAuthRequiredReporter = void Function(
  String appId,
  String appName,
  String loginUrl,
);

/// 授权结束回调：成功或失败原因，供界面收起/更新授权提示。
typedef AgentAuthResultReporter = void Function(
  String appId,
  bool ok,
  String message,
);

/// 能力执行上下文：服务端派发任务时带下来的会话坐标与发起方。
///
/// 字段以纯数据为主：内核不关心确认弹窗怎么弹，宿主按这些字段自己决定
/// （worker 走控制面审批，主终端走聊天确认卡片）。[onPhase] / [isCanceled]
/// 是宿主提供的执行期回调（§6.1），只有支持行式进度的能力（如 `app.invoke`）
/// 会消费；未提供时行为与旧实现一致。
class AgentCapabilityContext {
  const AgentCapabilityContext({
    this.topicId = '',
    this.projectId = '',
    this.scopeType = '',
    this.scopeId = '',
    this.projectIds = const <String>[],
    this.inventoryRev = 0,
    this.sessionId = '',
    this.approval = '',
    this.context = const <String>[],
    this.requesterId = '',
    this.requesterName = '',
    this.taskId = '',
    this.botId = '',
    this.allowedCapabilities = const <String>{},
    this.workingDirectory = '',
    this.onPhase,
    this.onEvent,
    this.registerInputListener,
    this.registerInteractionExpiredListener,
    this.isCanceled,
    this.onAuthRequired,
    this.onAuthResult,
    this.attachments = const <AgentTaskAttachment>[],
  });

  final String topicId;
  final String projectId;
  final String scopeType;
  final String scopeId;
  final List<String> projectIds;
  final int inventoryRev;
  final String sessionId;
  final String approval;

  /// 方案/交接随任务下发的最近消息上下文；app.invoke 会把它拼在指令前。
  final List<String> context;

  /// 触发者终端 id 与展示名：写操作的确认框要显示「谁让你做的」。
  final String requesterId;
  final String requesterName;

  /// 本次任务的幂等 id 与目标机器人 id；写确认卡片要带着它们回房间。
  final String taskId;
  final String botId;

  /// 本次机器人声明的能力清单，执行端再校验一次（双重白名单）。
  final Set<String> allowedCapabilities;

  /// 宿主解析出的本机工作目录（已按项目绑定校验过），内核只透传不校验。
  final String workingDirectory;

  /// 行式进度上报（§6.1）：能力内部把事件归一成 phase 后回调宿主发进度帧。
  final AgentPhaseReporter? onPhase;

  /// 结构化运行事件回调；提供时宿主优先消费它，`onPhase` 仍保留给旧能力。
  final AgentRunEventReporter? onEvent;

  /// 注册交互回答监听（§3.4）：`bot_task_input` 到达时转发给正在运行的能力。
  final AgentInputListenerRegistrar? registerInputListener;

  /// 注册交互过期监听：`bot_task_interaction_expired` 到达时转发给能力。
  final void Function(AgentInteractionExpiredListener listener)?
  registerInteractionExpiredListener;

  /// 取消探针：收到 `bot_task_cancel` 后返回 true，能力应终止在途进程树。
  final bool Function()? isCanceled;

  /// 外部应用未登录需要浏览器授权时回调宿主；远端场景把它转成进度帧。
  final AgentAuthRequiredReporter? onAuthRequired;

  /// 授权结束回调；失败时 [AgentAuthResultReporter] 的 message 是失败原因。
  final AgentAuthResultReporter? onAuthResult;

  /// 随任务下发的输入附件；由宿主下载到任务工作区后再交给应用（app.invoke）。
  final List<AgentTaskAttachment> attachments;
}

/// 一条能力的「声明 + 执行器」。
///
/// core 不关心能力怎么落地：分身用Flutter侧能力、worker 用本机实现，只要按这个
/// 契约注册进来，[AgentCapabilities] 就统一负责白名单校验、spec 上报与执行分发。
class AgentCapability {
  const AgentCapability({
    required this.id,
    required this.description,
    required this.run,
    this.runWithContext,
    this.write = false,
    this.risk = 'standard',
    this.parameters = const <String, dynamic>{},
    this.actions = const <Map<String, dynamic>>[],
    this.specExtras = const <String, dynamic>{},
    this.platforms = const <String>{},
  });

  final String id;
  final String description;

  /// 支持该能力的终端平台 id；空集表示不限制平台。
  final Set<String> platforms;

  /// 执行器：入参是服务端下发的 args，返回值是回给触发者的文本。
  /// 抛 [CapabilityException] 会被 core 转成失败终态；其他异常由 [HeadlessRuntime] 兜住。
  ///
  /// 需要任务上下文时把逻辑放在 [runWithContext]，这里留一个「缺上下文」的
  /// 兜底实现即可：内核分发时优先用 [runWithContext]。
  final Future<String> Function(Map<String, dynamic> args) run;

  /// 需要任务上下文的执行器；存在时优先于 [run]。
  final Future<String> Function(
    Map<String, dynamic> args,
    AgentCapabilityContext context,
  )?
  runWithContext;

  final bool write;

  /// 风险级别：`standard` / `sensitive`。
  ///
  /// `sensitive` 表示会读到主力端私密数据（保险箱、日记等）；替身持有控制权时
  /// 服务端会拒绝这些动作，主终端自己派发不受影响。
  final String risk;

  final Map<String, dynamic> parameters;

  /// 元动作（如 `app.invoke`）下面的子动作清单，随 auth 帧上报。
  final List<Map<String, dynamic>> actions;

  /// 额外随 spec 上报的协议字段（例如 `app.invoke` 的应用投影：`apps` /
  /// `fallbackEngine` / `reportVersion` / `reportedAt`）。
  final Map<String, dynamic> specExtras;

  /// 与主力端 `BotCapabilities.specs` 同构：id / description / write / risk / parameters。
  Map<String, dynamic> get spec => <String, dynamic>{
    'id': canonicalCapabilityId(id),
    'description': description,
    'write': write,
    'risk': risk,
    'parameters': parameters,
    if (platforms.isNotEmpty) 'platforms': platforms.toList()..sort(),
    if (actions.isNotEmpty) 'actions': actions,
    ...specExtras,
  };
}

/// 能力表：内置只读能力 + 外部注入能力。
///
/// 默认只开放 [readOnlyIds] 三项只读动作，与无头原型的历史行为一致；worker /
/// 分身可在构造时通过 [capabilities] 注册自己的实现（同 id 会覆盖内置项），
/// 例如注册 `reminder.create` 这类写能力。上报的 spec 与执行入口都来自同一张表，
/// 不会出现「声明了却执行不了」或「能执行却没声明」的漂移。
class AgentCapabilities {
  AgentCapabilities({
    required this.feed,
    Future<SystemMetrics> Function()? metricsReader,
    DateTime Function()? clock,
    List<AgentCapability>? capabilities,
    Map<String, Object?> Function()? statusInfo,
    this.includeBuiltIns = true,
  }) : _metricsReader = metricsReader ?? readSystemMetrics,
       _clock = clock ?? DateTime.now,
       _statusInfo = statusInfo ?? _emptyStatusInfo {
    if (includeBuiltIns) {
      for (final capability in _builtInCapabilities()) {
        _handlers[canonicalCapabilityId(capability.id)] = capability;
      }
    }
    for (final capability in capabilities ?? const <AgentCapability>[]) {
      _handlers[canonicalCapabilityId(capability.id)] = capability;
    }
  }

  /// 宿主是否沿用内核的内置只读基线（`tasks.list` / `device.runtime.status` /
  /// `system.metrics`）。
  ///
  /// worker 没有自己的能力开关，靠这份基线起步；主终端三者都由
  /// `BotCapabilities` 实现（还带本机开关），必须传 `false`，否则关掉开关后
  /// 内核内置项还会把同名能力重新报上去。
  final bool includeBuiltIns;

  final AgentTaskFeed feed;
  final Future<SystemMetrics> Function() _metricsReader;
  final DateTime Function() _clock;

  /// `device.runtime.status` 里 `agent` 块的构建信息，由宿主注入
  /// （worker 用 `AgentBuildInfo.toJson`，主终端用应用版本与提交号）。
  final Map<String, Object?> Function() _statusInfo;

  static Map<String, Object?> _emptyStatusInfo() => const <String, Object?>{};
  final Map<String, AgentCapability> _handlers = <String, AgentCapability>{};

  /// 运行期注入/替换一条能力（例如委托模式下由主终端下发的宿主能力）。
  ///
  /// 同 id 会覆盖已有实现：宿主能力以主终端下发的描述与执行器为准。
  void register(AgentCapability capability) {
    _handlers[canonicalCapabilityId(capability.id)] = capability;
  }

  /// 移除一条能力（宿主能力下线时用）；不存在时静默忽略。
  void unregister(String actionId) {
    _handlers.remove(canonicalCapabilityId(actionId));
  }

  /// 无头原型默认开放的只读能力；外部注入同名能力时会覆盖默认实现。
  static const Set<String> readOnlyIds = <String>{
    'tasks.list',
    'device.runtime.status',
    'system.metrics',
  };

  /// 本次连接愿意接的全部动作，随 auth 帧上报。
  List<String> get actionIds => _handlers.keys.toList();

  /// 当前注册的全部能力（含尚未投影到 cube 的旧聊天能力）。
  ///
  /// 只给「兼容桥」与文档投影用；执行入口仍走 [execute] 的白名单校验。
  Iterable<AgentCapability> get all => _handlers.values;

  /// 其中被标记为写操作的动作。
  List<String> get writeActionIds => _handlers.values
      .where((capability) => capability.write)
      .map((capability) => canonicalCapabilityId(capability.id))
      .toList();

  List<Map<String, dynamic>> get specs =>
      _handlers.values.map((capability) => capability.spec).toList();

  bool supports(String actionId) =>
      _handlers.containsKey(canonicalCapabilityId(actionId));

  /// 按 id 取当前执行器；不存在时返回 null。
  AgentCapability? find(String actionId) =>
      _handlers[canonicalCapabilityId(actionId)];

  /// 双重白名单：本机支持 + 本次机器人的能力清单里声明过。
  Future<String> execute(
    String actionId, {
    Map<String, dynamic> args = const <String, dynamic>{},
    Set<String> allowedCapabilities = const <String>{},
    AgentCapabilityContext context = const AgentCapabilityContext(),
  }) async {
    final canonical = canonicalCapabilityId(actionId);
    final capability = _handlers[canonical];
    if (capability == null) {
      throw CapabilityException('本机不支持的能力：$canonical');
    }
    if (!allowedCapabilities.any(
      (id) => canonicalCapabilityId(id) == canonical,
    )) {
      throw CapabilityException('该机器人没有开放能力 $canonical');
    }
    final withContext = capability.runWithContext;
    return withContext == null
        ? capability.run(args)
        : withContext(args, context);
  }

  /// 默认只读能力。抽成独立方法，便于 [AgentCapabilities] 构造之外复用与测试。
  List<AgentCapability> _builtInCapabilities() => <AgentCapability>[
    AgentCapability(
      id: 'tasks.list',
      description: sharedCapabilitySpec('tasks.list')!.description,
      parameters: sharedCapabilitySpec('tasks.list')!.parameters,
      platforms: sharedCapabilitySpec('tasks.list')!.platforms,
      run: (args) async => _tasksList(args),
    ),
    AgentCapability(
      id: 'device.runtime.status',
      description: sharedCapabilitySpec('device.runtime.status')!.description,
      parameters: sharedCapabilitySpec('device.runtime.status')!.parameters,
      platforms: sharedCapabilitySpec('device.runtime.status')!.platforms,
      run: (_) async => _runtimeStatus(),
    ),
    AgentCapability(
      id: 'system.metrics',
      description: sharedCapabilitySpec('system.metrics')!.description,
      parameters: sharedCapabilitySpec('system.metrics')!.parameters,
      platforms: sharedCapabilitySpec('system.metrics')!.platforms,
      run: (_) async => _systemMetrics(),
    ),
  ];

  String _tasksList(Map<String, dynamic> args) {
    var limit = 20;
    final rawLimit = args['limit'];
    if (rawLimit != null) {
      if (rawLimit is! num) {
        throw const CapabilityException('limit 必须是数字');
      }
      limit = rawLimit.round().clamp(1, 50);
    }
    final rawScope = args['scope'];
    final scope = rawScope is String && rawScope.trim().isNotEmpty
        ? rawScope.trim().toLowerCase()
        : 'all';
    final snapshot = feed.snapshot(scope: scope, limit: limit);
    return jsonEncode(<String, Object?>{
      ...snapshot.toJson(),
      'note': 'Agent 的任务来自云端派发，重启后由服务端重新下发。',
    });
  }

  String _runtimeStatus() {
    return jsonEncode(<String, Object?>{
      'processRunning': true,
      'lifecycle': 'running',
      'vaultUnlocked': false,
      'automation': <String, Object?>{
        'initialized': false,
        'checkIntervalSeconds': 0,
        'lastCheckAt': null,
        'plannedCount': 0,
      },
      'reminders': <String, Object?>{
        'initialized': false,
        'pendingCount': 0,
        'checkIntervalSeconds': 0,
        'lastCheckAt': null,
      },
      'autoBackup': <String, Object?>{
        'initialized': false,
        'enabled': false,
        'times': <Object>[],
        'nextRunAt': null,
        'lastCheckAt': null,
      },
      'agent': <String, Object?>{
        // 带提交号的构建标签：排查「设备跑的是不是旧构建」的第一现场。
        ..._statusInfo(),
        'hostname': Platform.localHostname,
        'capabilities': actionIds,
      },
      'generatedAt': _clock().toIso8601String(),
      'note': 'Agent 默认不加载主力端的保险箱/自动化/提醒/备份调度；只读查询即时执行。',
    });
  }

  Future<String> _systemMetrics() async {
    final metrics = await _metricsReader();
    return jsonEncode(metrics.toJson());
  }
}
