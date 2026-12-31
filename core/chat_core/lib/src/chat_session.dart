import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

import 'chat_client_info.dart';
import 'chat_connection.dart';
import 'chat_data_query.dart';
import 'chat_data_write.dart';
import 'chat_host.dart';
import 'chat_logger.dart';
import 'chat_models.dart';
import 'chat_protocol.dart';
import 'chat_socket.dart';
import 'local_addresses.dart';

const int kChatMaxUploadBytes = 90 * 1024 * 1024;

/// 分身应用管理三类动作：远程安装/更新/卸载。
const List<String> kAppManageActionIds = <String>[
  'app.install',
  'app.update',
  'app.uninstall',
];

/// 终态进度在分身应用页保留展示的窗口，与服务端查询窗口一致。
const int _appTaskResultWindowMs = 10 * 60 * 1000;

enum ChatConnectionState { disconnected, connecting, connected, error }

class ChatException implements Exception {
  const ChatException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// 单个终端聊天室连接：WebSocket 收发文本消息，HTTP 上传/下载文件。
///
/// 断线后会自动重连（认证失败除外），每次重连使用新的 WebSocket。
///
/// 纯 Dart：不继承 `ChangeNotifier`、不读主工程设置、不写任务中心。宿主通过
/// [ChatLogger] / [ChatAuthProvider] / [ChatSettingsSink] / [ChatTaskSink] /
/// [ChatDataQueryHandler] 注入这五件事；变更通过 [addListener] 广播。
class ChatSession {
  ChatSession({
    this.auth,
    this.settingsSink,
    this.taskSink,
    this.dataQueryHandler,
    this.dataWriteHandler,
    this.logger = const NoopChatLogger(),
    this.onConnected,
    this.role = 'chat',
    List<String>? roles,
    this.transport,
    Map<String, dynamic>? deviceProfile,
    ChatCredentials? credentials,
    this.pendingMessageTimeout = const Duration(seconds: 15),
  }) : _roles = _resolveRoles(role, roles),
       _displayName = credentials?.displayName ?? '',
       _avatar = credentials?.avatar ?? '',
       _credentials = credentials {
    _deviceProfile = deviceProfile;
    final initial = credentials;
    if (initial != null) {
      settingsSink?.syncCredentials(initial);
    }
  }

  /// 凭据来源；未显式给 [ChatSession.credentials] 时，[connect] 用它懒加载。
  final ChatAuthProvider? auth;

  /// 宿主侧偏好写回（已读回执、机器人上下文、同意标记、凭据同步）。
  final ChatSettingsSink? settingsSink;

  /// 宿主侧任务台账；`chat` 角色下把派发与结果记入任务页，`agent` 角色不记。
  final ChatTaskSink? taskSink;

  /// 主终端侧只读查询执行器；未注入时回 `unavailable`。
  final ChatDataQueryHandler? dataQueryHandler;

  /// 主终端侧数据写入/上传处理器；未注入时回 `unavailable`。
  final ChatDataWriteHandler? dataWriteHandler;

  /// 日志出口；core 不认任何具体日志库。
  final ChatLogger logger;

  /// 自己发出的消息多久没收到服务端确认（广播或 `message_ack`）就标为失败。
  ///
  /// 测试可注入较短值；`Duration.zero` 表示不启用超时。
  final Duration pendingMessageTimeout;

  /// 各条「发送中」消息的超时计时器（消息 id → timer）。
  final Map<String, Timer> _sendTimers = <String, Timer>{};

  /// 连接成功后的宿主回调（例如刷新一次远端用量）。
  final Future<void> Function()? onConnected;

  /// `chat` = 正常聊天连接；`agent` = 常驻执行代理，只收 `bot_task`。
  ///
  /// 同一个 terminalId 可以同时有这两条连接，服务端按 role 定向投递。
  /// 需要合并为一条连接时传 [roles]（例如 `['agent', 'chat']`），`role`
  /// 只作为旧服务端兼容字段随 auth 帧上报。
  final String role;

  /// 本会话实际承担的角色集合。
  ///
  /// 单角色连接与以前等价；合并连接同时具备 `agent` 与 `chat`，出站帧按角色
  /// 分别放行、auth 帧带 `roles` 数组。服务端按 `roles` 决定执行位与聊天成员
  /// 身份，这正是主终端/分身合并成单条 socket 的协议基础。
  List<String> _roles;

  static List<String> _resolveRoles(String role, List<String>? roles) {
    if (roles == null || roles.isEmpty) {
      return List<String>.unmodifiable(<String>[role]);
    }
    final unique = <String>[];
    for (final item in roles) {
      final value = item.trim();
      if (value.isNotEmpty && !unique.contains(value)) {
        unique.add(value);
      }
    }
    if (unique.isEmpty) {
      unique.add(role);
    }
    return List<String>.unmodifiable(unique);
  }

  /// 当前会话承担的全部角色。
  List<String> get roles => _roles;

  /// 运行期切换角色并重连：主终端分身模式要把合并连接降为纯 `chat`，
  /// 把唯一 executor 让给本机委托 worker。
  Future<void> updateRoles({String? role, List<String>? roles}) async {
    final next = _resolveRoles(role ?? this.role, roles ?? _roles);
    if (next.join(',') == _roles.join(',')) {
      return;
    }
    _roles = next;
    final connection = _connection;
    if (connection != null && connection.isOpen) {
      connection.reconnectNow(code: 4002, reason: 'roles updated');
    }
  }

  /// 系统网络变化 / 睡眠唤醒时由宿主调用：唤醒自有连接的退避重连，
  /// 或在 [forceReconnect] 为 true 时主动断开当前连接立即重连。
  ///
  /// 合并外部传输（daemon 托管）时套接字不归本会话，由传输宿主处理。
  void notifyNetworkChanged({bool forceReconnect = false}) {
    _connection?.notifyNetworkChanged(forceReconnect: forceReconnect);
  }

  /// 立即重连自有连接（跳过退避等待）；连接已停止或尚未创建时转为普通 connect。
  void reconnectNow({int? code, String? reason}) {
    final connection = _connection;
    if (connection == null) {
      unawaited(connect());
      return;
    }
    if (connection.isActive && !connection.isStopped) {
      connection.reconnectNow(code: code, reason: reason);
      return;
    }
    unawaited(connect());
  }

  /// 是否承担聊天角色。
  bool get hasChatRole => _roles.contains('chat');

  /// 是否承担执行代理角色。
  bool get hasAgentRole => _roles.contains('agent');

  /// 外部传输：daemon 合并连接时由 `AgentWsClient` 提供，会话不再自己开
  /// WebSocket、不再发 auth/心跳、也不再自行重连。为空时走原有单连接路径。
  final ChatSocketTransport? transport;

  // ---- 变更通知（替代 Flutter 的 ChangeNotifier） ----

  final List<void Function()> _listeners = <void Function()>[];

  /// 注册变更监听；与 `ChangeNotifier` 同名，UI 调用点不用改。
  void addListener(void Function() listener) {
    _listeners.add(listener);
  }

  /// 摘掉变更监听。
  void removeListener(void Function() listener) {
    _listeners.remove(listener);
  }

  /// 广播一次变更。遍历副本：监听里增删自己不会打乱本轮。
  void notifyListeners() {
    if (_listeners.isEmpty) {
      return;
    }
    for (final listener in List<void Function()>.of(_listeners)) {
      listener();
    }
  }

  /// 发起侧任务记录：客户端幂等 taskId → 宿主持有的不透明句柄。
  final Map<String, Object> _dispatchByClientTask = <String, Object>{};

  /// 服务端 taskId → 宿主持有的不透明句柄；结果/进度帧按它回填。
  final Map<String, Object> _dispatchByServerTask = <String, Object>{};

  /// 服务端 taskId → 派发时的客户端幂等 id，结果多播时按它精确认领派发。
  final Map<String, String> _clientTaskIdByServerTask = <String, String>{};

  /// 任务终态多播监听；与一次性的 [onBotTaskResult] 并存，不互相覆盖。
  ///
  /// 回调参数依次为 clientTaskId、serverTaskId、botId、status、preview、error。
  final List<void Function(String, String, String, String, String, String)>
  _botTaskResultListeners =
      <void Function(String, String, String, String, String, String)>[];

  /// 注册任务终态监听，返回取消订阅闭包。
  void Function() addBotTaskResultListener(
    void Function(
      String clientTaskId,
      String serverTaskId,
      String botId,
      String status,
      String preview,
      String error,
    )
    listener,
  ) {
    _botTaskResultListeners.add(listener);
    return () => _botTaskResultListeners.remove(listener);
  }

  /// 服务端 taskId → 主题 id，回复消息据此归入正确时间线。
  final Map<String, String> _topicByServerTask = <String, String>{};

  /// 分段读取任务输出的等待者；同一任务同一时刻只允许一个请求。
  final Map<String, Completer<String>> _taskOutputWaiters =
      <String, Completer<String>>{};

  /// 按 taskId 缓存的任务进度（实时进度帧 + 服务端查询结果），不随会话窗口
  /// 截断；分身应用页据此在弹窗/切群/重连后恢复进度。
  final Map<String, ChatProgressBody> _taskProgress =
      <String, ChatProgressBody>{};

  /// taskId → 最近更新时间（服务端毫秒）与所属 bot，用于挑最新任务与过滤陈旧终态。
  final Map<String, int> _taskProgressAt = <String, int>{};
  final Map<String, String> _taskBotId = <String, String>{};

  /// taskId → 运行事件时间线（按 seq 升序），实时增量与重连恢复共用。
  final Map<String, List<ChatRunEvent>> _taskEvents =
      <String, List<ChatRunEvent>>{};

  /// taskId → 产物清单（按首次出现顺序去重）。
  final Map<String, List<ChatFile>> _taskArtifacts = <String, List<ChatFile>>{};

  /// 任务列表查询等待者（按 botId 合并同一时刻的重复查询）。
  final Map<String, Completer<void>> _taskListWaiters =
      <String, Completer<void>>{};

  /// 主终端 Agent 循环中「等一步结果」的等待者，按 stepId 归位。
  ///
  /// 值类型必须可空：等待方用 `.timeout(onTimeout: () => null)` 表示超时，
  /// 而运行时类型检查按 Completer 的泛型实参做。写成非空 `Completer<T>` 再
  /// 赋给 `Future<T?>`，超时回调会在运行时抛
  /// `type '() => Null' is not a subtype of type '(() => FutureOr<T>)?'`。
  final Map<String, Completer<RemoteBotAgentStepResult?>> _agentStepWaiters =
      <String, Completer<RemoteBotAgentStepResult?>>{};

  /// `role=agent` 时随 auth 帧上报的设备档案，服务端据此自注册设备助手。
  ///
  /// 字段：`name`（设备名/别名）、`platform`、`capabilities`（本机愿意接的动作）、
  /// `writeCapabilities`（其中会改动本机状态的写操作，离线时不排队）。
  ///
  /// 能力开关变化后由 [updateDeviceProfile] 更新，下一次 auth 帧才会带上新清单。
  Map<String, dynamic>? get deviceProfile => _deviceProfile;

  Map<String, dynamic>? _deviceProfile;

  /// 替换设备档案；已连接时调用方应同时断开重连，让服务端收到新的 auth 帧。
  void updateDeviceProfile(Map<String, dynamic>? profile) {
    _deviceProfile = profile;
  }

  /// 常驻代理更新本机项目清单（只含名称 + 远程地址），并立即补报一次。
  ///
  /// 项目没有远程 Git 地址时由调用方过滤掉，这里不再兜底。
  void updateAgentProjects(List<Map<String, dynamic>> projects) {
    _agentProjects = List<Map<String, dynamic>>.unmodifiable(projects);
    if (isConnected) {
      _sendRaw(ChatProtocol.projectsReport(projects: _agentProjects));
    }
  }

  ChatCredentials? _credentials;

  /// 当前凭据；仅在已就绪（拿到凭据）后可读。顶部状态灯只用 [state]，不读它。
  ChatCredentials get credentials {
    final value = _credentials;
    if (value == null) {
      throw StateError('ChatService 尚未就绪：还没有可用的云端凭据');
    }
    return value;
  }

  /// 是否已经拿到凭据（决定 [connect] 能否真正发起）。
  bool get hasCredentials => _credentials != null;

  /// 服务器唯一主终端 id；空串表示还没认领。
  ///
  /// 由 `ready` 帧下发，只在连接时刷新——转移主终端后要重连才会看到新值。
  String _serverOwnerId = '';

  /// 服务端是否下发了 owner 字段。旧服务端没有这个字段，此时不做客户端拦截，
  /// 交给服务端校验兜底，避免客户端先升级把派发全挡掉。
  bool _serverOwnerKnown = false;

  String get serverOwnerId => _serverOwnerId;

  bool get serverOwnerKnown => _serverOwnerKnown;

  /// 当前房间的控制权归属；由 `ready.control` 与 `control.*` 帧维护。
  ChatControlLease _control = ChatControlLease.none;

  ChatControlLease get control => _control;

  /// 主终端类别与桌面分身模式状态；由 `primary.state` 帧维护。
  ChatPrimaryState _primaryState = ChatPrimaryState.none;

  ChatPrimaryState get primaryState => _primaryState;

  /// 本机是否持有控制权（按当前终端 id 判定）。
  bool get holdsControl => _control.isHeldBy(_credentials?.terminalId ?? '');

  /// 本机是不是当前持权主终端。未持权或旧服务端都返回 false。
  bool get isServerOwner {
    final selfId = _credentials?.terminalId ?? '';
    return selfId.isNotEmpty &&
        _serverOwnerId.isNotEmpty &&
        _serverOwnerId == selfId;
  }

  /// 当前连接能不能给这个机器人派发任务。
  ///
  /// 分身长期在线、无人值守，只允许服务器主终端派发；主力端设备仍按服务端
  /// 的「允许谁 @ 我」名单判定，客户端不预先拦截。
  bool canDispatchTo(ChatBotDef bot) {
    if (!bot.isSatellite || !_serverOwnerKnown) {
      return true;
    }
    return isServerOwner;
  }

  /// 由聊天页在申领/重连后把新凭据交给共享实例，复用同一个对象而不是新建连接。
  void attachCredentials(ChatCredentials value) {
    _credentials = value;
    _displayName = value.displayName;
    _avatar = value.avatar;
    settingsSink?.syncCredentials(value);
  }

  /// 本机上报给服务端的显示名；用户改名后会变，重连时随 auth 帧一起发出去。
  String _displayName;

  /// 本机上报给服务端的预设头像 id；用户换头像后会变，重连时随 auth 帧一起发出去。
  String _avatar;

  /// 本机绑定的名额快照；名额名是成员名/机器人名的权威来源。
  ChatSlotInfo? _selfSlot;

  final List<ChatMessage> _messages = <ChatMessage>[];
  final List<ChatMember> _members = <ChatMember>[];

  /// 服务端下发的机器人名册，用于识别 @mention 与执行时取 prompt/tools。
  final List<ChatBotDef> _bots = <ChatBotDef>[];

  /// 房间内各设备的就绪状态，来自 `ready.devices` 与随后的 `device_status`。
  final List<ChatDeviceStatus> _devices = <ChatDeviceStatus>[];

  /// 协作主题名册：`ready.topics` 与 `topics_updated` 全量替换。
  final List<ChatTopic> _topics = <ChatTopic>[];

  /// 项目注册表：`ready.projects` 与 `projects_updated` 全量替换。
  ///
  /// 只有上报了远程 Git 地址的项目才会出现（服务端过滤），主题按 projectId 绑定。
  final List<RemoteProject> _projects = <RemoteProject>[];

  /// 常驻代理随 auth 帧上报的本机项目（名称 + 远程地址，不含绝对路径）。
  List<Map<String, dynamic>> _agentProjects = const <Map<String, dynamic>>[];

  /// 当前所在的群（协作主题 id）；null 表示默认群「大厅」。
  ///
  /// 由左侧群列表切换，持续生效：发送、派发、上传文件都跟随它，不只是一条消息。
  String? _activeTopicId;

  /// 当前群的任务群时间线；默认群（大厅）直接读房间消息流，不用这份缓存。
  final List<ChatMessage> _topicMessages = <ChatMessage>[];

  /// 仍等待答复的确认卡；来自 `ready.pendingConfirms` 与在线期间的确认消息。
  List<ChatMessage> _pendingConfirms = const <ChatMessage>[];
  String? _openTopicId;
  int? _topicHistoryCursor;
  bool _topicHistoryHasMore = false;
  bool _topicLoadingOlder = false;

  /// 各任务群的交接记录（topicId → 按创建时间升序），来自
  /// `topic_handoff_list` 与 `topic_handoff_created/updated`。
  final Map<String, List<ChatHandoff>> _handoffsByTopic =
      <String, List<ChatHandoff>>{};

  /// 各成员（terminalId → 读游标 lastSeq）的已读高水位，来自服务端 `read` 广播。
  final Map<String, int> _readCursors = <String, int>{};

  /// 服务端最近一次大厅清零时间（§7.1）；变化即清空本地大厅缓存。
  int? _lobbyResetAt;

  /// §6.2：各任务的最新阶段序号（taskId → seq），用于丢弃乱序进度帧。
  final Map<String, int> _taskPhaseSeq = <String, int>{};

  /// 本机已上报过的最大读游标，仅前进时发 `read` 帧。
  int _lastSentReadSeq = 0;

  /// 等待服务端 `readStatus` 应答的挂起请求，按目标 seq 归位。
  final Map<int, Completer<ChatReadStatus?>> _pendingReadStatus =
      <int, Completer<ChatReadStatus?>>{};

  /// 在途的只读预检（`bot_preflight`），按 requestId 关联。
  final Map<String, Completer<Map<String, dynamic>>> _pendingPreflights =
      <String, Completer<Map<String, dynamic>>>{};
  int _preflightSeq = 0;

  /// 仅外部传输（[transport] 非空）时的帧订阅；自有连接由 [ChatConnection] 管。
  StreamSubscription<dynamic>? _subscription;
  ChatConnection? _connection;

  ChatConnectionState _state = ChatConnectionState.disconnected;
  ChatMember? _self;
  String? _lastError;
  bool _disposed = false;

  /// 主终端关闭了本机聊天通道：连接失败但不代表凭据坏了，重新开启后可手动重连。
  String _chatDisabledReason = '';
  final Set<String> _recalling = <String>{};

  /// 服务端是否还有更早的历史可以向前翻。
  bool _hasMoreOlder = false;

  /// 是否正在等待服务端返回更早的一页。
  bool _loadingOlder = false;

  /// 每次前插历史页自增，页面据此区分「顶部翻页」与「底部来了新消息」。
  int _historyPrependRevision = 0;

  List<ChatMessage> get messages => List<ChatMessage>.unmodifiable(_messages);
  List<ChatMember> get members => List<ChatMember>.unmodifiable(_members);
  List<ChatBotDef> get bots => List<ChatBotDef>.unmodifiable(_bots);

  /// 房间内设备的就绪快照（在线/离线、开放能力、当前任务）。
  List<ChatDeviceStatus> get devices =>
      List<ChatDeviceStatus>.unmodifiable(_devices);

  /// 未归档协作主题，按最近活动倒序（服务端已排好）。
  List<ChatTopic> get topics =>
      List<ChatTopic>.unmodifiable(_topics.where((topic) => !topic.isArchived));

  List<ChatTopic> get allTopics => List<ChatTopic>.unmodifiable(_topics);

  /// 项目注册表（只含配置了远程 Git 地址的项目）。
  List<RemoteProject> get projects =>
      List<RemoteProject>.unmodifiable(_projects);

  RemoteProject? projectById(String id) {
    if (id.isEmpty) {
      return null;
    }
    for (final project in _projects) {
      if (project.id == id) {
        return project;
      }
    }
    return null;
  }

  /// 当前群的 id；派发工具据此把任务挂到同一个群（大厅返回 null）。
  String? get pinnedTopicId => _activeTopicId;

  ChatTopic? get activeTopic {
    final id = _activeTopicId;
    if (id == null) {
      return null;
    }
    for (final topic in _topics) {
      if (topic.id == id && !topic.isArchived) {
        return topic;
      }
    }
    return null;
  }

  /// 仍等待本机答复的确认卡（重连补发 + 在线新到），按最新在前。
  List<ChatMessage> get pendingConfirms =>
      List<ChatMessage>.unmodifiable(_pendingConfirms);

  /// 当前主题详情页的时间线；[loadTopicMessages] 填充。
  List<ChatMessage> get topicMessages =>
      List<ChatMessage>.unmodifiable(_topicMessages);
  bool get hasMoreTopicMessages => _topicHistoryHasMore;

  /// 只在本机触发的机器人；远程 bot 由服务端路由，客户端不能再跑一遍。
  List<ChatBotDef> get localBots =>
      List<ChatBotDef>.unmodifiable(_bots.where((bot) => bot.isLocal));

  ChatMember? get self => _self;
  ChatConnectionState get state => _state;
  String? get lastError => _lastError;

  /// 非空表示主终端关闭了这台设备的聊天通道；机器人（agent）连接不受影响。
  String get chatDisabledReason => _chatDisabledReason;

  /// 本机绑定的名额；旧服务端或未配对时为空。
  ChatSlotInfo? get selfSlot => _selfSlot;

  bool get isConnected => _state == ChatConnectionState.connected;

  /// 本实例是否已经 dispose；机器人任务在收尾前用它判断还能不能写回界面。
  bool get isClosed => _disposed;

  /// 是否还有更早的历史消息。
  bool get hasMoreOlder => _hasMoreOlder;

  /// 是否正在加载更早的历史消息。
  bool get loadingOlder => _loadingOlder;

  /// 历史页前插计数；页面用它判断滚动位置是否需要补偿。
  int get historyPrependRevision => _historyPrependRevision;

  /// 该消息是否正在等待服务端确认撤回。
  bool isRecalling(String id) => _recalling.contains(id);

  /// 读到某条消息（`seq`）之后、且不是自己的成员 id 列表。
  ///
  /// 只有收到过该成员 `read` 广播的才有记录；本机离线期间的已读在 P1 回填前不计入。
  List<String> readersFor(int seq) {
    final selfId = _self?.id ?? credentials.terminalId;
    return _readCursors.entries
        .where((entry) => entry.key != selfId && entry.value >= seq)
        .map((entry) => entry.key)
        .toList(growable: false);
  }

  /// 某条消息已被几个（非本人）成员读到。
  int readCountFor(int seq) => readersFor(seq).length;

  /// 按成员 id 反查显示名（成员列表已不含的人回落到 id）。
  String memberNameById(String id) {
    for (final member in _members) {
      if (member.id == id) {
        return member.name;
      }
    }
    return id;
  }

  /// 撤回失败的一次性提示回调（服务端 `error.code == 'recall'`）。
  ///
  /// 由页面挂上用来弹 toast。它不走连接状态：一次动作失败（如超过 2 分钟）
  /// 不该被显示成「云端连接出错」。
  void Function(String message)? onRecallError;

  /// 撤回成功后的一次性提示回调，供页面弹 toast。
  void Function()? onRecallSuccess;

  /// 机器人回复被服务端拒绝（`error.code == 'bot'`）时的一次性提示回调。
  ///
  /// 与 [onRecallError] 同类：只是一次动作失败，不改连接状态。
  void Function(String message)? onBotError;

  /// 控制权变化（接管 / 收回 / 到期）时回调，页面据此刷新横幅。
  void Function(ChatControlLease control)? onControlChanged;

  /// 主终端类别 / 桌面分身模式变化时回调。
  void Function(ChatPrimaryState state)? onPrimaryStateChanged;

  /// 替身租约被服务端收回或到期时回调，参数是原因码。
  void Function(String reason)? onControlRevoked;

  /// 常驻执行代理收到任务时回调（含 `ready.pendingTasks` 补发的离线任务）。
  void Function(RemoteBotTask task)? onBotTask;

  /// 主终端 Agent 收到解析请求时回调（把 @机器人 的自然语言翻成结构化任务）。
  void Function(RemoteBotParseRequest request)? onBotParse;

  /// 主终端 Agent 循环里某一步有应答/终态时回调（`role=agent` 使用）。
  ///
  /// 与 [waitForAgentStepResult] 二选一即可：回调适合做进度展示，等待者适合
  /// 让「下发一步 → 拿结果 → 决定下一步」的顺序逻辑直接 await。
  void Function(RemoteBotAgentStepResult result)? onBotAgentStepResult;

  /// 主终端收到任务群编排请求时回调：把目标拆成子任务并回 [submitBotPlan]。
  void Function(RemoteBotPlanRequest request)? onBotPlanParse;

  /// 主终端提交编排计划后的逐项受理回执回调。
  void Function(RemoteBotPlanAccepted accepted)? onBotPlanAccepted;

  /// 编排计划全部子任务收敛后回调：主终端据此写汇总并回 [finishBotPlan]。
  void Function(RemoteBotPlanComplete complete)? onBotPlanComplete;

  /// 服务端下发局域网直连票据时回调（`direct_ticket` 帧）。
  ///
  /// [onDirectTicket] 收到的是原始帧（ticket / ownerTerminalId / ttlMs），
  /// 由局域网直连协调器消费；未挂载时票据帧被忽略。
  void Function(Map<String, dynamic> frame)? onDirectTicket;

  /// 任务被触发者取消时回调（`role=agent` 使用）：排队中的任务不再执行。
  void Function(String taskId)? onBotTaskCancel;

  /// 自己派发的任务有进度变化时回调（`role=chat` 使用）。
  void Function(RemoteBotTaskProgress progress)? onBotTaskProgress;

  /// 任务结果回填（taskId、状态、预览、错误），供页面决定是否续跑一轮模型。
  void Function(String taskId, String status, String preview, String error)?
  onBotTaskResult;

  /// 主题操作被服务端拒绝时的一次性回调（`error.code == 'topic'`）。
  ///
  /// 创建/编辑/改名/归档失败都走这里：服务端错误文案已经能直接给用户看，
  /// 宿主必须挂上它，否则「对话框关掉 = 成功」会把失败伪装成成功。
  void Function(String message)? onTopicError;

  /// 非致命服务端错误（如发消息过快、消息被拒）的一次性提示。
  void Function(String message)? onServerNotice;

  /// 主题详情时间线返回时回调；参数依次是主题 id、是否还有更早消息。
  void Function(String topicId, bool hasMore)? onTopicMessagesLoaded;

  /// 写操作确认的结果回到 owner 代理时回调（`role=agent` 使用）。
  ///
  /// [confirmId] 是代理发起确认时生成的消息 id；[approved] 表示最终是否批准；
  /// [responderName] 是点按钮的终端显示名，便于回填给模型。
  void Function(String confirmId, bool approved, String responderName)?
  onBotConfirmResult;

  /// 服务端广播来的一条新消息（不是本机发的回显，也不是历史分页）。
  ///
  /// App 级常驻服务（消息提醒）挂这里：ChatPage 只在打开该分区时存在，
  /// 页面级监听会漏掉后台消息。回调里不要做重活，也不要回写会话状态。
  void Function(ChatMessage message)? onIncomingMessage;

  /// 服务端在 `ready.pendingConfirms` 里补发的待确认权限请求。
  ///
  /// 主终端离线期间积压的确认卡会在重连时随 ready 一起补发，宿主据此补弹
  /// 阻塞确认框；普通在线期间新到的确认卡通过会话的 [pendingConfirms] 更新。
  void Function(List<ChatMessage> confirms)? onPendingConfirms;

  /// 本机在聊天中的显示名。
  ///
  /// 优先用服务端返回的名字（改名后由服务端广播回来），没连上时用本地保存的值。
  String get displayName => _self?.name ?? _displayName;

  /// 本机在聊天中的头像 id。
  ///
  /// 优先用服务端返回的头像（换头像后由服务端广播回来），没连上时用本地保存的值。
  String get avatar => _self?.avatar ?? _avatar;

  /// 在设备档案上补主机名与本机地址。
  ///
  /// 这两个字段只用于「终端平台」页展示设备信息，不参与派发判定；每次连接
  /// 现算，换网络后重连即可把新地址带回服务端。
  Future<Map<String, dynamic>?> _withHostIdentity(
    Map<String, dynamic>? profile,
  ) async {
    if (profile == null) {
      return null;
    }
    return <String, dynamic>{
      ...profile,
      'hostname': Platform.localHostname.trim(),
      'ips': await localAddressStrings(logger: logger),
    };
  }

  Future<void> connect() async {
    if (_disposed ||
        _state == ChatConnectionState.connecting ||
        _state == ChatConnectionState.connected) {
      return;
    }
    final shared = transport;
    if (shared != null) {
      // 合并连接：socket 由宿主持有。这里只挂一次帧流订阅，等宿主的 ready
      // 把状态推到 connected；不读凭据、不发 auth、不自己起心跳。
      _chatDisabledReason = '';
      if (_subscription == null) {
        _subscription = shared.frames.listen(
          _handleRaw,
          onError: _handleError,
          cancelOnError: false,
        );
      }
      _setState(ChatConnectionState.connecting, error: null);
      return;
    }
    final connection = _connectionOrCreate();
    if (connection.isActive && !connection.isStopped) {
      // 已在重连退避中：显式 connect() 表示立刻重试，不再干等退避。
      connection.reconnectNow();
      return;
    }
    // 与旧实现一致：等首连结果（socket 建好并发出 auth / 建连失败 / 无凭据）。
    // 若刚 disconnect 过、旧循环正在收尾，start() 会等它退出后再启动新一轮。
    await connection.start();
  }

  /// 自有连接（非合并传输）：socket、握手、心跳、退避重连全在 [ChatConnection]。
  ///
  /// 主终端、共享聊天室页与无头 daemon 的 `AgentWsClient` 共用同一实现；
  /// 这里只负责把 core 的状态机、凭据与帧语义接上去。
  ChatConnection _connectionOrCreate() {
    final existing = _connection;
    if (existing != null) {
      return existing;
    }
    return _connection = ChatConnection(
      logger: logger,
      logTag: 'Chat',
      resolveUrl: () async {
        // 每次建连/重连都重新取凭据，避免长时间在线后 access token 过期还拿旧值重连。
        final refreshed = await auth?.load();
        if (refreshed != null) {
          _credentials = refreshed;
          _displayName = refreshed.displayName;
          _avatar = refreshed.avatar;
        }
        final creds = _credentials;
        if (creds == null) {
          return null;
        }
        settingsSink?.syncCredentials(creds);
        return creds.wsUrl;
      },
      buildAuth: () async {
        final creds = _credentials;
        if (creds == null) {
          throw StateError('缺少云端凭据');
        }
        // 设备档案里的主机名 / IP 每次连接时现算：换 Wi-Fi、插网线后重连
        // 就能把新地址带回服务端，不用重启进程。
        final agentDevice = hasAgentRole
            ? await _withHostIdentity(deviceProfile)
            : null;
        // 只有纯 agent 连接才把聊天显示名留空；合并连接同时承担聊天身份，
        // 必须把本机显示名 / 头像带给服务端，否则成员名册会退回终端记录。
        final pureAgent = hasAgentRole && !hasChatRole;
        return ChatProtocol.auth(
          terminalId: creds.terminalId,
          token: creds.token,
          room: creds.room,
          // 空串表示本机没有自定义名字，服务端会回落到终端记录里的名字。
          // 常驻代理不参与聊天成员展示，名字一律以服务端终端记录为准（改名会
          // 实时写回），避免本地过期的 displayName 把自动命名的设备助手带偏。
          displayName: pureAgent ? '' : _displayName,
          // 空串表示本机没有选头像，服务端会回落到终端记录里的头像。
          avatar: _avatar,
          // 服务端据此区分聊天页与常驻执行代理，机器人任务只投给 agent。
          role: role,
          // 合并连接显式声明 roles 数组；单角色连接保持旧帧形状兼容。
          roles: _roles.length > 1 ? _roles : null,
          // 常驻代理上线即上报设备档案，服务端据此自动注册这台设备的机器人。
          device: agentDevice,
          // 本机项目清单：名称 + 远程地址，服务端对齐成注册表项。
          projects: hasAgentRole ? _agentProjects : null,
        );
      },
      onConnecting: () {
        _chatDisabledReason = '';
        _setState(ChatConnectionState.connecting, error: null);
      },
      onFrame: _handleFrame,
      onConnectFailed: (error) {
        _setState(ChatConnectionState.error, error: '连接失败：$error');
      },
      onSocketError: (error) {
        _lastError = '连接异常：$error';
        notifyListeners();
      },
      onClosed: (info) {
        _settleWaitersOnDisconnect();
        if (_disposed) {
          return;
        }
        _failInFlightOnDisconnect();
        if (info.code == 1008) {
          // 服务端用 1008 拒绝/移出：不能按普通断线继续重连，否则会反复撞墙。
          final reason = (_lastError ?? '').isNotEmpty
              ? _lastError!
              : (info.reason ?? '').isNotEmpty
              ? info.reason!
              : '连接被服务端拒绝';
          _chatDisabledReason = reason;
          _lastError = reason;
          _setState(ChatConnectionState.error, error: reason);
          unawaited(_connection?.stop());
          return;
        }
        _setState(ChatConnectionState.disconnected, error: _lastError);
      },
      onNoEndpoint: () {
        // 本机还没申领过凭据：不发起连接，也不排重连——否则会在「无凭据」上空转。
        // 灯保持灰色，用户进终端聊天室申领并 attachCredentials 后即可连接。
        _setState(ChatConnectionState.disconnected, error: null);
      },
    );
  }

  Future<void> disconnect() async {
    _setState(ChatConnectionState.disconnected);
    _failInFlightOnDisconnect();
    final connection = _connection;
    if (connection != null) {
      await connection.stop();
    }
    if (transport != null) {
      // 合并连接不拥有 socket：只摘下订阅，下一次 connect 会重新挂上。
      await _subscription?.cancel();
      _subscription = null;
    }
  }

  /// 宿主的合并 socket 断开时调用：状态切回离线，但**不**自行重连。
  /// 重连由持有唯一 socket 的宿主统一负责。
  void handleTransportClosed({String? error}) {
    if (transport == null) {
      return;
    }
    _loadingOlder = false;
    _settleWaitersOnDisconnect();
    _failInFlightOnDisconnect();
    _setState(ChatConnectionState.disconnected, error: error);
  }

  /// 发送一条文本消息，返回本地消息 id（机器人用它当 `replyToId`）。
  ///
  /// 未连接或内容为空（且没有附件）时返回 null，不产生任何副作用。不传 [topicId]
  /// 时发到当前所在的群（默认群则不带主题）。[clientId] 由宿主指定消息 id：
  /// 控制面客户端用它做乐观渲染与重试去重；不传则由会话生成。
  ///
  /// [attachments] 是随消息派发的附件（远程应用会话任务输入）；附件与指令一起
  /// 作为同一轮任务下发，附件消息本身不触发任务。
  String? sendText(
    String text, {
    String? topicId,
    String? clientId,
    List<ChatFile> attachments = const <ChatFile>[],
  }) {
    final value = text.trim();
    if ((value.isEmpty && attachments.isEmpty) || !isConnected) {
      return null;
    }
    final groupId = (topicId ?? _activeTopicId)?.trim() ?? '';
    final provided = clientId?.trim() ?? '';
    final id = provided.isEmpty ? _newMessageId() : provided;
    // 同一个 clientId 重发（控制面重试 / 重试同一条失败消息）：不重复插入占位。
    final existing = _findMessage(id);
    if (existing != null) {
      retryMessage(id);
      return id;
    }
    final self =
        _self ??
        ChatMember(
          id: credentials.terminalId,
          name: displayName,
          avatar: _avatar,
        );
    // 乐观插入：本地先显示一条发送中消息，服务端广播 / ack 回来后确认。
    final message = ChatMessage(
      id: id,
      room: credentials.room,
      from: self,
      kind: ChatMessageKind.text,
      topicId: groupId.isEmpty ? null : groupId,
      text: value,
      attachments: attachments,
      createdAt: DateTime.now(),
      sendState: ChatMessageSendState.sending,
    );
    _messages.add(message);
    // 正停在同一个任务群里：占位也要进该群时间线，否则发出去要等广播才出现。
    if (groupId.isNotEmpty && groupId == _openTopicId) {
      _topicMessages.add(message);
    }
    notifyListeners();
    final sent = _sendRaw(
      ChatProtocol.message(
        text: value,
        id: id,
        topicId: groupId,
        attachments: <Map<String, dynamic>>[
          for (final attachment in attachments) attachment.toJson(),
        ],
      ),
    );
    if (!sent) {
      // 连接态还没切走但底层 socket 已经不可写：当场标失败，别让气泡永远转。
      _markSendFailed(id, '连接不可用，消息没有发出');
      return id;
    }
    _startSendTimer(id);
    return id;
  }

  /// 重发一条发送失败的消息：复用同一个消息 id，服务端按 id 幂等去重。
  ///
  /// 未连接、找不到消息、不是自己发的、或消息已确认 / 仍在发送中时返回 false。
  bool retryMessage(String id) {
    final message = _findMessage(id);
    if (message == null || !isConnected) {
      return false;
    }
    final selfId = _self?.id ?? _credentials?.terminalId ?? '';
    if (selfId.isEmpty || message.from.id != selfId) {
      return false;
    }
    if (message.sendState != ChatMessageSendState.failed) {
      return false;
    }
    _replaceMessage(message.withSendState(ChatMessageSendState.sending));
    notifyListeners();
    final sent = _sendRaw(
      ChatProtocol.message(
        text: message.text,
        id: message.id,
        topicId: message.topicId ?? '',
        attachments: <Map<String, dynamic>>[
          for (final attachment in message.attachments) attachment.toJson(),
        ],
      ),
    );
    if (!sent) {
      _markSendFailed(id, '连接不可用，消息没有发出');
      return false;
    }
    _startSendTimer(id);
    return true;
  }

  ChatMessage? _findMessage(String id) {
    for (final message in _messages) {
      if (message.id == id) {
        return message;
      }
    }
    for (final message in _topicMessages) {
      if (message.id == id) {
        return message;
      }
    }
    return null;
  }

  void _replaceMessage(ChatMessage next) {
    final index = _messages.indexWhere((item) => item.id == next.id);
    if (index >= 0) {
      _messages[index] = next;
    }
    final topicIndex = _topicMessages.indexWhere((item) => item.id == next.id);
    if (topicIndex >= 0) {
      _topicMessages[topicIndex] = next;
    }
  }

  void _startSendTimer(String id) {
    _sendTimers.remove(id)?.cancel();
    if (pendingMessageTimeout <= Duration.zero) {
      return;
    }
    _sendTimers[id] = Timer(pendingMessageTimeout, () {
      _sendTimers.remove(id);
      final current = _findMessage(id);
      if (current == null ||
          current.sendState != ChatMessageSendState.sending) {
        return;
      }
      _markSendFailed(id, '发送超时，服务器没有确认');
    });
  }

  void _markSendFailed(String id, String reason, {bool notify = true}) {
    _sendTimers.remove(id)?.cancel();
    final current = _findMessage(id);
    if (current == null || current.sendState == ChatMessageSendState.sent) {
      return;
    }
    _replaceMessage(
      current.withSendState(ChatMessageSendState.failed, sendError: reason),
    );
    if (notify) {
      notifyListeners();
    }
  }

  /// 断线 / 主动断开时把所有还在「发送中」的消息落成失败并保留，重连后可重试。
  void _failInFlightOnDisconnect() {
    var changed = false;
    for (final message in List<ChatMessage>.of(_messages)) {
      if (message.sendState == ChatMessageSendState.sending &&
          message.from.id == (_self?.id ?? _credentials?.terminalId ?? '')) {
        _markSendFailed(message.id, '连接已断开，消息是否送达未知，请重试', notify: false);
        changed = true;
      }
    }
    for (final id in _sendTimers.keys.toList()) {
      _sendTimers.remove(id)?.cancel();
    }
    if (changed && !_disposed) {
      notifyListeners();
    }
  }

  /// 服务端最终广播的机器人消息 id：由 (botId, 触发消息 id) 确定性生成。
  ///
  /// 服务端用同一规则生成 id 做幂等去重，客户端用它把「正在思考…」占位
  /// 与真实回复对应起来。
  static String botMessageId(String botId, String replyToId) =>
      'bm_${botId}_$replyToId';

  /// 生成写操作确认卡片的唯一 id；它同时是确认消息的消息 id。
  static String newConfirmId() => 'cf_${_newMessageId()}';

  /// 在本地插入一条「正在思考…」占位消息。
  ///
  /// 占位 id 与服务端广播的 bot 消息 id 一致，真实回复到达时
  /// [_handleMessage] 会用同 id 替换掉它，列表位置不跳动。
  void showBotThinking(ChatBotDef bot, String replyToId) {
    final id = botMessageId(bot.id, replyToId);
    if (_messages.any((item) => item.id == id)) {
      return;
    }
    _messages.add(
      ChatMessage(
        id: id,
        room: credentials.room,
        from: ChatMember(id: bot.id, name: bot.name, isBot: true),
        kind: ChatMessageKind.bot,
        text: '正在思考…',
        createdAt: DateTime.now(),
        pending: true,
      ),
    );
    notifyListeners();
  }

  /// 移除还没被真实回复替换掉的占位（失败 / 超时时用）。
  void clearBotThinking(String botId, String replyToId) {
    final id = botMessageId(botId, replyToId);
    final before = _messages.length;
    _messages.removeWhere((item) => item.id == id && item.pending);
    if (_messages.length != before) {
      notifyListeners();
    }
  }

  /// 提交本地生成的机器人回复。
  ///
  /// 服务端会校验「bot 已注册 + 该触发消息是本人发的 + 确实 @ 了它」，
  /// 校验通过后才以 bot 身份广播；失败走 [onBotError]。
  void sendBotResponse({
    required String botId,
    required String replyToId,
    required String text,
    String? taskId,
    ChatFile? file,
    String? preview,
    String? fullText,
    String? sessionId,
  }) {
    final value = text.trim();
    if (value.isEmpty || !isConnected) {
      return;
    }
    _sendRaw(
      ChatProtocol.botResponse(
        botId: botId,
        replyToId: replyToId,
        taskId: taskId,
        text: value,
        file: file?.toJson(),
        preview: preview,
        fullText: fullText,
        sessionId: sessionId,
      ),
    );
  }

  /// 常驻执行代理向服务端回报任务状态。
  ///
  /// `success` 不在这里发，由最终的 [sendBotResponse] 表达，避免双终态。
  /// `accepted` / `progress` 是过程态：只刷新触发者看到的进度，不改任务终态。
  void sendBotTaskStatus({
    required String taskId,
    required String status,
    String? note,
    String? phase,
    int? seq,
  }) {
    const allowed = <String>{
      'accepted',
      'progress',
      'running',
      'failed',
      'timeout',
      'canceled',
    };
    if (!isConnected || taskId.isEmpty || !allowed.contains(status)) {
      return;
    }
    _sendRaw(
      ChatProtocol.botTaskStatus(
        taskId: taskId,
        status: status,
        note: note,
        phase: phase,
        seq: seq,
      ),
    );
  }

  /// 派发一条结构化任务给某台设备。
  ///
  /// [taskId] 是客户端生成的幂等 id：网络重试时带同一个 id，服务端只建一个任务。
  /// 返回实际发出的幂等 id；未连接时返回 null。
  String? dispatchBotTask({
    required String botId,
    required String actionId,
    Map<String, dynamic>? args,
    String? instruction,
    String? script,
    String? taskId,
    String? topicId,
    String? appId,
    String? verdict,
    String? risk,
    String? grade,
    String? reviewReason,
    bool userConfirmed = false,
  }) {
    if (!isConnected || botId.isEmpty || actionId.isEmpty) {
      return null;
    }
    final id = (taskId == null || taskId.isEmpty) ? _newTaskId() : taskId;
    final trimmed = instruction?.trim() ?? '';
    // 不指定主题时跟随当前所在的群：群内派发的任务与结果留在同一个群。
    final groupId = (topicId ?? _activeTopicId)?.trim() ?? '';
    _sendRaw(
      ChatProtocol.botTaskDispatch(
        botId: botId,
        actionId: actionId,
        taskId: id,
        args: args,
        instruction: instruction,
        script: script,
        topicId: groupId,
        appId: appId,
        verdict: verdict,
        risk: risk,
        grade: grade,
        reviewReason: reviewReason,
        userConfirmed: userConfirmed,
      ),
    );
    // 服务端会在 bot_task_accepted 里回传真正生效的主题（自动主题这时才建）。
    _recordDispatch(id, botId, actionId, trimmed, appId: appId);
    return id;
  }

  // ---- 群组（协作主题） ---------------------------------------------------

  /// 当前所在的群：空表示默认群「大厅」（`topicId == null` 的消息）。
  ///
  /// 群就是协作主题：左侧群列表切换的只是本端看到的会话，底层始终是同一个房间，
  /// 不新建连接、不切换 room。默认群没有主题记录，因此不可删除。
  String? get activeGroupId => _activeTopicId;

  /// 当前群的主题记录；默认群没有记录，返回 null。
  ChatTopic? get activeGroup => activeTopic;

  /// 当前群的消息流。
  ///
  /// 默认群从房间消息流里过滤 `topicId == null` 的部分；任务群用按主题加载的
  /// 时间线（`topic_messages`）。两者都只是「看哪一段」，不改变服务端存储。
  List<ChatMessage> get groupMessages {
    if (_activeTopicId == null) {
      return List<ChatMessage>.unmodifiable(
        _messages.where((message) => message.topicId == null),
      );
    }
    return List<ChatMessage>.unmodifiable(_topicMessages);
  }

  /// 当前群是否还有更早的消息可翻。
  bool get hasMoreGroupOlder =>
      _activeTopicId == null ? _hasMoreOlder : _topicHistoryHasMore;

  /// 当前群是否正在加载更早的一页。
  bool get loadingGroupOlder =>
      _activeTopicId == null ? _loadingOlder : _topicLoadingOlder;

  /// 切到某个群：默认群（null）回到大厅消息流，任务群拉一页时间线。
  ///
  /// 只接受名册里未归档的主题；未知或已归档的 id 直接忽略，避免停在空群上。
  void selectGroup(String? topicId) {
    final value = topicId?.trim() ?? '';
    final next = value.isEmpty ? null : value;
    if (next != null &&
        !_topics.any((topic) => topic.id == next && !topic.isArchived)) {
      return;
    }
    _activeTopicId = next;
    if (next == null) {
      _resetTopicTimeline();
      notifyListeners();
      return;
    }
    loadTopicMessages(next);
    requestTopicHandoffs(next);
    // 未连接时 loadTopicMessages 会提前返回，这里补一次通知让群列表立刻切换高亮。
    notifyListeners();
  }

  /// 兼容旧调用：选择主题等同于切群。
  void selectTopic(String? topicId) => selectGroup(topicId);

  /// 清掉任务群时间线状态，回到「默认群」视图。
  void _resetTopicTimeline() {
    _openTopicId = null;
    _topicMessages.clear();
    _topicHistoryCursor = null;
    _topicHistoryHasMore = false;
    _topicLoadingOlder = false;
  }

  /// 顶部翻页：默认群走房间历史分页，任务群走主题时间线分页。
  void loadOlderGroup() {
    final groupId = _activeTopicId;
    if (groupId == null) {
      loadOlder();
      return;
    }
    loadTopicMessages(groupId, older: true);
  }

  /// 新建会话：任务群（多终端、`@` 派发）或复杂任务（唯一执行终端 + 应用
  /// 动作 + 项目，消息直达应用）。
  void createTopic({
    required String name,
    String kind = ChatTopicKind.group,
    String appId = '',
    String actionId = '',
    String projectId = '',
    String scopeType = '',
    String scopeId = '',
    List<String> participants = const <String>[],
    Map<String, dynamic> invokeArgs = const <String, dynamic>{},
  }) {
    if (!isConnected) {
      return;
    }
    _sendRaw(
      ChatProtocol.topicCreate(
        name: name,
        kind: kind,
        appId: appId,
        actionId: actionId,
        projectId: projectId,
        scopeType: scopeType,
        scopeId: scopeId,
        participants: participants,
        invokeArgs: invokeArgs,
      ),
    );
  }

  /// 修改主题绑定：应用 / 动作 / 项目 / 参与终端 / 运行参数；只传需要改的字段。
  void updateTopic(
    String topicId, {
    String? appId,
    String? actionId,
    String? projectId,
    String? scopeType,
    String? scopeId,
    List<String>? participants,
    Map<String, dynamic>? invokeArgs,
  }) {
    if (!isConnected || topicId.isEmpty) {
      return;
    }
    _sendRaw(
      ChatProtocol.topicUpdate(
        topicId: topicId,
        appId: appId,
        actionId: actionId,
        projectId: projectId,
        scopeType: scopeType,
        scopeId: scopeId,
        participants: participants,
        invokeArgs: invokeArgs,
      ),
    );
  }

  void archiveTopic(String topicId) {
    if (!isConnected || topicId.isEmpty) {
      return;
    }
    _sendRaw(ChatProtocol.topicArchive(topicId: topicId));
  }

  /// 模型改名走服务端校验；用户改名会被标记 `nameSource=user` 并永久锁定。
  void renameTopic(String topicId, String name, {bool byUser = false}) {
    if (!isConnected || topicId.isEmpty || name.trim().isEmpty) {
      return;
    }
    _sendRaw(
      ChatProtocol.topicRename(topicId: topicId, name: name, byUser: byUser),
    );
  }

  void requestTopics({bool includeArchived = true}) {
    if (!isConnected) {
      return;
    }
    _sendRaw(ChatProtocol.topicList(includeArchived: includeArchived));
  }

  /// 当前群的交接记录（按创建时间升序）；未加载时为空列表。
  List<ChatHandoff> handoffsForTopic(String topicId) {
    if (topicId.isEmpty) {
      return const <ChatHandoff>[];
    }
    return List<ChatHandoff>.unmodifiable(
      _handoffsByTopic[topicId] ?? const <ChatHandoff>[],
    );
  }

  /// 请求某个任务群的交接记录。
  void requestTopicHandoffs(String topicId) {
    if (!isConnected || topicId.isEmpty) {
      return;
    }
    _sendRaw(ChatProtocol.topicHandoffList(topicId: topicId));
  }

  /// 把群内上一条任务结果交给另一个参与分身继续执行。
  void createTopicHandoff({
    required String topicId,
    required String toTerminalId,
    String? summary,
    String? fromTaskId,
    List<String>? artifacts,
  }) {
    if (!isConnected || topicId.isEmpty || toTerminalId.trim().isEmpty) {
      return;
    }
    _sendRaw(
      ChatProtocol.topicHandoffCreate(
        topicId: topicId,
        toTerminalId: toTerminalId,
        summary: summary,
        fromTaskId: fromTaskId,
        artifacts: artifacts,
      ),
    );
  }

  /// 打开主题详情：清空旧时间线并向服务端请求第一页。
  void loadTopicMessages(String topicId, {bool older = false}) {
    if (!isConnected || topicId.isEmpty) {
      return;
    }
    if (!older) {
      _openTopicId = topicId;
      _topicMessages.clear();
      _topicHistoryCursor = null;
      _topicHistoryHasMore = false;
      _topicLoadingOlder = false;
    } else if (!_topicHistoryHasMore || _topicLoadingOlder) {
      return;
    } else {
      _topicLoadingOlder = true;
    }
    _sendRaw(
      ChatProtocol.topicMessages(
        topicId: topicId,
        before: older ? _topicHistoryCursor : null,
      ),
    );
    notifyListeners();
  }

  /// 从服务端按区间读取任务输出全文（L3）；大文件本体仍走文件通道。
  Future<String> readTaskOutput(
    String taskId, {
    int offset = 0,
    int limit = 4096,
    Duration timeout = const Duration(seconds: 10),
  }) {
    if (!isConnected || taskId.isEmpty) {
      return Future<String>.value('');
    }
    final waiter = _taskOutputWaiters[taskId];
    if (waiter != null && !waiter.isCompleted) {
      return waiter.future.timeout(timeout, onTimeout: () => '');
    }
    final next = Completer<String>();
    _taskOutputWaiters[taskId] = next;
    _sendRaw(
      ChatProtocol.taskOutput(taskId: taskId, offset: offset, limit: limit),
    );
    void cleanup() {
      if (identical(_taskOutputWaiters[taskId], next)) {
        _taskOutputWaiters.remove(taskId);
      }
    }

    return next.future
        .timeout(
          timeout,
          onTimeout: () {
            cleanup();
            return '';
          },
        )
        .whenComplete(cleanup);
  }

  void _handleTaskOutput(Map<String, dynamic> map) {
    final taskId = map['taskId'];
    if (taskId is! String) {
      return;
    }
    final waiter = _taskOutputWaiters.remove(taskId);
    if (waiter != null && !waiter.isCompleted) {
      waiter.complete(map['text'] is String ? map['text'] as String : '');
    }
  }

  void _handleBotTaskResult(Map<String, dynamic> map) {
    final taskId = map['taskId'];
    if (taskId is! String) {
      return;
    }
    final status = '${map['status'] ?? ''}';
    final preview = '${map['preview'] ?? ''}';
    final error = '${map['error'] ?? ''}';
    logger.info(
      'Task',
      '任务结果 taskId=$taskId status=$status'
          '${error.isEmpty ? '' : ' error=$error'}',
    );
    final record = _dispatchByServerTask[taskId];
    final center = taskSink;
    if (record != null && center != null) {
      if (status == 'success') {
        if (preview.isNotEmpty) {
          center.setResultPreview(record, preview);
        }
        center.completeSuccess(record, '已完成');
      } else if (status == 'canceled') {
        center.completeCancelled(record, error.isEmpty ? '已取消' : error);
      } else {
        center.completeFailed(record, error.isEmpty ? '执行失败' : error);
      }
    }
    final clientTaskId = _clientTaskIdByServerTask.remove(taskId) ?? '';
    _dispatchByServerTask.remove(taskId);
    onBotTaskResult?.call(taskId, status, preview, error);
    if (_botTaskResultListeners.isNotEmpty) {
      final botId = '${map['botId'] ?? ''}';
      for (final listener
          in List<
            void Function(String, String, String, String, String, String)
          >.of(_botTaskResultListeners)) {
        listener(clientTaskId, taskId, botId, status, preview, error);
      }
    }
  }

  /// `topic_created` / `topic_renamed` 的落账。
  ///
  /// 服务端这两帧只带单条 `topic`（不发整份名册），旧帧可能仍是 `topics` 列表：
  /// 两种形状都要吃下。之前只读 `topics`，单条形状会被静默丢掉——列表要等
  /// `topics_updated` 副通道才刷新，帧顺序一变或副通道没到就会「创建成功但不显示」。
  ///
  /// [selectCreated] 为 true 时创建完直接切到新会话：用户点「创建」就是要去用它，
  /// 停在原群会让人以为是没建成。
  void _applyTopicEvent(
    Map<String, dynamic> map, {
    bool selectCreated = false,
  }) {
    final single = map['topic'];
    if (single is Map) {
      final topic = ChatTopic.tryParse(single);
      if (topic == null) {
        return;
      }
      final index = _topics.indexWhere((item) => item.id == topic.id);
      if (index >= 0) {
        _topics[index] = topic;
      } else {
        // 服务端按 last_active 倒序下发：刚创建的会话排最前。
        _topics.insert(0, topic);
      }
      if (selectCreated && !topic.isArchived) {
        selectGroup(topic.id);
        return;
      }
      notifyListeners();
      return;
    }
    _replaceTopics(map['topics']);
  }

  void _replaceTopics(Object? value) {
    if (value is! List) {
      return;
    }
    _topics.clear();
    for (final item in value) {
      final topic = ChatTopic.tryParse(item);
      if (topic != null) {
        _topics.add(topic);
      }
    }
    final active = _activeTopicId;
    if (active != null &&
        !_topics.any((topic) => topic.id == active && !topic.isArchived)) {
      // 当前群被归档/删除：退回默认群，别停在已经没有入口的会话上。
      _activeTopicId = null;
      _resetTopicTimeline();
    }
    notifyListeners();
  }

  void _replaceProjects(Object? value) {
    if (value is! List) {
      return;
    }
    _projects.clear();
    for (final item in value) {
      final project = RemoteProject.tryParse(item);
      if (project != null) {
        _projects.add(project);
      }
    }
    notifyListeners();
  }

  /// 发起侧落账：派发成功即写一条「进行中」记录，结果由进度/回复帧回填。
  void _recordDispatch(
    String clientTaskId,
    String botId,
    String actionId,
    String instruction, {
    String? appId,
  }) {
    final center = taskSink;
    if (center == null || !hasChatRole) {
      return;
    }
    var botName = botId;
    String? targetTerminalId;
    for (final bot in _bots) {
      if (bot.id == botId) {
        botName = bot.name;
        targetTerminalId = bot.ownerTerminalId;
        break;
      }
    }
    final self = _self;
    final record = center.beginDispatch(
      clientTaskId: clientTaskId,
      label: '$botName · $actionId',
      detail: instruction,
      initiatorId: self?.id ?? _credentials?.terminalId,
      initiatorName: self?.name ?? _displayName,
      targetTerminalId: targetTerminalId,
      targetName: botName,
      appId: (appId ?? '').trim().isEmpty ? actionId : appId!.trim(),
    );
    if (record != null) {
      _dispatchByClientTask[clientTaskId] = record;
    }
  }

  void _handleTopicMessages(Map<String, dynamic> map) {
    final topicId = map['topicId'];
    final rawMessages = map['messages'];
    if (topicId is! String || rawMessages is! List) {
      return;
    }
    // 用户已经切到别的群：这一页不要塞进当前时间线。
    if (topicId != _openTopicId) {
      return;
    }
    final older = _topicHistoryCursor != null;
    _topicLoadingOlder = false;
    final parsed = <ChatMessage>[];
    for (final item in rawMessages) {
      final message = ChatMessage.tryParse(item);
      if (message != null) {
        parsed.add(message);
      }
    }
    if (older) {
      _topicMessages.insertAll(0, parsed);
      if (parsed.isNotEmpty) {
        _historyPrependRevision++;
      }
    } else {
      // 服务端时间线是权威列表；本机还没确认（发送中 / 失败）的消息保留在末尾，
      // 否则刚发出去就切群 / 重拉会把失败气泡抹掉、用户没法重试。
      final known = parsed.map((message) => message.id).toSet();
      final selfId = _self?.id ?? _credentials?.terminalId ?? '';
      final carried = <ChatMessage>[];
      for (final message in <ChatMessage>[..._topicMessages, ..._messages]) {
        if (message.from.id != selfId ||
            message.sendState == ChatMessageSendState.sent ||
            known.contains(message.id) ||
            carried.any((item) => item.id == message.id) ||
            (message.topicId ?? '') != topicId) {
          continue;
        }
        carried.add(message);
      }
      _topicMessages
        ..clear()
        ..addAll(parsed)
        ..addAll(carried);
    }
    for (final message in _topicMessages) {
      if (message.seq != null) {
        _topicHistoryCursor = message.seq;
        break;
      }
    }
    _topicHistoryHasMore = map['hasMore'] == true;
    // 重进会话恢复：服务端把当前轮次与最近事件随 topic_messages 下发。
    final run = ChatTopicRun.tryParse(map['run']);
    if (run != null &&
        run.taskId.isNotEmpty &&
        (run.events.isNotEmpty || run.artifacts.isNotEmpty)) {
      _mergeTaskEvents(run.taskId, events: run.events, replace: true);
      _mergeTaskArtifacts(run.taskId, artifacts: run.artifacts, replace: true);
      final id = 'prog_${run.taskId}';
      if (!_topicMessages.any((item) => item.id == id)) {
        final status = switch (run.state) {
          'done' => 'success',
          'failed' => 'failed',
          'canceled' => 'canceled',
          _ => 'running',
        };
        final body = _progressBodyOf(
          RemoteBotTaskProgress(
            taskId: run.taskId,
            botId: '',
            status: status,
            note: run.label,
            phase: run.phase,
            at: run.updatedAt,
            events: run.events,
            artifacts: run.artifacts,
          ),
        );
        _topicMessages.add(
          ChatMessage.fromBody(
            id: id,
            room: credentials.room,
            from:
                _self ??
                ChatMember(
                  id: _credentials?.terminalId ?? '',
                  name: displayName,
                ),
            createdAt: run.updatedAt > 0
                ? DateTime.fromMillisecondsSinceEpoch(run.updatedAt)
                : DateTime.now(),
            topicId: topicId,
            body: body,
          ),
        );
      }
    }
    notifyListeners();
    onTopicMessagesLoaded?.call(topicId, _topicHistoryHasMore);
  }

  /// 服务端确认任务号：把客户端幂等 id 换成服务端 id，后续结果按它路由。
  void _handleBotTaskAccepted(Map<String, dynamic> map) {
    final serverTaskId = map['taskId'];
    if (serverTaskId is! String || serverTaskId.isEmpty) {
      return;
    }
    final clientTaskId = map['clientTaskId'];
    if (clientTaskId is String && clientTaskId.isNotEmpty) {
      _clientTaskIdByServerTask[serverTaskId] = clientTaskId;
      if (_clientTaskIdByServerTask.length > 200) {
        _clientTaskIdByServerTask.remove(_clientTaskIdByServerTask.keys.first);
      }
    }
    logger.info(
      'Task',
      '任务已受理 taskId=$serverTaskId clientTaskId=${clientTaskId ?? ''} '
          'action=${map['actionId'] ?? ''} '
          'pendingApproval=${map['pendingApproval'] == true}',
    );
    final record = clientTaskId is String
        ? _dispatchByClientTask.remove(clientTaskId)
        : null;
    if (record == null) {
      return;
    }
    _dispatchByServerTask[serverTaskId] = record;
    taskSink?.attachServerTaskId(record, serverTaskId);
    final topicId = map['topicId'];
    if (topicId is String && topicId.isNotEmpty) {
      ChatTopic? topic;
      for (final item in _topics) {
        if (item.id == topicId) {
          topic = item;
          break;
        }
      }
      final name = topic?.name ?? '';
      taskSink?.attachTopic(record, topicId, name);
      _topicByServerTask[serverTaskId] = topicId;
    }
  }

  /// 某台设备某个动作最近一条进度卡（含终态）；`since` 非空时只看该时间之后的。
  ///
  /// 进度卡消息 id 为 `prog_<serverTaskId>`，同一任务就地更新；这里按消息的
  /// 创建时间取最新一条，供「分身应用」弹窗展示安装结果。
  ChatProgressBody? latestTaskProgress({
    required String botId,
    required String actionId,
    DateTime? since,
  }) {
    ChatMessage? latest;
    ChatProgressBody? body;
    for (final message in _messages) {
      if (message.from.id != botId) {
        continue;
      }
      final candidate = message.body;
      if (candidate is! ChatProgressBody || candidate.actionId != actionId) {
        continue;
      }
      if (since != null && message.createdAt.isBefore(since)) {
        continue;
      }
      if (latest == null || message.createdAt.isAfter(latest.createdAt)) {
        latest = message;
        body = candidate;
      }
    }
    return body;
  }

  /// 某台设备某个应用最近一次应用管理任务进度（在途优先，其次 10 分钟内终态）。
  ///
  /// 数据来自实时进度帧与 [refreshAppManageTasks] 的服务端查询结果，不依赖
  /// 当前聊天窗口的消息列表，因此弹窗关闭/切 tab/重连后都能恢复。
  ChatProgressBody? appTaskProgress({
    required String botId,
    required String appId,
  }) {
    final targetBot = botId.trim();
    final targetApp = appId.trim();
    if (targetBot.isEmpty || targetApp.isEmpty) {
      return null;
    }
    final now = DateTime.now().millisecondsSinceEpoch;
    ChatProgressBody? active;
    var activeAt = -1;
    ChatProgressBody? finished;
    var finishedAt = -1;
    for (final entry in _taskProgress.entries) {
      final body = entry.value;
      if (_taskBotId[entry.key] != targetBot ||
          body.appId != targetApp ||
          !kAppManageActionIds.contains(body.actionId)) {
        continue;
      }
      final at = _taskProgressAt[entry.key] ?? 0;
      if (!body.isTerminal) {
        if (at >= activeAt) {
          active = body;
          activeAt = at;
        }
      } else if (at > 0 && now - at <= _appTaskResultWindowMs) {
        if (at >= finishedAt) {
          finished = body;
          finishedAt = at;
        }
      }
    }
    return active ?? finished;
  }

  /// 向服务端拉取某台设备最近的机器人任务，回填 [appTaskProgress] 的缓存。
  ///
  /// 服务端按 taskId 返回当前在途与最近终态任务，是进度的权威来源；超时或
  /// 离线时保留已有缓存，不抛错。
  Future<void> refreshAppManageTasks({
    required String botId,
    Duration timeout = const Duration(seconds: 5),
  }) async {
    final targetBot = botId.trim();
    if (!isConnected || targetBot.isEmpty) {
      return;
    }
    final pending = _taskListWaiters[targetBot];
    if (pending != null && !pending.isCompleted) {
      return pending.future.timeout(timeout, onTimeout: () {});
    }
    final waiter = Completer<void>();
    _taskListWaiters[targetBot] = waiter;
    _sendRaw(ChatProtocol.botTaskQuery(botId: targetBot));
    void cleanup() {
      if (identical(_taskListWaiters[targetBot], waiter)) {
        _taskListWaiters.remove(targetBot);
      }
    }

    return waiter.future
        .timeout(timeout, onTimeout: () {})
        .whenComplete(cleanup);
  }

  /// 某台设备缓存中的应用管理任务（进度帧形状，供 daemon 控制面转发）。
  List<Map<String, Object?>> appManageTaskFrames({required String botId}) {
    final targetBot = botId.trim();
    if (targetBot.isEmpty) {
      return const <Map<String, Object?>>[];
    }
    final now = DateTime.now().millisecondsSinceEpoch;
    final entries = <MapEntry<String, ChatProgressBody>>[];
    for (final entry in _taskProgress.entries) {
      final body = entry.value;
      if (_taskBotId[entry.key] != targetBot ||
          body.appId.isEmpty ||
          !kAppManageActionIds.contains(body.actionId)) {
        continue;
      }
      final at = _taskProgressAt[entry.key] ?? 0;
      if (body.isTerminal && (at <= 0 || now - at > _appTaskResultWindowMs)) {
        continue;
      }
      entries.add(entry);
    }
    entries.sort(
      (a, b) =>
          (_taskProgressAt[b.key] ?? 0).compareTo(_taskProgressAt[a.key] ?? 0),
    );
    return <Map<String, Object?>>[
      for (final entry in entries)
        <String, Object?>{
          'taskId': entry.value.taskId,
          'botId': _taskBotId[entry.key] ?? targetBot,
          'actionId': entry.value.actionId,
          'app': entry.value.appId,
          'status': entry.value.status,
          'note': entry.value.note,
          'phase': entry.value.phase,
          'at': _taskProgressAt[entry.key] ?? 0,
          'label': entry.value.label,
        },
    ];
  }

  void _handleBotTaskList(Map<String, dynamic> map) {
    final botId = map['botId'];
    final rawTasks = map['tasks'];
    if (rawTasks is List) {
      for (final item in rawTasks) {
        final progress = RemoteBotTaskProgress.tryParse(item);
        if (progress != null) {
          _rememberTaskProgress(progress);
        }
      }
    }
    final waiter = botId is String ? _taskListWaiters.remove(botId) : null;
    if (waiter != null && !waiter.isCompleted) {
      waiter.complete();
    }
    notifyListeners();
  }

  void _mergeTaskEvents(
    String taskId, {
    ChatRunEvent? event,
    List<ChatRunEvent> events = const <ChatRunEvent>[],
    bool replace = false,
  }) {
    if (taskId.isEmpty) {
      return;
    }
    final list = replace
        ? <ChatRunEvent>[]
        : <ChatRunEvent>[...?_taskEvents[taskId]];
    if (events.isNotEmpty) {
      final bySeq = <int, ChatRunEvent>{
        for (final item in list) item.seq: item,
      };
      for (final item in events) {
        bySeq[item.seq] = item;
      }
      list
        ..clear()
        ..addAll(bySeq.values);
    }
    if (event != null && !list.any((item) => item.seq == event.seq)) {
      list.add(event);
    }
    list.sort((a, b) => a.seq.compareTo(b.seq));
    if (list.length > 200) {
      list.removeRange(0, list.length - 200);
    }
    _taskEvents[taskId] = list;
  }

  void _mergeTaskArtifacts(
    String taskId, {
    ChatFile? artifact,
    List<ChatFile> artifacts = const <ChatFile>[],
    bool replace = false,
  }) {
    if (taskId.isEmpty) {
      return;
    }
    final list = replace
        ? <ChatFile>[]
        : <ChatFile>[...?_taskArtifacts[taskId]];
    void add(ChatFile file) {
      final exists = list.any(
        (item) =>
            (file.id.isNotEmpty && item.id == file.id) ||
            (item.url == file.url && item.name == file.name),
      );
      if (!exists) {
        list.add(file);
      }
    }

    for (final item in artifacts) {
      add(item);
    }
    if (artifact != null) {
      add(artifact);
    }
    if (list.length > 50) {
      list.removeRange(0, list.length - 50);
    }
    _taskArtifacts[taskId] = list;
  }

  void _rememberTaskProgress(RemoteBotTaskProgress progress) {
    _mergeTaskEvents(
      progress.taskId,
      event: progress.event,
      events: progress.events,
    );
    _mergeTaskArtifacts(
      progress.taskId,
      artifact: progress.artifact,
      artifacts: progress.artifacts,
    );
    final body = _progressBodyOf(progress);
    final existing = _taskProgress[progress.taskId];
    if (existing != null && existing.isTerminal && !body.isTerminal) {
      return;
    }
    final at = progress.at > 0
        ? progress.at
        : DateTime.now().millisecondsSinceEpoch;
    _taskProgress[progress.taskId] = body;
    _taskProgressAt[progress.taskId] = at;
    if (progress.botId.isNotEmpty) {
      _taskBotId[progress.taskId] = progress.botId;
    }
    if (_taskProgress.length > 200) {
      final oldest = _taskProgressAt.entries
          .reduce((a, b) => a.value <= b.value ? a : b)
          .key;
      _taskProgress.remove(oldest);
      _taskProgressAt.remove(oldest);
      _taskBotId.remove(oldest);
    }
  }

  /// 取消一条自己派发、尚未结束的任务。
  void cancelBotTask(String taskId) {
    if (!isConnected || taskId.isEmpty) {
      return;
    }
    _sendRaw(ChatProtocol.botTaskCancel(taskId: taskId));
  }

  /// 客户端幂等任务 id，格式与服务端的 `tsk_` 前缀区分开，便于排查来源。
  static String _newTaskId() => 'ct_${_newMessageId()}';

  /// 主终端 Agent 回传解析结果：动作 + 参数，或一条可读错误。
  ///
  /// [accepted] 为 true 时表示主终端接手跑多步循环：服务端会为 [runId] 建一条
  /// 进度卡，之后每一步走 [dispatchAgentStep]，最终用 [finishAgentRun] 收尾。
  void sendBotParseResult({
    required String parseId,
    String actionId = '',
    Map<String, dynamic> args = const <String, dynamic>{},
    String script = '',
    String reason = '',
    String verdict = '',
    String risk = '',
    String grade = '',
    String error = '',
    String reply = '',
    String runId = '',
    bool accepted = false,
  }) {
    if (!isConnected || !hasAgentRole || parseId.isEmpty) {
      return;
    }
    _sendRaw(
      ChatProtocol.botParseResult(
        parseId: parseId,
        actionId: actionId,
        args: args,
        script: script,
        reason: reason,
        verdict: verdict,
        risk: risk,
        grade: grade,
        error: error,
        reply: reply,
        runId: runId,
        accepted: accepted,
      ),
    );
  }

  /// 主终端 Agent 循环里下发一步，返回本步的 stepId（未连接时返回空串）。
  ///
  /// 只发帧、不等待：调用方拿到 stepId 后用 [waitForAgentStepResult] 等结果。
  String? dispatchAgentStep({
    required String runId,
    required String botId,
    required String actionId,
    Map<String, dynamic>? args,
    String script = '',
    String instruction = '',
    String reason = '',
    String verdict = '',
    String risk = '',
    String grade = '',
  }) {
    if (!isConnected || !hasAgentRole || runId.isEmpty || botId.isEmpty) {
      return null;
    }
    if (actionId.isEmpty) {
      return null;
    }
    final stepId = 'stp_${_newMessageId()}';
    _sendRaw(
      ChatProtocol.botAgentStep(
        runId: runId,
        stepId: stepId,
        botId: botId,
        actionId: actionId,
        args: args,
        script: script,
        instruction: instruction,
        reason: reason,
        verdict: verdict,
        risk: risk,
        grade: grade,
      ),
    );
    return stepId;
  }

  /// 等某一步收敛到结束态；超时返回 null，调用方按失败处理。
  Future<RemoteBotAgentStepResult?> waitForAgentStepResult(
    String stepId, {
    Duration timeout = const Duration(minutes: 2),
  }) {
    if (stepId.isEmpty) {
      return Future<RemoteBotAgentStepResult?>.value();
    }
    final existing = _agentStepWaiters[stepId];
    if (existing != null && !existing.isCompleted) {
      final Future<RemoteBotAgentStepResult?> joined = existing.future;
      return joined.timeout(timeout, onTimeout: () => null);
    }
    final completer = Completer<RemoteBotAgentStepResult?>();
    _agentStepWaiters[stepId] = completer;
    final Future<RemoteBotAgentStepResult?> pending = completer.future;
    return pending.timeout(
      timeout,
      onTimeout: () {
        _agentStepWaiters.remove(stepId);
        return null;
      },
    );
  }

  /// 把局域网直连通道收到的一帧喂进会话处理（与云端同一条语义管线）。
  ///
  /// 调用方负责白名单与去重：只喂本会话能消化的帧，且不要把云端也会
  /// 下发同一份的帧重复灌入（等待者幂等，但 [onBotAgentStepResult] 这类
  /// 回调会被调两次）。
  void injectFrame(Map<String, dynamic> frame) => _handleFrame(frame);

  /// 向服务端请求一条局域网直连票据（`direct_ticket_request`）。
  ///
  /// 服务端会把同一张票据同时下发给本连接（`direct_ticket`）与目标 bot
  /// 归属 daemon 的 agent 连接；票据有效期见 `kLanDirectTicketTtl`。
  void requestDirectTicket({required String botId}) {
    if (!isConnected || botId.isEmpty) {
      return;
    }
    _sendRaw(<String, dynamic>{
      'type': ChatFrame.directTicketRequest,
      'botId': botId,
    });
  }

  /// 主终端 Agent 循环收尾：最终结论作为一条机器人消息落进聊天室。
  void finishAgentRun({required String runId, required String text}) {
    final value = text.trim();
    if (!isConnected || !hasAgentRole || runId.isEmpty || value.isEmpty) {
      return;
    }
    _sendRaw(ChatProtocol.botAgentFinish(runId: runId, text: value));
  }

  /// 主终端 Agent 循环中止：进度卡收敛为失败，不再接受新的步骤。
  void cancelAgentRun({required String runId, String reason = ''}) {
    if (!isConnected || !hasAgentRole || runId.isEmpty) {
      return;
    }
    _sendRaw(ChatProtocol.botAgentCancel(runId: runId, reason: reason));
  }

  /// 主终端提交任务群编排计划：每项指定目标终端与子任务指令。
  void submitBotPlan({
    required String planId,
    required List<Map<String, String>> items,
  }) {
    if (!isConnected || !hasAgentRole || planId.isEmpty || items.isEmpty) {
      return;
    }
    final payload = <Map<String, dynamic>>[
      for (final item in items) <String, dynamic>{...item},
    ];
    _sendRaw(ChatProtocol.botPlanSubmit(planId: planId, items: payload));
  }

  /// 主终端提交编排汇总文本：服务端落一条机器人汇总消息。
  void finishBotPlan({required String planId, required String text}) {
    final value = text.trim();
    if (!isConnected || !hasAgentRole || planId.isEmpty || value.isEmpty) {
      return;
    }
    _sendRaw(ChatProtocol.botPlanFinish(planId: planId, text: value));
  }

  /// owner 代理发起一次写操作确认：服务端会把卡片广播到房间。
  ///
  /// 只有 `role=agent` 的连接能发；服务端还会校验 bot 归属与任务仍在执行中。
  void sendBotConfirmRequest({
    required String confirmId,
    required String botId,
    required String taskId,
    required String actionLabel,
    required String target,
    required String requesterId,
    required String requesterName,
  }) {
    if (!isConnected ||
        !hasAgentRole ||
        confirmId.isEmpty ||
        botId.isEmpty ||
        taskId.isEmpty) {
      return;
    }
    _sendRaw(
      ChatProtocol.botConfirmRequest(
        confirmId: confirmId,
        botId: botId,
        taskId: taskId,
        actionLabel: actionLabel,
        target: target,
        requesterId: requesterId,
        requesterName: requesterName,
      ),
    );
  }

  /// 在聊天里对某张确认卡片表态；任意终端点一次即可。
  void respondBotConfirm({required String confirmId, required bool approved}) {
    if (!isConnected || confirmId.isEmpty) {
      return;
    }
    _sendRaw(
      ChatProtocol.botConfirmResponse(confirmId: confirmId, approved: approved),
    );
  }

  /// 回答应用交互卡（提问 / 权限请求，§3.4）。
  void respondInteraction({
    required String taskId,
    required String interactionId,
    required String answer,
  }) {
    if (!isConnected || taskId.isEmpty || interactionId.isEmpty) {
      return;
    }
    _sendRaw(
      ChatProtocol.botTaskInput(
        taskId: taskId,
        interactionId: interactionId,
        answer: answer,
      ),
    );
  }

  /// 申请接管控制权。
  ///
  /// 只有当前无人持权或激活主终端已离线时服务端才会接受；激活主终端在线时
  /// 必须由它通过 [handoffControl] 指定在线继任。
  void takeoverControl() {
    if (!isConnected || !hasChatRole) {
      return;
    }
    _sendRaw(
      ChatProtocol.controlTakeover(
        epoch: _control.epoch > 0 ? _control.epoch : null,
      ),
    );
  }

  /// 把控制权移交给指定的在线主终端（只有当前激活者能调用）。
  void handoffControl(String targetTerminalId) {
    final target = targetTerminalId.trim();
    if (!isConnected || !hasChatRole || !holdsControl || target.isEmpty) {
      return;
    }
    _sendRaw(
      ChatProtocol.controlHandoff(
        targetTerminalId: target,
        epoch: _control.epoch > 0 ? _control.epoch : null,
      ),
    );
  }

  /// 主动让出控制权；服务端按固定顺序交给在线继任，没有继任时进入无人持权。
  void releaseControl() {
    if (!isConnected || !hasChatRole || !holdsControl) {
      return;
    }
    _sendRaw(ChatProtocol.controlRelease());
  }

  /// 兼容旧调用：收回控制权等同接管。
  void reclaimControl() {
    takeoverControl();
  }

  /// 主动查一次控制权归属，服务端回 `control.state`。
  void requestControlState() {
    if (!isConnected) {
      return;
    }
    _sendRaw(ChatProtocol.controlStateRequest());
  }

  /// 桌面主终端回应「移动主终端上线，是否进入分身模式」。
  void respondPrimaryFollow({required bool accepted}) {
    if (!isConnected || !hasChatRole) {
      return;
    }
    _sendRaw(ChatProtocol.primaryFollow(accepted: accepted));
  }

  /// 生成一个本地消息 id，格式与服务端 `crypto.randomUUID()` 接近。
  static String _newMessageId() {
    final rand = Random.secure();
    final hex = List<int>.generate(
      16,
      (_) => rand.nextInt(256),
    ).map((b) => b.toRadixString(16).padLeft(2, '0')).join();
    return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-4${hex.substring(13, 16)}-8${hex.substring(17, 20)}-${hex.substring(20, 32)}';
  }

  /// 撤回一条自己刚发出的消息。
  ///
  /// 只把 `recall` 帧发给服务端；是否满足「2 分钟内、只能撤自己的」等条件由
  /// 服务端判定，服务端通过后回 `recalled` 帧，本端与服务端一起置墓碑。
  void recallMessage(String id) {
    if (id.isEmpty || !isConnected) {
      return;
    }
    _recalling.add(id);
    notifyListeners();
    _sendRaw(ChatProtocol.recall(id: id));
  }

  /// 请求一页更早的历史消息。
  ///
  /// 用当前内存里最早一条的 `seq` 作为游标，服务端返回一页后前插到列表头部。
  /// 没有更多、未连接或已在加载时不重复请求。
  void loadOlder() {
    if (_loadingOlder || !_hasMoreOlder || !isConnected) {
      return;
    }
    final before = _oldestSeq;
    if (before == null) {
      return;
    }
    _loadingOlder = true;
    notifyListeners();
    _sendRaw(ChatProtocol.history(before: before));
  }

  /// 当前列表里最早一条已被服务端确认的消息游标。
  int? get _oldestSeq {
    for (final message in _messages) {
      final seq = message.seq;
      if (seq != null) {
        return seq;
      }
    }
    return null;
  }

  /// 上报本机已读到 [lastSeq]：仅在前进且已连接时发一次 `read` 帧。
  ///
  /// 由页面在「贴底看到新消息 / 手动滚回底部」时调用，取已加载消息的最大 seq。
  ///
  /// 关掉了已读回执（[ChatCredentials.readReceiptsEnabled]）则不上报。
  void markRead(int lastSeq) {
    if (!isConnected ||
        !credentials.readReceiptsEnabled ||
        lastSeq <= 0 ||
        lastSeq <= _lastSentReadSeq) {
      return;
    }
    _lastSentReadSeq = lastSeq;
    _sendRaw(ChatProtocol.read(lastSeq: lastSeq));
  }

  /// 开/关本机已读回执上报，并把改动记进 [credentials]（持久化由调用方落盘）。
  ///
  /// 关掉时把已发游标清零，这样重新打开后能再上报一次当前位置；
  /// 只影响「别人能否看到我已读」，不影响本端查看他人的已读。
  void setReadReceipts(bool enabled) {
    final value = _credentials;
    if (value == null || value.readReceiptsEnabled == enabled) {
      return;
    }
    _credentials = value.copyWith(readReceiptsEnabled: enabled);
    settingsSink?.setReadReceiptsEnabled(enabled);
    if (!enabled) {
      _lastSentReadSeq = 0;
    }
    notifyListeners();
  }

  /// 记录本机是否已同意「把聊天上下文发给本机配置的大模型」（只影响本机助手）。
  ///
  /// 远程任务权限由服务端固定：分身只接受主终端调用，不再需要本机同意。
  void setBotConsent(bool enabled) {
    final value = _credentials;
    if (value == null || value.botConsentAccepted == enabled) {
      return;
    }
    _credentials = value.copyWith(botConsentAccepted: enabled);
    settingsSink?.setBotConsentAccepted(enabled);
    notifyListeners();
  }

  /// 开/关「允许机器人读取群聊上下文」，改动记进 [credentials]（落盘由调用方负责）。
  void setBotContext(bool enabled) {
    final value = _credentials;
    if (value == null || value.botContextEnabled == enabled) {
      return;
    }
    _credentials = value.copyWith(botContextEnabled: enabled);
    settingsSink?.setBotContextEnabled(enabled);
    notifyListeners();
  }

  /// 拉取某条消息（[seq]）的已读/未读名单，对应服务端 `readStatus` 应答。
  ///
  /// 未连接或超时返回 null；同一 seq 并发只保留后一个挂起者。
  Future<ChatReadStatus?> requestReadStatus(int seq) {
    if (!isConnected || seq <= 0) {
      return Future<ChatReadStatus?>.value();
    }
    final completer = Completer<ChatReadStatus?>();
    final previous = _pendingReadStatus.remove(seq);
    if (previous != null && !previous.isCompleted) {
      previous.complete(null);
    }
    _pendingReadStatus[seq] = completer;
    _sendRaw(ChatProtocol.readStatus(seq: seq));
    return completer.future
        .timeout(const Duration(seconds: 5), onTimeout: () => null)
        .whenComplete(() {
          // 只删自己那次挂起，避免误删同一 seq 的后到请求。
          if (identical(_pendingReadStatus[seq], completer)) {
            _pendingReadStatus.remove(seq);
          }
        });
  }

  /// 请求目标设备做一次只读预检（`runtime.check` 编译 + ops/risks）。
  ///
  /// 返回服务端转发的 `facts`；未连接、超时、目标不支持或离线返回 null。
  /// 预检不落任务、不发消息，只用于审批前的复核。
  Future<Map<String, dynamic>?> requestPreflight({
    required String botId,
    required String actionId,
    Map<String, dynamic>? args,
    String script = '',
    String mode = '',
    Duration timeout = const Duration(seconds: 12),
  }) {
    if (!isConnected || botId.isEmpty || actionId.isEmpty) {
      return Future<Map<String, dynamic>?>.value();
    }
    final requestId =
        'pf_${DateTime.now().microsecondsSinceEpoch}_${_preflightSeq++}';
    final completer = Completer<Map<String, dynamic>>();
    _pendingPreflights[requestId] = completer;
    _sendRaw(
      ChatProtocol.botPreflight(
        requestId: requestId,
        botId: botId,
        actionId: actionId,
        args: args,
        script: script,
        mode: mode,
      ),
    );
    return completer.future
        .timeout(timeout, onTimeout: () => <String, dynamic>{})
        .whenComplete(() => _pendingPreflights.remove(requestId))
        .then((value) => value.isEmpty ? null : value);
  }

  /// 已加载消息里最新的（服务端确认过的）seq，无则 0。
  int get latestSeq {
    var max = 0;
    for (final message in _messages) {
      final seq = message.seq;
      if (seq != null && seq > max) {
        max = seq;
      }
    }
    return max;
  }

  /// 修改本机在聊天中的显示名。
  ///
  /// 名字通过 WebSocket 的 rename 帧发给服务端：服务端会改掉本连接的成员名、
  /// 写回终端记录，并把新的成员列表广播给房间里的其他终端。
  ///
  /// 名字同时记在本地，重连时随 auth 帧一起上报；没连上时改名也不会丢。
  void rename(String name) {
    final value = name.trim();
    if (value.isEmpty || value.length > kChatMaxDisplayNameLength) {
      return;
    }
    _displayName = value;
    final renamed = ChatMember(
      id: _self?.id ?? credentials.terminalId,
      name: value,
      avatar: _self?.avatar ?? _avatar,
    );
    _self = renamed;
    _replaceMember(renamed);
    _sendRaw(ChatProtocol.rename(displayName: value));
    notifyListeners();
  }

  /// 修改本机在聊天中的头像。
  ///
  /// 头像 id 通过 WebSocket 的 avatar 帧发给服务端：服务端会改掉本连接的成员头像、
  /// 写回终端记录，并把新的成员列表广播给房间里的其他终端。
  ///
  /// 传空串表示恢复成名字首字头像。头像同时记在本地，重连时随 auth 帧一起上报。
  void setAvatar(String avatar) {
    final value = avatar.trim();
    if (value.length > kChatMaxAvatarLength) {
      return;
    }
    _avatar = value;
    final updated = ChatMember(
      id: _self?.id ?? credentials.terminalId,
      name: _self?.name ?? _displayName,
      avatar: value,
    );
    _self = updated;
    _replaceMember(updated);
    _sendRaw(ChatProtocol.avatar(avatar: value));
    notifyListeners();
  }

  /// 用同名成员替换成员列表里的旧记录。
  void _replaceMember(ChatMember member) {
    final index = _members.indexWhere((item) => item.id == member.id);
    if (index < 0) {
      _members.add(member);
      return;
    }
    _members[index] = member;
  }

  /// 上传一个文件到当前房间。
  ///
  /// 自己拼 multipart 请求体，这样能拿到上传进度；[onProgress] 收到已传字节数
  /// 与总字节数。不传 [topicId] 时跟随当前所在的群，文件消息落在同一个会话。
  ///
  /// [transferId] 用来支持取消：调用 [cancelTransfer] 传入同一个 id 即可在下一个
  /// 分片处中止，并抛出 `ChatException('上传已取消')`。
  ///
  /// [deferMessage] 为 true 时只上传文件返回元数据，不落独立的文件消息、不广播；
  /// 远程应用会话在发送时把附件随任务一起派发（未发送的附件不产生聊天消息）。
  Future<ChatFile?> uploadFile(
    String path, {
    void Function(int sent, int total)? onProgress,
    String? topicId,
    String? transferId,
    bool deferMessage = false,
  }) async {
    if (!isConnected) {
      throw const ChatException('云端未连接');
    }
    final groupId = (topicId ?? _activeTopicId)?.trim() ?? '';
    final file = File(path);
    if (!await file.exists()) {
      throw const ChatException('文件不存在');
    }
    final length = await file.length();
    if (length > kChatMaxUploadBytes) {
      throw const ChatException('文件超过 90 MB 上限');
    }
    final cancel = _registerTransfer(transferId);

    final boundary =
        '----DoBuilderChat${DateTime.now().microsecondsSinceEpoch}';
    final request = http.StreamedRequest(
      'POST',
      Uri.parse('${credentials.httpBase}/files'),
    );
    request.headers.addAll(_authHeaders);
    request.headers['content-type'] = 'multipart/form-data; boundary=$boundary';

    // 先 send() 再写 body：StreamedRequest 的 sink 是单订阅控制器，
    // 没有监听者时 `sink.close()` 返回的 done 永远不会完成（曾导致上传挂死）。
    final responseFuture = request.send();
    try {
      request.sink.add(
        utf8.encode(
          '--$boundary\r\n'
          'Content-Disposition: form-data; name="room"\r\n\r\n'
          '${credentials.room}\r\n',
        ),
      );
      if (groupId.isNotEmpty) {
        request.sink.add(
          utf8.encode(
            '--$boundary\r\n'
            'Content-Disposition: form-data; name="topicId"\r\n\r\n'
            '$groupId\r\n',
          ),
        );
      }
      if (deferMessage) {
        request.sink.add(
          utf8.encode(
            '--$boundary\r\n'
            'Content-Disposition: form-data; name="defer"\r\n\r\n'
            '1\r\n',
          ),
        );
      }
      request.sink.add(
        utf8.encode(
          '--$boundary\r\n'
          'Content-Disposition: form-data; name="file"; '
          'filename="${_escapeFileName(p.basename(file.path))}"\r\n'
          'Content-Type: application/octet-stream\r\n\r\n',
        ),
      );
      var sent = 0;
      await for (final chunk in file.openRead()) {
        _throwIfCancelled(cancel, '上传已取消');
        request.sink.add(chunk);
        sent += chunk.length;
        onProgress?.call(sent, length);
      }
      request.sink.add(utf8.encode('\r\n--$boundary--\r\n'));
      await request.sink.close();

      final response = await responseFuture.timeout(
        const Duration(minutes: 10),
        onTimeout: () => throw const ChatException('上传超时'),
      );
      final body = await response.stream.bytesToString();
      if (response.statusCode != 200) {
        final detail = _errorFromBody(body);
        throw ChatException(detail ?? '上传失败（HTTP ${response.statusCode}）');
      }
      try {
        final decoded = jsonDecode(body);
        if (decoded is Map && decoded['message'] is Map) {
          return ChatFile.tryParse((decoded['message'] as Map)['file']);
        }
      } catch (_) {
        // 老服务端不回文件元数据：上传仍成功，只是没有文件卡。
      }
      return null;
    } catch (_) {
      // 取消或失败：关掉 body 流、吞掉响应错误，别让连接悬挂。
      unawaited(request.sink.close().catchError((Object _) {}));
      responseFuture.ignore();
      rethrow;
    } finally {
      _releaseTransfer(transferId);
    }
  }

  /// 文件名里的引号和换行会破坏 multipart 头，这里先转义掉。
  static String _escapeFileName(String name) {
    return name
        .replaceAll('"', '%22')
        .replaceAll('\r', '')
        .replaceAll('\n', '');
  }

  /// 下载聊天里的文件到本机路径；[transferId] 可用于取消。
  ///
  /// 取消或失败时删掉半截文件，避免用户拿到一个看起来正常的坏文件。
  Future<void> downloadFile(
    ChatFile file,
    String targetPath, {
    String? transferId,
  }) async {
    final cancel = _registerTransfer(transferId);
    final client = http.Client();
    var completed = false;
    try {
      final request = http.Request(
        'GET',
        Uri.parse('${credentials.httpBase}${file.url}'),
      );
      request.headers.addAll(_authHeaders);
      final response = await client.send(request);
      if (response.statusCode != 200) {
        throw ChatException('下载失败（HTTP ${response.statusCode}）');
      }
      final sink = File(targetPath).openWrite();
      try {
        await for (final chunk in response.stream) {
          _throwIfCancelled(cancel, '下载已取消');
          sink.add(chunk);
        }
        await sink.flush();
      } finally {
        await sink.close();
      }
      completed = true;
    } finally {
      client.close();
      _releaseTransfer(transferId);
      if (!completed) {
        try {
          final partial = File(targetPath);
          if (await partial.exists()) {
            await partial.delete();
          }
        } catch (_) {
          // 删不掉半截文件不影响错误上报。
        }
      }
    }
  }

  /// 进行中的传输：`transferId` → 取消信号。
  final Map<String, Completer<void>> _transferCancels =
      <String, Completer<void>>{};

  Completer<void>? _registerTransfer(String? transferId) {
    final id = transferId?.trim() ?? '';
    if (id.isEmpty) {
      return null;
    }
    final cancel = Completer<void>();
    _transferCancels[id] = cancel;
    return cancel;
  }

  void _releaseTransfer(String? transferId) {
    final id = transferId?.trim() ?? '';
    if (id.isNotEmpty) {
      _transferCancels.remove(id);
    }
  }

  void _throwIfCancelled(Completer<void>? cancel, String message) {
    if (cancel != null && cancel.isCompleted) {
      throw ChatException(message);
    }
  }

  /// 取消一次进行中的上传/下载；没有该 id 时返回 false。
  ///
  /// 实际的网络请求在下一个分片处中止，由 [uploadFile] / [downloadFile] 抛错退出。
  bool cancelTransfer(String transferId) {
    final cancel = _transferCancels[transferId.trim()];
    if (cancel == null || cancel.isCompleted) {
      return false;
    }
    cancel.complete();
    return true;
  }

  Map<String, String> get _authHeaders => <String, String>{
    'x-terminal-id': credentials.terminalId,
    'x-terminal-token': credentials.token,
    ...ChatClientInfo.current.headers,
  };

  /// `topic_handoff_list` 应答：整表替换该群的交接记录。
  void _replaceTopicHandoffs(Map<String, dynamic> map) {
    final topicId = map['topicId'] is String
        ? (map['topicId'] as String).trim()
        : '';
    final raw = map['handoffs'];
    if (topicId.isEmpty || raw is! List) {
      return;
    }
    final list = <ChatHandoff>[];
    for (final item in raw) {
      final handoff = ChatHandoff.tryParse(item);
      if (handoff != null) {
        list.add(handoff);
      }
    }
    list.sort((a, b) => a.createdAt.compareTo(b.createdAt));
    _handoffsByTopic[topicId] = list;
    notifyListeners();
  }

  /// `topic_handoff_created` / `topic_handoff_updated`：按 id upsert。
  void _applyHandoffEvent(Map<String, dynamic> map) {
    final handoff = ChatHandoff.tryParse(map['handoff']);
    if (handoff == null) {
      return;
    }
    final mapTopicId = map['topicId'] is String
        ? (map['topicId'] as String).trim()
        : '';
    final topicId = handoff.topicId.isNotEmpty ? handoff.topicId : mapTopicId;
    if (topicId.isEmpty) {
      return;
    }
    final list = _handoffsByTopic.putIfAbsent(topicId, () => <ChatHandoff>[]);
    final index = list.indexWhere((item) => item.id == handoff.id);
    if (index >= 0) {
      list[index] = handoff;
    } else {
      list.add(handoff);
    }
    notifyListeners();
  }

  /// 外部传输（[ChatSocketBridge]）喂进来的是原始帧文本或已解码的帧对象，
  /// 这里统一走 [_handleFrame]。自有连接由 [ChatConnection] 解码后直接调
  /// [_handleFrame]；合并连接经 [ChatConnection.onFrameMirror] 传的是已解码 Map。
  void _handleRaw(Object? raw) {
    Object? decoded;
    if (raw is String) {
      try {
        decoded = jsonDecode(raw);
      } catch (_) {
        return;
      }
    } else if (raw is Map) {
      decoded = raw;
    } else {
      return;
    }
    if (decoded is! Map) {
      return;
    }
    _handleFrame(Map<String, dynamic>.from(decoded));
  }

  void _handleFrame(Map<String, dynamic> map) {
    // 只读查询帧按领域路由；登记在 kPrimaryDataQueryDomains 的领域统一走执行器。
    final rawType = map['type'];
    if (rawType is String && isServerOwner) {
      if (isPrimaryDataWriteRequestType(rawType)) {
        unawaited(_handleDataWrite(map, rawType));
        return;
      }
      final domain = primaryDataQueryDomain(rawType);
      if (domain.isNotEmpty) {
        unawaited(_handleDataQuery(map, domain));
        return;
      }
    }
    switch (map['type']) {
      case ChatFrame.botParse:
        _handleBotParse(map);
      case ChatFrame.botPreflightResult:
        _handleBotPreflightResult(map);
      case ChatFrame.botAgentStepResult:
        _handleBotAgentStepResult(map);
      case ChatFrame.botPlanParse:
        _handleBotPlanParse(map);
      case ChatFrame.botPlanAccepted:
        _handleBotPlanAccepted(map);
      case ChatFrame.botPlanComplete:
        _handleBotPlanComplete(map);
      case ChatFrame.directTicket:
        onDirectTicket?.call(map);
      case ChatFrame.primaryState:
        _handlePrimaryState(map);
      case ChatFrame.ready:
        _handleReady(map);
      case ChatFrame.message:
        _handleMessage(map);
      case ChatFrame.messageAck:
        _handleMessageAck(map);
      case ChatFrame.history:
        _handleHistory(map);
      case ChatFrame.recalled:
        _handleRecalled(map);
      case ChatFrame.read:
        _handleRead(map);
      case ChatFrame.readStatus:
        _handleReadStatus(map);
      case ChatFrame.members:
        _handleMembers(map);
      case ChatFrame.botTask:
        _handleBotTask(map);
      case ChatFrame.botTaskAccepted:
        _handleBotTaskAccepted(map);
      case ChatFrame.botTaskCancel:
        _handleBotTaskCancel(map);
      case ChatFrame.botTaskProgress:
        _handleBotTaskProgress(map);
      case ChatFrame.botTaskList:
        _handleBotTaskList(map);
      case ChatFrame.botTaskResult:
        _handleBotTaskResult(map);
      case ChatFrame.taskOutput:
        _handleTaskOutput(map);
      case ChatFrame.botConfirmResult:
        _handleBotConfirmResult(map);
      case ChatFrame.messageUpdate:
        _handleMessageUpdate(map);
      case ChatFrame.topicsUpdated:
        _replaceTopics(map['topics']);
      case ChatFrame.projectsUpdated:
        _replaceProjects(map['projects']);
      case ChatFrame.topicCreated:
        _applyTopicEvent(map, selectCreated: true);
      case ChatFrame.topicRenamed:
        _applyTopicEvent(map);
      case ChatFrame.topicList:
        _replaceTopics(map['topics']);
      case ChatFrame.topicMessages:
        _handleTopicMessages(map);
      case ChatFrame.topicHandoffList:
        _replaceTopicHandoffs(map);
      case ChatFrame.topicHandoffCreated:
      case ChatFrame.topicHandoffUpdated:
        _applyHandoffEvent(map);
      case ChatFrame.botsUpdated:
        _handleBotsUpdated(map);
      case ChatFrame.deviceStatus:
        _handleDeviceStatus(map);
      case ChatFrame.serverError:
        _handleServerError(map);
      case ChatFrame.pong:
        // pong 静默计时由 ChatConnection 维护，这里不需要处理。
        break;
      case ChatFrame.controlAvailable:
        _applyControl(map);
      case ChatFrame.controlState:
        _applyControl(map);
      case ChatFrame.controlRevoked:
      case ChatFrame.controlLost:
        _applyControlRevoked(map);
    }
  }

  /// 控制权帧（`control.available` / `control.state`）：更新归属并通知宿主。
  void _applyControl(Map<String, dynamic> map) {
    final next = ChatControlLease.tryParse(map);
    if (next == null) {
      return;
    }
    _control = next;
    _serverOwnerId = next.holderTerminalId;
    _serverOwnerKnown = true;
    _settleStepsIfControlLost();
    notifyListeners();
    onControlChanged?.call(next);
  }

  /// 控制权被接管 / 让出：更新归属，再交给宿主提示原因。
  void _applyControlRevoked(Map<String, dynamic> map) {
    final next = ChatControlLease.tryParse(map);
    _control = next ?? ChatControlLease.none;
    _serverOwnerId = _control.holderTerminalId;
    _serverOwnerKnown = true;
    _settleStepsIfControlLost();
    notifyListeners();
    onControlChanged?.call(_control);
    onControlRevoked?.call(
      map['reason'] is String ? map['reason'] as String : '',
    );
  }

  /// 本机不再是控制器时，仍在等待的步骤不可能再回给本机，立即收敛。
  void _settleStepsIfControlLost() {
    if (_agentStepWaiters.isNotEmpty && !holdsControl) {
      _settleAgentStepWaiters('failed', '控制权已切换，这一步的结果不再回传');
    }
  }

  void _handlePrimaryState(Map<String, dynamic> map) {
    final next = ChatPrimaryState.tryParse(map);
    if (next == null) {
      return;
    }
    // 同一终端的旧版本帧可能因并发发送晚到；不要让它把界面切回旧模式。
    if (next.isOlderThan(_primaryState)) {
      return;
    }
    _primaryState = next;
    notifyListeners();
    onPrimaryStateChanged?.call(next);
  }

  void _handleBotTask(Map<String, dynamic> map) {
    final task = RemoteBotTask.tryParse(map);
    if (task != null) {
      onBotTask?.call(task);
    }
  }

  /// 主终端侧响应分身的只读查询：交给宿主执行器，按 queryId 原路回一帧结果。
  ///
  /// 注册表与字段白名单留在宿主（Flutter 注入 `DataQueryRegistry`，daemon 注入
  /// 自己的能力表）；执行器未注入、非主终端或执行抛错时回稳定错误码，绝不回显
  /// 异常细节。
  Future<void> _handleDataQuery(Map<String, dynamic> map, String domain) async {
    final queryId = map['queryId'] is String ? map['queryId'] as String : null;
    final handler = dataQueryHandler;
    if (handler == null || !isServerOwner) {
      _sendRaw(
        ChatProtocol.dataQueryError(
          domain: domain,
          queryId: queryId,
          code: DataQueryErrorCodes.unavailable,
        ),
      );
      return;
    }
    Map<String, Object?> payload;
    try {
      payload = await handler(map, domain);
    } catch (_) {
      payload = const <String, Object?>{
        'ok': false,
        'code': DataQueryErrorCodes.unavailable,
      };
    }
    _sendRaw(
      ChatProtocol.dataQueryResult(
        domain: domain,
        queryId: queryId,
        payload: payload,
      ),
    );
  }

  /// 主终端侧响应分身的写入/上传请求：交给宿主处理器，按协议回结果帧。
  Future<void> _handleDataWrite(
    Map<String, dynamic> map,
    String requestType,
  ) async {
    final responseType = dataWriteResponseType(requestType);
    final requestId = map['requestId'] is String
        ? map['requestId'] as String
        : '';
    final handler = dataWriteHandler;
    Map<String, Object?> payload;
    if (handler == null || !isServerOwner) {
      payload = const <String, Object?>{'ok': false, 'code': 'unavailable'};
    } else {
      try {
        payload = await handler(map);
      } catch (_) {
        payload = const <String, Object?>{'ok': false, 'code': 'failed'};
      }
    }
    _sendRaw(<String, dynamic>{
      ...payload,
      // 权威字段最后写，避免处理器回写 type / requestId 覆盖路由。
      'type': responseType,
      if (requestId.isNotEmpty) 'requestId': requestId,
    });
  }

  void _handleBotParse(Map<String, dynamic> map) {
    final request = RemoteBotParseRequest.tryParse(map);
    if (request != null) {
      onBotParse?.call(request);
    }
  }

  void _handleBotPlanParse(Map<String, dynamic> map) {
    final request = RemoteBotPlanRequest.tryParse(map);
    if (request != null) {
      onBotPlanParse?.call(request);
    }
  }

  void _handleBotPlanAccepted(Map<String, dynamic> map) {
    final accepted = RemoteBotPlanAccepted.tryParse(map);
    if (accepted != null) {
      onBotPlanAccepted?.call(accepted);
    }
  }

  void _handleBotPlanComplete(Map<String, dynamic> map) {
    final complete = RemoteBotPlanComplete.tryParse(map);
    if (complete != null) {
      onBotPlanComplete?.call(complete);
    }
  }

  /// 主终端 Agent 循环里一步的应答/终态：先广播给回调，结束态再唤醒等待者。
  void _handleBotAgentStepResult(Map<String, dynamic> map) {
    final result = RemoteBotAgentStepResult.tryParse(map);
    if (result == null) {
      return;
    }
    onBotAgentStepResult?.call(result);
    if (!result.isSettled) {
      return;
    }
    final waiter = _agentStepWaiters.remove(result.stepId);
    if (waiter != null && !waiter.isCompleted) {
      waiter.complete(result);
    }
  }

  void _handleBotTaskCancel(Map<String, dynamic> map) {
    final taskId = map['taskId'];
    if (taskId is! String || taskId.isEmpty) {
      return;
    }
    onBotTaskCancel?.call(taskId);
  }

  /// 把服务端进度帧投影成聊天消息：同一 taskId 就地更新，终态留成完成卡片。
  ///
  /// 进度可能一秒内多次，插新消息会刷屏；这里用稳定 id `prog_<taskId>` 做
  /// upsert，列表位置与首次出现的时间都保持不变。
  ChatProgressBody _progressBodyOf(
    RemoteBotTaskProgress progress, {
    ChatBotDef? target,
  }) {
    ChatBotDef? resolved = target;
    if (resolved == null) {
      for (final bot in _bots) {
        if (bot.id == progress.botId) {
          resolved = bot;
          break;
        }
      }
    }
    final action = progress.actionId.trim();
    final label = resolved == null
        ? (action.isEmpty ? '任务执行中' : action)
        : '${resolved.name} · ${action.isEmpty ? '任务' : action}';
    return ChatProgressBody(
      taskId: progress.taskId,
      actionId: progress.actionId,
      appId: progress.appId,
      label: label,
      status: progress.status.isEmpty ? 'running' : progress.status,
      note: progress.note,
      phase: progress.phase,
      authAppId: progress.authAppId,
      authAppName: progress.authAppName,
      authUrl: progress.authUrl,
      authStatus: progress.authStatus,
      events: List<ChatRunEvent>.unmodifiable(
        _taskEvents[progress.taskId] ?? const <ChatRunEvent>[],
      ),
      artifacts: List<ChatFile>.unmodifiable(
        _taskArtifacts[progress.taskId] ?? const <ChatFile>[],
      ),
    );
  }

  void _upsertProgressMessage(
    RemoteBotTaskProgress progress,
    Map<String, dynamic> map,
  ) {
    final id = 'prog_${progress.taskId}';
    ChatBotDef? target;
    for (final bot in _bots) {
      if (bot.id == progress.botId) {
        target = bot;
        break;
      }
    }
    final body = _progressBodyOf(progress, target: target);
    final createdAt = progress.at > 0
        ? DateTime.fromMillisecondsSinceEpoch(progress.at)
        : DateTime.now();
    final rawTopicId = map['topicId'];
    final topicId = rawTopicId is String && rawTopicId.isNotEmpty
        ? rawTopicId
        : null;
    final sender = target != null
        ? ChatMember(id: target.id, name: target.name, isBot: true)
        : (_self ??
              ChatMember(
                id: _credentials?.terminalId ?? '',
                name: displayName,
              ));

    final index = _messages.indexWhere((item) => item.id == id);
    if (index >= 0) {
      // 服务端终态卡已经落库/广播后，迟到的过程帧不能把卡片打回 running。
      final previous = _messages[index].body;
      if (previous is ChatProgressBody &&
          previous.isTerminal &&
          !body.isTerminal) {
        return;
      }
      final updated = _messages[index].withBody(body);
      _messages[index] = updated;
      final topicIndex = _topicMessages.indexWhere((item) => item.id == id);
      if (topicIndex >= 0) {
        _topicMessages[topicIndex] = updated;
      }
      notifyListeners();
      return;
    }
    final message = ChatMessage.fromBody(
      id: id,
      room: credentials.room,
      from: sender,
      createdAt: createdAt,
      topicId: topicId,
      body: body,
    );
    _messages.add(message);
    final openTopicId = _openTopicId;
    if (openTopicId != null &&
        message.topicId == openTopicId &&
        !_topicMessages.any((item) => item.id == id)) {
      _topicMessages.add(message);
    }
    notifyListeners();
  }

  void _handleBotTaskProgress(Map<String, dynamic> map) {
    final progress = RemoteBotTaskProgress.tryParse(map);
    if (progress == null) {
      return;
    }
    if (progress.status == 'pending_approval') {
      logger.warn(
        'Task',
        '任务等待主终端审批 taskId=${progress.taskId} '
            'action=${progress.actionId} note=${progress.note}',
      );
    } else if (progress.isTerminal) {
      logger.info(
        'Task',
        '任务终态 taskId=${progress.taskId} status=${progress.status} '
            'note=${progress.note}',
      );
    }
    // §6.2：客户端按 taskId 丢弃乱序旧帧（与服务端同规则）；无 seq 的旧帧放行。
    if (progress.seq > 0) {
      final last = _taskPhaseSeq[progress.taskId] ?? 0;
      if (progress.seq <= last) {
        return;
      }
      _taskPhaseSeq[progress.taskId] = progress.seq;
    }
    _rememberTaskProgress(progress);
    _upsertProgressMessage(progress, map);
    onBotTaskProgress?.call(progress);
    final center = taskSink;
    // 对话派发的任务没有客户端幂等 taskId 记录：收到第一条进度时补一条，
    // 结果/失败回来时再按 taskId 收尾，任务中心才能看到这次派发。
    if (center != null && !_dispatchByServerTask.containsKey(progress.taskId)) {
      ChatBotDef? target;
      for (final bot in _bots) {
        if (bot.id == progress.botId) {
          target = bot;
          break;
        }
      }
      final action = progress.actionId.trim();
      final label = target == null
          ? (action.isEmpty ? '聊天室任务' : action)
          : '${target.name} · ${action.isEmpty ? '任务' : action}';
      final terminalId = target?.ownerTerminalId ?? '';
      final record = center.beginDispatch(
        clientTaskId: progress.taskId,
        label: label,
        detail: progress.note,
        initiatorId: _self?.id ?? _credentials?.terminalId,
        initiatorName: displayName,
        targetTerminalId: terminalId.isEmpty ? null : terminalId,
        targetName: target?.name,
      );
      if (record != null) {
        _dispatchByServerTask[progress.taskId] = record;
      }
    }
    if (!progress.isTerminal) {
      return;
    }
    final record = _dispatchByServerTask.remove(progress.taskId);
    if (record == null || center == null) {
      return;
    }
    switch (progress.status) {
      case 'success':
        center.completeSuccess(record, progress.note);
      case 'canceled':
        center.completeCancelled(record, progress.note);
      case 'timeout':
        center.completeFailed(
          record,
          progress.note.isEmpty ? '执行超时' : progress.note,
        );
      case 'expired':
        center.completeFailed(record, '任务已过期');
      default:
        center.completeFailed(record, progress.note);
    }
  }

  /// 设备就绪状态整体替换：设备下线、换能力后不能留下旧条目。
  void _handleDeviceStatus(Map<String, dynamic> map) {
    final raw = map['devices'];
    if (raw is! List) {
      return;
    }
    final devices = <ChatDeviceStatus>[];
    for (final item in raw) {
      final device = ChatDeviceStatus.tryParse(item);
      if (device != null) {
        devices.add(device);
      }
    }
    _devices
      ..clear()
      ..addAll(devices);
    notifyListeners();
  }

  void _handleBotConfirmResult(Map<String, dynamic> map) {
    final confirmId = map['confirmId'];
    if (confirmId is! String || confirmId.isEmpty) {
      return;
    }
    final responderName = map['responderName'];
    onBotConfirmResult?.call(
      confirmId,
      map['approved'] == true,
      responderName is String ? responderName : '',
    );
  }

  /// 服务端名册变化（设备上线/下线、改名、权限调整）。
  ///
  /// 整体替换而不是增量合并，避免设备改名或回收后留下旧条目。
  void _handleBotsUpdated(Map<String, dynamic> map) {
    final rawBots = map['bots'];
    if (rawBots is! List) {
      return;
    }
    final bots = <ChatBotDef>[];
    for (final item in rawBots) {
      final bot = ChatBotDef.tryParse(item);
      if (bot != null) {
        bots.add(bot);
      }
    }
    _bots
      ..clear()
      ..addAll(bots);
    notifyListeners();
  }

  void _handleReady(Map<String, dynamic> map) {
    _chatDisabledReason = '';
    _selfSlot = ChatSlotInfo.tryParse(map['slot']);
    final rawMembers = map['members'];
    final members = <ChatMember>[];
    if (rawMembers is List) {
      for (final item in rawMembers) {
        final member = ChatMember.tryParse(item);
        if (member != null) {
          members.add(member);
        }
      }
    }
    final rawHistory = map['history'];
    final history = <ChatMessage>[];
    if (rawHistory is List) {
      for (final item in rawHistory) {
        final message = ChatMessage.tryParse(item);
        if (message != null) {
          history.add(message);
        }
      }
    }

    _self = ChatMember.tryParse(map['self']);
    // 主终端 id：分身只接受主终端派发。字段缺失说明服务端是旧版本，按未知处理。
    final rawOwner = map['ownerTerminalId'];
    _serverOwnerKnown = rawOwner is String;
    _serverOwnerId = rawOwner is String ? rawOwner.trim() : '';
    // §7.1 大厅清零：时间戳变化说明服务端清过大厅，本地缓存与已读态同步失效。
    final rawLobbyResetAt = map['lobbyResetAt'];
    final lobbyResetAt = rawLobbyResetAt is num
        ? rawLobbyResetAt.toInt()
        : null;
    if (lobbyResetAt != null && lobbyResetAt != _lobbyResetAt) {
      final firstSync = _lobbyResetAt == null;
      _lobbyResetAt = lobbyResetAt;
      if (!firstSync) {
        // 清空本地大厅（无主题）消息缓存与已读态（§7.1）。
        _messages.removeWhere((message) => (message.topicId ?? '').isEmpty);
        _readCursors.updateAll((_, _) => 0);
      }
    }
    // 控制权归属：旧服务端没有 control 字段，按「主终端持有」兜底。
    _control =
        ChatControlLease.tryParse(map['control']) ?? ChatControlLease.none;
    // 主终端模式随 ready 一起下发：重连后不依赖紧随其后的 primary.state，
    // 避免漏帧让桌面停在旧模式。
    final rawPrimaryState = map['primaryState'];
    if (rawPrimaryState is Map) {
      final next = ChatPrimaryState.tryParse(rawPrimaryState);
      if (next != null) {
        _primaryState = next;
        onPrimaryStateChanged?.call(next);
      }
    }
    // 回填服务端给的各成员读游标，让重连后对历史消息的「已读」计数也准确。
    final rawCursors = map['readCursors'];
    if (rawCursors is List) {
      for (final item in rawCursors) {
        if (item is! Map) {
          continue;
        }
        final memberId = item['memberId'];
        final lastSeq = item['lastSeq'];
        if (memberId is String && memberId.isNotEmpty && lastSeq is num) {
          final current = _readCursors[memberId] ?? 0;
          if (lastSeq.toInt() > current) {
            _readCursors[memberId] = lastSeq.toInt();
          }
        }
      }
    }
    _members
      ..clear()
      ..addAll(members);
    // 机器人名册：服务端下发，缺省时清空，避免旧名册继续生效。
    final rawBots = map['bots'];
    _bots.clear();
    if (rawBots is List) {
      for (final item in rawBots) {
        final bot = ChatBotDef.tryParse(item);
        if (bot != null) {
          _bots.add(bot);
        }
      }
    }
    final pendingTasks = <RemoteBotTask>[];
    final rawPendingTasks = map['pendingTasks'];
    if (rawPendingTasks is List) {
      for (final item in rawPendingTasks) {
        final task = RemoteBotTask.tryParse(item);
        if (task != null) {
          pendingTasks.add(task);
        }
      }
    }
    // 待确认权限请求：服务端在 ready 里补发离线期间积压的确认卡。
    final hasPendingConfirmsField = map.containsKey('pendingConfirms');
    final pendingConfirms = <ChatMessage>[];
    if (hasPendingConfirmsField) {
      final rawPendingConfirms = map['pendingConfirms'];
      if (rawPendingConfirms is List) {
        for (final item in rawPendingConfirms) {
          final message = ChatMessage.tryParse(item);
          if (message != null) {
            pendingConfirms.add(message);
          }
        }
      }
      _pendingConfirms = List<ChatMessage>.unmodifiable(pendingConfirms);
    }
    // 主题名册：缺省时清空，避免重连后残留旧主题。
    _replaceTopics(map['topics']);
    // 项目注册表：缺省时清空，等下一次 projects_updated 再补。
    _replaceProjects(map['projects']);
    // 设备就绪快照：缺省时清空，等下一次 device_status 再补。
    final rawDevices = map['devices'];
    _devices.clear();
    if (rawDevices is List) {
      for (final item in rawDevices) {
        final device = ChatDeviceStatus.tryParse(item);
        if (device != null) {
          _devices.add(device);
        }
      }
    }
    // 重连 / 刷新 ready 时服务端 history 是权威列表，但本机还没被确认的
    // 消息（发送中 / 失败）不能静默消失：保留在末尾供用户重试（同 id 幂等）。
    final confirmedIds = history.map((message) => message.id).toSet();
    final selfId = _self?.id ?? _credentials?.terminalId ?? '';
    final carried = <ChatMessage>[];
    for (final message in <ChatMessage>[..._messages, ..._topicMessages]) {
      if (message.from.id != selfId ||
          message.sendState == ChatMessageSendState.sent ||
          confirmedIds.contains(message.id) ||
          carried.any((item) => item.id == message.id)) {
        continue;
      }
      carried.add(
        message.sendState == ChatMessageSendState.sending
            ? message.withSendState(
                ChatMessageSendState.failed,
                sendError: '连接中断，消息是否送达未知，请重试',
              )
            : message,
      );
    }
    for (final id in _sendTimers.keys.toList()) {
      _sendTimers.remove(id)?.cancel();
    }
    _messages
      ..clear()
      ..addAll(history)
      ..addAll(carried);
    _hasMoreOlder = map['historyHasMore'] == true;
    _loadingOlder = false;
    // 重连后任务群时间线要重新拉：旧列表可能停在断线前的位置。
    _resetTopicTimeline();
    _recalling.clear();
    // 收到 ready 说明连接可用：清零重连退避（socket 由 ChatConnection 持有）。
    logger.info('Chat', '收到 ready，连接就绪');
    _connection?.markReady();
    // 重连后允许再次声明本机读游标（服务端持久，只前进才广播）；不清 _readCursors，
    // 以免已收到的成员已读缓存被整页重放抹掉。
    _lastSentReadSeq = 0;
    _setState(ChatConnectionState.connected, error: null);
    // 还停在某个任务群里：连上后补拉一次该群时间线。
    final activeGroup = _activeTopicId;
    if (activeGroup != null) {
      loadTopicMessages(activeGroup);
    }
    // 连上即通知宿主刷新一次远端用量：顶部灯与聊天页共享这条连接，用量也落在同一份状态上。
    final connectedHook = onConnected;
    if (connectedHook != null) {
      unawaited(connectedHook());
    }
    // owner 上线后补做离线期间排队的任务；服务端已把它们标成 dispatched。
    for (final task in pendingTasks) {
      onBotTask?.call(task);
    }
    // 发起端断线期间已出结果的确认：重连补发，按 confirmId 幂等消费。
    final rawConfirmResults = map['pendingConfirmResults'];
    if (rawConfirmResults is List) {
      for (final item in rawConfirmResults) {
        if (item is! Map) {
          continue;
        }
        final confirmId = item['confirmId'];
        if (confirmId is! String || confirmId.isEmpty) {
          continue;
        }
        final responderName = item['responderName'];
        onBotConfirmResult?.call(
          confirmId,
          item['approved'] == true,
          responderName is String ? responderName : '',
        );
      }
    }
    if (hasPendingConfirmsField) {
      // 重连 / 启动补弹：宿主据此弹出阻塞确认框（已处理过的不会在这里出现）。
      onPendingConfirms?.call(_pendingConfirms);
    }
  }

  /// 接收到更早的一页历史：按 id 去重后前插到列表头部。
  void _handleHistory(Map<String, dynamic> map) {
    _loadingOlder = false;
    _hasMoreOlder = map['hasMore'] == true;
    final raw = map['messages'];
    if (raw is List) {
      final existing = _messages.map((message) => message.id).toSet();
      final fresh = <ChatMessage>[];
      for (final item in raw) {
        final message = ChatMessage.tryParse(item);
        if (message != null && !existing.contains(message.id)) {
          existing.add(message.id);
          fresh.add(message);
        }
      }
      if (fresh.isNotEmpty) {
        _messages.insertAll(0, fresh);
        _historyPrependRevision++;
      }
    }
    notifyListeners();
  }

  void _handleMessage(Map<String, dynamic> map) {
    final message = ChatMessage.tryParse(map['message']);
    if (message == null) {
      return;
    }
    final index = _messages.indexWhere((item) => item.id == message.id);
    if (index >= 0) {
      // 服务端广播回来：本地是乐观占位或失败重试中的消息，替换为确认版本。
      if (_messages[index].isUnconfirmed) {
        _sendTimers.remove(message.id)?.cancel();
        final confirmed = message.sendState == ChatMessageSendState.sent
            ? message
            : message.withSendState(ChatMessageSendState.sent);
        _messages[index] = confirmed;
        // 群时间线里也有同一条占位：一起换成确认版本，否则一直显示半透明。
        final topicIndex = _topicMessages.indexWhere(
          (item) => item.id == message.id,
        );
        if (topicIndex >= 0) {
          _topicMessages[topicIndex] = confirmed;
        }
        notifyListeners();
      }
      return;
    }
    // 分页后不再按固定条数裁剪：加载出的历史不应被新消息挤掉。
    _messages.add(message);
    final openTopicId = _openTopicId;
    if (openTopicId != null &&
        message.topicId == openTopicId &&
        !_topicMessages.any((item) => item.id == message.id)) {
      _topicMessages.add(message);
    }
    _trackPendingConfirm(message);
    _captureBotResult(message);
    // 只有「服务端广播的新消息」走提醒；本机 pending 回显在上面的分支就返回了。
    onIncomingMessage?.call(message);
    notifyListeners();
  }

  /// 服务端对 `message` 帧的送达确认（先于 / 独立于房间广播出站）。
  ///
  /// 兼容携带完整 `message` 的新版本服务端；否则只用 id 把本地消息标为已送达，
  /// 并补上服务端分配的 seq / topicId（重试幂等命中旧消息时也走这里）。
  void _handleMessageAck(Map<String, dynamic> map) {
    final raw = map['message'];
    if (raw is Map) {
      _handleMessage(<String, dynamic>{
        'message': Map<String, dynamic>.from(raw),
      });
      return;
    }
    final rawId = map['id'] ?? map['messageId'];
    final id = rawId is String ? rawId.trim() : '';
    if (id.isEmpty) {
      return;
    }
    final local = _findMessage(id);
    if (local == null) {
      return;
    }
    _sendTimers.remove(id)?.cancel();
    if (local.sendState == ChatMessageSendState.sent) {
      return;
    }
    final seq = map['seq'];
    final topicId = map['topicId'];
    _replaceMessage(
      local.withSendState(
        ChatMessageSendState.sent,
        seq: seq is num ? seq.toInt() : null,
        topicId: topicId is String && topicId.trim().isNotEmpty
            ? topicId.trim()
            : null,
      ),
    );
    notifyListeners();
  }

  /// 机器人回复消息的 id 形如 `bm_<botId>_<taskId>`；把正文回填到对应的
  /// 发起任务记录，任务页不必点进聊天室也能看到结果预览。
  void _captureBotResult(ChatMessage message) {
    final center = taskSink;
    if (center == null || message.kind != ChatMessageKind.bot) {
      return;
    }
    final marker = message.id.indexOf('_tsk_');
    if (marker < 0) {
      return;
    }
    final serverTaskId = message.id.substring(marker + 1);
    final record = _dispatchByServerTask[serverTaskId];
    if (record == null) {
      return;
    }
    center.setResultPreview(record, message.text);
  }

  /// 服务端更新了一条已存在的消息（确认卡表态、任务终态卡收敛）。
  void _handleMessageUpdate(Map<String, dynamic> map) {
    final message = ChatMessage.tryParse(map['message']);
    if (message == null) {
      return;
    }
    final index = _messages.indexWhere((item) => item.id == message.id);
    if (index < 0) {
      // 本地还没加载到这条（例如刚重连），直接补进列表。
      _messages.add(message);
    } else {
      _messages[index] = message;
    }
    // 主题时间线也持有同一条消息：终态卡必须跟着替换，否则会停在 running。
    final topicIndex = _topicMessages.indexWhere(
      (item) => item.id == message.id,
    );
    if (topicIndex >= 0) {
      _topicMessages[topicIndex] = message;
    } else {
      final openTopicId = _openTopicId;
      if (openTopicId != null && message.topicId == openTopicId) {
        _topicMessages.add(message);
      }
    }
    _trackPendingConfirm(message);
    notifyListeners();
  }

  /// 维护等待答复的确认卡列表：新到 / 重发的 pending 卡加入，表态或过期移除。
  void _trackPendingConfirm(ChatMessage message) {
    final confirm = message.confirm;
    final pending =
        message.kind == ChatMessageKind.confirm &&
        !message.recalled &&
        confirm != null &&
        confirm.isPending;
    final exists = _pendingConfirms.any((item) => item.id == message.id);
    if (!pending) {
      if (!exists) {
        return;
      }
      _pendingConfirms = List<ChatMessage>.unmodifiable([
        for (final item in _pendingConfirms)
          if (item.id != message.id) item,
      ]);
      return;
    }
    _pendingConfirms = List<ChatMessage>.unmodifiable([
      for (final item in _pendingConfirms)
        if (item.id != message.id) item,
      message,
    ]);
  }

  /// 服务端确认撤回后，把本地那条替换成墓碑（清正文与文件、置 recalled）。
  void _handleRecalled(Map<String, dynamic> map) {
    final id = map['id'];
    if (id is! String || id.isEmpty) {
      return;
    }
    _recalling.remove(id);
    final index = _messages.indexWhere((item) => item.id == id);
    if (index < 0) {
      // 目标不在本地缓存（可能尚未加载或被服务端清理），无需处理。
      onRecallSuccess?.call();
      return;
    }
    if (_messages[index].recalled) {
      onRecallSuccess?.call();
      return;
    }
    final original = _messages[index];
    _messages[index] = ChatMessage(
      id: original.id,
      room: original.room,
      from: original.from,
      kind: original.kind,
      text: '',
      createdAt: original.createdAt,
      seq: original.seq,
      recalled: true,
    );
    notifyListeners();
    onRecallSuccess?.call();
  }

  /// 收到某成员的已读广播：仅当游标前进时更新缓存并重绘。
  void _handleRead(Map<String, dynamic> map) {
    final readerId = map['readerId'];
    final lastSeq = map['lastSeq'];
    if (readerId is! String || readerId.isEmpty || lastSeq is! num) {
      return;
    }
    final seq = lastSeq.toInt();
    final current = _readCursors[readerId] ?? 0;
    if (seq <= current) {
      return;
    }
    _readCursors[readerId] = seq;
    notifyListeners();
  }

  /// 收到 `readStatus` 应答：把结果交回对应的挂起 Future。
  void _handleReadStatus(Map<String, dynamic> map) {
    final status = ChatReadStatus.tryParse(map);
    if (status == null) {
      return;
    }
    final completer = _pendingReadStatus.remove(status.seq);
    if (completer != null && !completer.isCompleted) {
      completer.complete(status);
    }
  }

  /// 目标设备的预检回包：按 requestId 唤醒等待方。
  void _handleBotPreflightResult(Map<String, dynamic> map) {
    final requestId = map['requestId'];
    if (requestId is! String || requestId.isEmpty) {
      return;
    }
    final completer = _pendingPreflights.remove(requestId);
    if (completer == null || completer.isCompleted) {
      return;
    }
    final rawFacts = map['facts'];
    completer.complete(<String, dynamic>{
      'ok': map['ok'] == true,
      'facts': rawFacts is Map
          ? rawFacts.map<String, dynamic>(
              (key, value) => MapEntry('$key', value),
            )
          : const <String, dynamic>{},
      'error': map['error'] is String ? map['error'] as String : '',
    });
  }

  void _handleMembers(Map<String, dynamic> map) {
    final raw = map['members'];
    if (raw is! List) {
      return;
    }
    final members = <ChatMember>[];
    for (final item in raw) {
      final member = ChatMember.tryParse(item);
      if (member != null) {
        members.add(member);
      }
    }
    _members
      ..clear()
      ..addAll(members);
    _syncSelfName();
    notifyListeners();
  }

  /// 成员列表回来后，把自己的名字同步成服务端给的那份。
  ///
  /// 改名后服务端会广播新的成员列表，靠这里让「我」的名字跟着更新。
  void _syncSelfName() {
    final self = _self;
    if (self == null) {
      return;
    }
    for (final member in _members) {
      if (member.id == self.id && member.name != self.name) {
        _self = member;
        return;
      }
    }
  }

  void _handleServerError(Map<String, dynamic> map) {
    final raw = map['message'];
    final text = raw is String && raw.isNotEmpty ? raw : '服务器返回错误';
    final code = map['code'];
    logger.warn('Chat', '收到服务端错误帧 code=${code ?? ''} message=$text');
    // 针对某条出站消息的拒绝帧带 clientId：把对应气泡标成失败并显示原因，
    // 不再只吞成一条全局 lastError。
    final rawClientId = map['clientId'];
    final clientId = rawClientId is String ? rawClientId.trim() : '';
    if (clientId.isNotEmpty) {
      final target = _findMessage(clientId);
      if (target != null && target.isUnconfirmed) {
        _markSendFailed(clientId, text);
      }
    }
    if (code == 'auth') {
      _lastError = text;
      _setState(ChatConnectionState.error, error: text);
      unawaited(_stopConnection());
      return;
    }
    if (code == 'chat_disabled') {
      // 名额关掉了聊天通道：别再自动重连，等主终端重新开启后手动连接。
      _chatDisabledReason = text;
      _lastError = text;
      _setState(ChatConnectionState.error, error: text);
      unawaited(_stopConnection());
      return;
    }
    if (code == 'membership' || code == 'room_archived') {
      // 不在房间 / 已被移出 / 房间已归档：重连只会一直撞同一道门，按终态停止。
      _chatDisabledReason = text;
      _lastError = text;
      _setState(ChatConnectionState.error, error: text);
      unawaited(_stopConnection());
      return;
    }
    if (code == 'recall') {
      // 撤回失败只给发起者回帧，用 toast 反馈，不动连接状态、不累计 lastError。
      _recalling.clear();
      notifyListeners();
      onRecallError?.call(text);
      return;
    }
    if (code == 'bot') {
      // 机器人回复被拒同样只回给发起者，走一次性提示。
      onBotError?.call(text);
      return;
    }
    if (code == 'topic') {
      // 主题操作失败只提示，不把整条连接标成错误。
      onTopicError?.call(text);
      return;
    }
    _lastError = text;
    onServerNotice?.call(text);
    notifyListeners();
  }

  /// 断线时把在途等待者全部收敛，避免调用方一直挂到各自超时。
  void _settleWaitersOnDisconnect() {
    // 未回读名单的请求以空结果收尾。
    for (final completer in _pendingReadStatus.values) {
      if (!completer.isCompleted) {
        completer.complete(null);
      }
    }
    _pendingReadStatus.clear();
    // 预检返回空 map，调用方按「没预检」处理。
    for (final completer in _pendingPreflights.values) {
      if (!completer.isCompleted) {
        completer.complete(const <String, dynamic>{});
      }
    }
    _pendingPreflights.clear();
    // 断线时服务端可能已经把步骤结果发丢（最多等到 stepTimeout 12 分钟），
    // 立即收敛为失败态，让主终端 Agent 知道「结果未知」而不是干等。
    _settleAgentStepWaiters('failed', '连接已断开，这一步的结果未知（设备可能已执行，请勿盲目重试写操作）');
    for (final completer in _taskOutputWaiters.values) {
      if (!completer.isCompleted) {
        completer.complete('');
      }
    }
    _taskOutputWaiters.clear();
  }

  /// 外部传输（合并 socket）流上的异常；自有连接的异常日志在 [ChatConnection]。
  void _handleError(Object error) {
    _lastError = '连接异常：$error';
    logger.warn('Chat', '聊天室连接异常', error: error);
    notifyListeners();
  }

  /// 发一帧原始数据；返回是否交给了打开的传输层。未连接时返回 false。
  bool _sendRaw(Map<String, dynamic> data) {
    final shared = transport;
    if (shared != null) {
      return shared.send(data);
    }
    return _connection?.send(data) ?? false;
  }

  /// 认证失败 / 聊天通道被关闭：停掉自有连接，手动 `connect()` 前不再自动重连。
  Future<void> _stopConnection() async {
    await _connection?.stop();
  }

  void _setState(ChatConnectionState state, {String? error}) {
    // 已释放的连接不再广播：断线重连的回包可能晚于 dispose 到达。
    if (_disposed) {
      return;
    }
    if (_state != state || (error != null && error != _lastError)) {
      logger.info(
        'Chat',
        '连接状态 ${_state.name} -> ${state.name}${error == null ? '' : '：$error'}',
      );
    }
    _state = state;
    if (state == ChatConnectionState.connected) {
      _lastError = null;
    } else {
      // 断开或重连期间不能一直停在「正在加载更早」。
      _loadingOlder = false;
      if (error != null) {
        _lastError = error;
      }
    }
    notifyListeners();
  }

  String? _errorFromBody(String body) {
    try {
      final decoded = jsonDecode(body);
      if (decoded is Map) {
        final error = decoded['error'];
        if (error is String && error.isNotEmpty) {
          return error;
        }
      }
    } catch (_) {
      // 响应不是 JSON 时忽略，使用通用错误文案。
    }
    return null;
  }

  /// 把未收敛的步骤等待者完成成终态，避免宿主一直 await。
  void _settleAgentStepWaiters(String status, String error) {
    for (final entry in _agentStepWaiters.entries) {
      final waiter = entry.value;
      if (!waiter.isCompleted) {
        waiter.complete(
          RemoteBotAgentStepResult(
            stepId: entry.key,
            status: status,
            error: error,
          ),
        );
      }
    }
    _agentStepWaiters.clear();
  }

  /// 释放连接与定时器，并摘掉所有监听。
  ///
  /// 与 `ChangeNotifier.dispose` 同语义：调用后再 `connect()` 也不会建连接。
  void dispose() {
    _disposed = true;
    for (final timer in _sendTimers.values) {
      timer.cancel();
    }
    _sendTimers.clear();
    _connection?.dispose();
    unawaited(_subscription?.cancel());
    _subscription = null;
    // 等结果的等待者不能随连接一起消失：宿主正 await 它们，必须收敛成「无结果」。
    _settleAgentStepWaiters('canceled', '会话已关闭，这一步的结果未返回');
    for (final completer in _taskOutputWaiters.values) {
      if (!completer.isCompleted) {
        completer.complete('');
      }
    }
    _taskOutputWaiters.clear();
    _listeners.clear();
  }
}
