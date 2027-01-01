import 'dart:async';

import 'package:lgroup_capability_core/capability_core.dart'
    show RemoteCapabilityProjection;
import 'package:lgroup_chat_core/lgroup_chat_core.dart'
    show
        ChatConnection,
        ChatConnectionClosed,
        ChatConnectionErrorKind,
        ChatConnectionPolicy,
        ChatLogger,
        ChatSocketBridge,
        DataWriteFrame,
        chatConnectionErrorHint,
        classifyChatConnectionError,
        dataWriteResponseType;

import 'bot_registry.dart';
import 'capabilities.dart';
import 'connection_config.dart';
import 'endpoint_info.dart';
import 'host_info.dart';
import 'protocol.dart';

/// 一条 `role=agent` 的常驻 WebSocket 连接。
///
/// socket、握手发送、心跳、pong 半死判定与重连退避统一由 chat_core 的
/// [ChatConnection] 实现——与主终端 `ChatSession` 共用同一套，不再各写一份。
/// 这里只负责握手帧内容、帧语义与任务回调。
///
/// 认证失败不重连——凭据/名额已被吊销时重连没有意义。
class AgentWsClient {
  AgentWsClient({
    required this.config,
    required String token,
    required this.logger,
    required this.bots,
    this.capabilities,
    this.capabilityProjectionProvider,
    this.inventoryStaleProvider,
    this.dialogDefaultEngineProvider,
    required this.endpoint,
    required this.onTokenRotated,
    required this.onTask,
    required this.onState,
    this.onPreflight,
    this.onQueryResult,
    this.onDataWriteResult,
    this.onDirectTicket,
    this.onDisconnected,
    this.onErrorKind,
    this.authDisplayName,
    this.runtimePolicy,
    this.appStatuses,
    this.projectsProvider,
    this.roles = const <String>['agent'],
    this.chatBridge,
    this.chatDisplayName,
    this.chatAvatar,
    this.pingInterval = const Duration(seconds: 25),
    this.reconnectBase = const Duration(seconds: 1),
    this.reconnectMax = const Duration(seconds: 30),
    String delegationId = '',
  }) : _token = token,
       _delegationId = delegationId;

  final RuntimeConnectionConfig config;
  final ChatLogger logger;
  final AgentBotRegistry bots;

  /// 仅给旧调用方/单测用的聊天能力表；协议 v2 生产路径改由
  /// [capabilityProjectionProvider] 从 cube 目录投影 auth 帧。
  final AgentCapabilities? capabilities;

  /// 每次握手前从 cube 目录重新取 auth 帧能力投影（动态子动作随账号清单刷新）。
  final RemoteCapabilityProjection Function()? capabilityProjectionProvider;

  /// 账号清单陈旧状态（P3）：随 auth 帧上报，供主终端提示「清单未同步」。
  final bool Function()? inventoryStaleProvider;

  /// 默认对话子动作开关状态：显式关闭时主终端提示「默认对话已关闭」。
  final bool Function()? dialogDefaultEngineProvider;

  /// 端身份：auth 帧里的 platform / artifact / version / purpose。
  final RuntimeEndpointInfo endpoint;

  /// auth 帧顶层 displayName 覆盖；为 null 时用 config.displayName。
  /// agent 模式按主工程约定传空串（不参与聊天成员展示）。
  final String? authDisplayName;

  /// 运行时策略快照（jail / 命令白名单 / 限额），随握手帧上报给主终端复核器。
  final Map<String, Object?>? runtimePolicy;

  /// 每次握手前重新采集应用状态：安装/卸载后重连即可刷新，不必重启进程。
  final Future<List<Map<String, Object?>>> Function()? appStatuses;

  /// 每次握手前重新采集本机工程清单（名称 + 远程地址，不含路径）。
  final Future<List<Map<String, dynamic>>> Function()? projectsProvider;

  /// 本次连接声明的角色。合并聊天后为 `['agent', 'chat']`。
  final List<String> roles;

  /// 合并聊天时，把同一条 socket 的原始帧桥接给 `ChatSession`。
  ///
  /// 非空时本连接同时承担 `agent` + `chat`：执行任务与聊天共用一条 WebSocket，
  /// 心跳/重连/在线判定都只有一份。为空时保持旧的两条连接行为。
  final ChatSocketBridge? chatBridge;

  /// 合并连接写入 auth 帧的聊天显示名 / 头像（会话内可被用户改）。
  final String Function()? chatDisplayName;
  final String Function()? chatAvatar;

  String _token;
  String get token => _token;

  /// 主终端执行委托票据 id；为空表示普通终端凭据连接。
  String _delegationId;
  String get delegationId => _delegationId;
  bool get isDelegated => _delegationId.isNotEmpty;

  /// 收到轮换推送后持久化新 Token；返回 false 表示拒绝，保持旧连接。
  final Future<bool> Function(String newToken) onTokenRotated;

  /// 收到 `bot_task` 后的处理器；由调用方决定执行什么能力。
  final Future<void> Function(AgentTask task) onTask;

  /// 收到主终端的只读预检请求（`preflight`）；由执行层编译脚本并回包。
  final Future<void> Function(Map<String, dynamic> frame)? onPreflight;

  /// 连接状态变化：`connected` 为是否已就绪，`error` 为空表示无错误。
  final void Function(bool connected, String error) onState;

  /// 收到任意 `<domain>.query.result` 结果帧，交给对应领域的查询客户端。
  ///
  /// 只有 [kDataQueryDomains] 内领域的帧会回调，其它结果帧按未知帧忽略。
  final void Function(Map<String, dynamic> frame)? onQueryResult;

  /// 收到主终端写入公钥/写入或上传回帧（`terminal.key.result` /
  /// `data.write.result` / `data.upload.ack` / `data.upload.result`）。
  final void Function(Map<String, dynamic> frame)? onDataWriteResult;

  /// 收到云端下发的局域网直连票据（`direct_ticket` 帧）。
  ///
  /// 由 `LanDirectHost.acceptDirectTicketFrame` 消费；未挂载时票据帧被忽略，
  /// 局域网直连保持关闭。
  final void Function(Map<String, dynamic> frame)? onDirectTicket;

  /// 连接断开时通知（用于清空在途查询的等待者）。
  final void Function()? onDisconnected;

  /// 错误分类变化：DNS 故障时宿主可记入 status 并尝试刷新本机 DNS 缓存。
  final void Function(ChatConnectionErrorKind kind)? onErrorKind;

  final Duration pingInterval;
  final Duration reconnectBase;
  final Duration reconnectMax;

  ChatConnection? _connection;
  final Set<String> _canceled = <String>{};
  final StreamController<Map<String, dynamic>> _taskInputController =
      StreamController<Map<String, dynamic>>.broadcast();
  final StreamController<Map<String, dynamic>> _interactionExpiredController =
      StreamController<Map<String, dynamic>>.broadcast();

  /// 交互回答帧（`bot_task_input`）流：执行层把它转发给正在运行的能力。
  Stream<Map<String, dynamic>> get taskInputs => _taskInputController.stream;

  /// 交互过期帧（`bot_task_interaction_expired`）流：执行层据此终止等待。
  Stream<Map<String, dynamic>> get interactionExpireds =>
      _interactionExpiredController.stream;

  bool get isConnected => _connection?.isOpen ?? false;

  /// 底层连接实现；懒创建，socket / 心跳 / 重连都由它持有。
  ChatConnection get _conn => _connection ??= _createConnection();

  ChatConnection _createConnection() {
    return ChatConnection(
      logger: logger,
      logTag: 'WS',
      policy: ChatConnectionPolicy(
        pingInterval: pingInterval,
        pongSilenceTimeout: pingInterval * 3,
        reconnectBase: reconnectBase,
        reconnectMax: reconnectMax,
      ),
      resolveUrl: () async => config.wsUrl,
      buildAuth: _buildAuth,
      onFrame: _onData,
      // 合并聊天的帧同步：socket 收到什么，ChatSession 就收到什么。
      // 放在 ChatConnection 层做镜像而不是在 _onData 里手写，避免新增帧类型时
      // 只处理了 agent 分支、忘记喂给聊天（表现是「显示已连接但收发都没有」）。
      onFrameMirror: (frame) => chatBridge?.addFrame(frame),
      onErrorClassified: (kind, _) => onErrorKind?.call(kind),
      onConnectFailed: (error) {
        final kind = classifyChatConnectionError(error);
        final hint = kind == ChatConnectionErrorKind.dns
            ? '${chatConnectionErrorHint(kind)}；'
            : '';
        onState(false, '连接失败：${hint}$error');
      },
      onSocketError: (error) {
        onState(false, '连接异常：$error');
      },
      onPongSilenceTimeout: () {
        onState(false, '连接无响应，正在重连');
      },
      onClosed: _handleClosed,
    );
  }

  /// 阻塞运行到 [stop] 被调用或认证失败。
  Future<void> run() => _conn.run();

  /// 供执行层回报任务状态；未连接时静默丢弃。
  void sendFrame(Map<String, dynamic> frame) => _conn.send(frame);

  /// 该任务是否已被触发者取消（§6.1）：执行层收到 `bot_task_cancel` 后，
  /// 能力内部据此终止在途进程树。
  bool isTaskCanceled(String taskId) => _canceled.contains(taskId);

  /// 能力清单变化后立刻重连一次，让 auth 帧重新上报 capabilities/specs。
  ///
  /// 账号启用清单改了应用集合时，服务端名册必须跟着变；不断开的话下一次
  /// 心跳不会带新清单，界面会出现「配置改了、候选还是旧动作」。
  void refreshRegistration() {
    _connection?.reconnectNow();
  }

  /// 睡眠唤醒 / 网络切换时由宿主调用：打断退避、尽快重探云端。
  ///
  /// [forceReconnect] 为 true 时即使 socket 仍开着也主动断开重建：
  /// 网络切换后旧连接可能已是半开，单纯等心跳要等满 75s 半死判定。
  void notifyNetworkChanged({bool forceReconnect = false}) {
    _connection?.notifyNetworkChanged(forceReconnect: forceReconnect);
  }

  /// 主终端续签委托票据后更新内存凭据并重连；不写任何本地凭据文件。
  void updateDelegation({
    required String ticket,
    required String delegationId,
  }) {
    final normalizedTicket = ticket.trim();
    final normalizedId = delegationId.trim();
    if (normalizedTicket.isEmpty || normalizedId.isEmpty) {
      throw ArgumentError('委托票据与 delegationId 不能为空');
    }
    _token = normalizedTicket;
    _delegationId = normalizedId;
    _connection?.reconnectNow(code: 4001, reason: 'delegation updated');
  }

  Future<void> stop() async {
    await _connection?.stop();
    chatBridge?.markClosed();
  }

  /// 每次握手现算的 auth 帧：主机名 / IP / 应用状态 / 工程清单都可能变。
  Future<Map<String, dynamic>> _buildAuth() async {
    // 主机名 / IP 每次连接现算：换网络后重连就能把新地址带回服务端。
    final hostInfo = await AgentHostInfo.detect();
    List<Map<String, Object?>>? apps;
    final appProbe = appStatuses;
    if (appProbe != null) {
      try {
        apps = await appProbe();
      } catch (error) {
        // 状态快照失败不能拖垮握手：服务端会保留上次快照。
        logger.warn('App', '采集应用状态失败：$error');
      }
    }
    List<Map<String, dynamic>>? projects;
    final projectProbe = projectsProvider;
    if (projectProbe != null) {
      try {
        projects = await projectProbe();
      } catch (error) {
        logger.warn('Project', '采集本机工程清单失败，本次不上报：$error');
      }
    }
    final bridge = chatBridge;
    final mergedRoles = bridge == null
        ? roles
        : <String>[
            for (final role in <String>{'agent', ...roles, 'chat'}) role,
          ];
    if (bridge != null) {
      bridge.bindSender(sendFrame);
      bridge.markOpen();
    }
    final projection = capabilityProjectionProvider?.call();
    final legacy = capabilities;
    if (projection == null && legacy == null) {
      throw StateError(
        'AgentWsClient 需要 capabilityProjectionProvider 或 capabilities',
      );
    }
    return buildAuthFrame(
      terminalId: config.terminalId,
      token: token,
      room: config.room,
      displayName: bridge == null
          ? (authDisplayName ?? config.displayName)
          : (chatDisplayName?.call() ?? config.displayName),
      avatar: bridge == null ? '' : (chatAvatar?.call() ?? ''),
      capabilities: projection?.capabilities ?? legacy!.actionIds,
      capabilitySpecs: projection?.capabilitySpecs ?? legacy!.specs,
      writeCapabilities:
          projection?.writeCapabilities ?? legacy!.writeActionIds,
      inventoryStale: inventoryStaleProvider?.call(),
      dialogDefaultEngineEnabled: dialogDefaultEngineProvider?.call(),
      runtimePolicy: runtimePolicy,
      apps: apps,
      projects: projects,
      endpoint: endpoint,
      hostname: hostInfo.hostname,
      ips: hostInfo.ips,
      roles: mergedRoles,
      delegationId: _delegationId,
    );
  }

  /// 连接关闭（非主动 stop）：记录 close code/reason，清名册并通知宿主。
  void _handleClosed(ChatConnectionClosed info) {
    final code = info.code;
    final reason = info.reason ?? '';
    if (code == null) {
      logger.info('WS', '连接已关闭');
    } else {
      // 服务端主动关闭时带上 close code/reason，便于区分「重复连接被踢」
      // 「认证过期」「正常维护」等不同原因。
      logger.warn('WS', '连接已关闭：code=$code reason=$reason');
    }
    bots.clear();
    // 合并连接断开：聊天会话同步切回离线，不自行重连。
    chatBridge?.markClosed();
    onDisconnected?.call();
    onState(false, '');
  }

  void _onData(Map<String, dynamic> frame) {
    // 任意领域的只读查询结果帧先走通用回调；宿主按 queryId 关联。
    final type = frame['type'];
    if (type is String && dataQueryDomainFromFrameType(type).isNotEmpty) {
      onQueryResult?.call(frame);
      return;
    }
    if (type == DataWriteFrame.terminalKeyResult ||
        (type is String && dataWriteResponseType(type).isNotEmpty)) {
      onDataWriteResult?.call(frame);
      return;
    }
    switch (type) {
      case 'ready':
        _conn.markReady();
        bots.replace(frame['bots']);
        onState(true, '');
        logger.info('WS', 'ready：已注册为 agent');
        // 主终端离线期间排队的任务随 ready 补发，与在线任务走同一条执行链。
        final pending = frame['pendingTasks'];
        if (pending is List) {
          for (final item in pending) {
            final task = AgentTask.tryParse(item);
            if (task != null) {
              unawaited(_runTask(task));
            }
          }
        }
      case 'bots_updated':
        bots.merge(frame['bots']);
      case 'token_rotated':
        unawaited(_handleTokenRotation(frame));
      case 'direct_ticket':
        onDirectTicket?.call(frame);
      case 'pong':
        logger.debug('WS', 'pong');
      case 'bot_task':
        final task = AgentTask.tryParse(frame);
        if (task != null && !_canceled.contains(task.taskId)) {
          unawaited(_runTask(task));
        }
      case 'preflight':
        final handler = onPreflight;
        if (handler != null) {
          unawaited(handler(frame));
        }
      case 'bot_task_cancel':
        final taskId = frame['taskId'];
        if (taskId is String && taskId.isNotEmpty) {
          if (_canceled.length >= 200) {
            _canceled.clear();
          }
          _canceled.add(taskId);
          logger.info('Task', '任务被触发者取消：$taskId');
        }
      case 'bot_task_input':
        final taskId = frame['taskId'];
        final interactionId = frame['interactionId'];
        final answer = frame['answer'];
        if (taskId is String &&
            taskId.isNotEmpty &&
            interactionId is String &&
            interactionId.isNotEmpty &&
            answer is String) {
          _taskInputController.add(Map<String, dynamic>.from(frame));
        }
      case kBotTaskInteractionExpiredType:
        final taskId = frame['taskId'];
        final interactionId = frame['interactionId'];
        if (taskId is String &&
            taskId.isNotEmpty &&
            interactionId is String &&
            interactionId.isNotEmpty) {
          _interactionExpiredController.add(Map<String, dynamic>.from(frame));
        }
      case 'error':
        _handleError(frame);
      default:
        logger.debug('WS', '忽略帧 ${frame['type'] ?? ''}');
    }
  }

  /// 主终端轮换凭据：先落盘，再用新 Token 立即重连。
  ///
  /// 新服务端已不再推送凭据轮换（改为吊销 + 重新配对），这里保留处理只为兼容
  /// 仍会下发 `token_rotated` 的旧部署；收到不属于本机的轮换帧会直接忽略。
  Future<void> _handleTokenRotation(Map<String, dynamic> frame) async {
    final rotation = AgentTokenRotation.tryParse(frame);
    if (rotation == null) {
      logger.warn('Cred', '收到格式无效的凭据轮换推送');
      return;
    }
    if (rotation.terminalId != config.terminalId ||
        (rotation.slotId.isNotEmpty && rotation.slotId != config.slotId)) {
      logger.warn('Cred', '收到不属于本机的凭据轮换推送，已忽略');
      return;
    }
    final accepted = await onTokenRotated(rotation.token);
    if (!accepted) {
      logger.error('Cred', '新凭据被拒绝，保持当前连接');
      return;
    }
    _token = rotation.token;
    onState(false, '凭据已轮换，重连中');
    logger.info('Cred', '凭据已轮换，立即重连');
    // 带 4001 关闭：服务端据此区分「凭据轮换」与普通断线。
    _conn.reconnectNow(code: 4001, reason: 'token rotated');
  }

  void _handleError(Map<String, dynamic> frame) {
    final code = frame['code'];
    final raw = frame['message'];
    final message = raw is String && raw.isNotEmpty ? raw : '服务器返回错误';
    if (code == 'auth') {
      logger.error('WS', '认证失败：$message');
      onState(false, message);
      unawaited(stop());
      return;
    }
    logger.warn('WS', '$code：$message');
  }

  Future<void> _runTask(AgentTask task) async {
    try {
      await onTask(task);
    } catch (error) {
      logger.error('Task', '处理任务异常：${task.taskId}：$error');
    }
  }
}
