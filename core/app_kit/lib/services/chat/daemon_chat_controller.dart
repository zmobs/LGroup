import 'dart:async';

import 'package:lgroup_agent_protocol/lgroup_agent_protocol.dart'
    show AgentControlClient, AgentControlSubscription;
import 'package:lgroup_chat_core/lgroup_chat_core.dart';
import 'package:flutter/foundation.dart';

import 'chat_controller.dart';
import 'lan_direct_status.dart';

/// 控制面传输：默认实现走本机 Unix socket；测试注入内存实现。
///
/// 单独抽出来是因为 agent 的控制面只在 Unix 上可用，而控制器逻辑本身与平台无关，
/// 抽好之后在 Windows 上也能把这些逻辑测全。
abstract interface class ChatControlTransport {
  Future<Map<String, dynamic>> send(Map<String, dynamic> request);

  Future<ChatControlEvents> subscribe();
}

/// 控制面推送句柄：`events` 是 `{"event":...,"data":...}` 帧流。
abstract interface class ChatControlEvents {
  Stream<Map<String, dynamic>> get events;

  Future<void> close();
}

/// 默认传输：每条请求一条短连接，订阅一条长连接。
class SocketChatControlTransport implements ChatControlTransport {
  SocketChatControlTransport(
    this.socketPath, {
    this.timeout = const Duration(seconds: 5),
  });

  final String socketPath;
  final Duration timeout;

  @override
  Future<Map<String, dynamic>> send(Map<String, dynamic> request) =>
      AgentControlClient(socketPath, timeout: timeout).send(request);

  @override
  Future<ChatControlEvents> subscribe() async => _SocketControlEvents(
    await AgentControlClient(socketPath, timeout: timeout).subscribe(),
  );
}

class _SocketControlEvents implements ChatControlEvents {
  _SocketControlEvents(this._subscription);

  final AgentControlSubscription _subscription;

  @override
  Stream<Map<String, dynamic>> get events => _subscription.events;

  @override
  Future<void> close() => _subscription.close();
}

/// 走本机控制面的聊天控制器：daemon 持有 `role=chat` 连接，UI 只读写快照。
///
/// 与 `ChatService` 同一套 `ChatController` 接口，所以 `ChatPage` 不用改。
/// 数据流：`chat.snapshot` 拉全量 → `events.subscribe` 收到 `chat` 事件（带
/// revision）→ 再拉一次快照。写动作走 `chat.*` 命令，成功后同样拉快照，
/// 保证 UI 看到的是 daemon 的真实状态而不是本地猜测。
///
/// 见 doc/chat-core-ipc-plan.md §3.3 / §4 S3。
const List<String> _kAppManageActionIds = <String>[
  'app.install',
  'app.update',
  'app.uninstall',
];
const int _kAppTaskResultWindowMs = 10 * 60 * 1000;

class DaemonChatController extends ChangeNotifier implements ChatController {
  DaemonChatController({required this.transport});

  final ChatControlTransport transport;

  Map<String, dynamic> _status = const <String, dynamic>{};
  List<ChatMessage> _messages = <ChatMessage>[];

  /// daemon 快照里单独补发的待确认权限请求（可能不在当前群消息窗口内）。
  List<ChatMessage> _snapshotPendingConfirms = <ChatMessage>[];
  List<ChatMember> _members = <ChatMember>[];
  List<ChatTopic> _topics = <ChatTopic>[];
  List<ChatBotDef> _bots = <ChatBotDef>[];
  List<ChatDeviceStatus> _devices = <ChatDeviceStatus>[];
  List<RemoteProject> _projects = <RemoteProject>[];
  ChatMember? _self;
  ChatSlotInfo? _slot;
  String _displayName = '';
  String _avatar = '';
  String _terminalId = '';

  /// 账号派生的房间串（owner=`lobby`，member=`u_<uid>/lobby`）；以 daemon
  /// 快照为准，UI 不自己猜。
  String _room = kChatDefaultRoom;
  bool _hasCredentials = false;
  String? _lastError;

  /// 本机控制面命令失败（例如 `chat.send` 被拒 / daemon 不在）留下的错误。
  ///
  /// 与 daemon 快照里的连接 lastError 分开：快照里的 lastError 为空时不能把它
  /// 覆盖掉，否则 UI 刚写进去的「发送失败」立刻被下一次刷新抹平。
  String? _localSendError;

  /// 已处理到 daemon `actionErrorSeq` 的位置，避免同一错误重复弹提示。
  int _lastActionErrorSeq = 0;
  String? _lastErrorKind;
  ChatConnectionState _state = ChatConnectionState.disconnected;
  String? _activeGroupId;
  String _serverOwnerId = '';
  bool _hasMoreOlder = false;
  bool _loadingOlder = false;
  int _prependRevision = 0;
  int _localSeq = 0;

  final Set<String> _recalling = <String>{};
  final Map<int, int> _readCounts = <int, int>{};

  /// 进行中的文件传输进度回调：transferId → onProgress。
  final Map<String, void Function(int sent, int total)> _transferSinks =
      <String, void Function(int sent, int total)>{};

  /// 分身应用管理任务进度缓存（taskId → 进度正文 / 所属 bot / 更新时间）。
  final Map<String, ChatProgressBody> _appTaskBodies =
      <String, ChatProgressBody>{};
  final Map<String, String> _appTaskBotIds = <String, String>{};
  final Map<String, int> _appTaskAt = <String, int>{};

  ChatControlEvents? _events;
  StreamSubscription<Map<String, dynamic>>? _eventSubscription;
  Timer? _refreshTimer;
  Future<void>? _refreshing;
  bool _disposed = false;

  /// daemon 会话不会主动报「撤回失败 / 机器人错误」：这些是进程内一次性回调，
  /// 控制面只推快照变化。保留字段是为了满足接口（UI 里赋值的代码不用改）。
  @override
  void Function(String message)? onRecallError;

  @override
  void Function()? onRecallSuccess;

  @override
  void Function(String message)? onBotError;

  @override
  void Function(String message)? onTopicError;

  @override
  void Function(String taskId, String status, String preview, String error)?
  onBotTaskResult;

  final List<void Function(String, String, String, String, String, String)>
  _botTaskResultListeners =
      <void Function(String, String, String, String, String, String)>[];
  final Set<String> _notifiedTerminalTasks = <String>{};

  /// daemon 托管下派发过的任务：clientTaskId → (botId, actionId, 派发时间)。
  final Map<String, (String botId, String actionId, int at)> _dispatchMeta =
      <String, (String, String, int)>{};

  @override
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

  // ---- 连接状态 ----
  @override
  ChatConnectionState get state => _state;

  @override
  bool get isConnected => _state == ChatConnectionState.connected;

  @override
  LanDirectSnapshot get lanDirect => LanDirectSnapshot.none;

  @override
  bool get hasCredentials => _hasCredentials;

  @override
  ChatCredentials get credentials {
    if (!_hasCredentials) {
      throw StateError('daemon 会话尚未就绪：还没有可用的终端凭据');
    }
    // daemon 持有 token，UI 只拿到身份视图；这里永远不回传凭据本身。
    return ChatCredentials(
      serverUrl: '${_status['serverUrl'] ?? ''}',
      terminalId: _terminalId,
      token: '',
      room: _room,
      displayName: _displayName,
      avatar: _avatar,
    );
  }

  @override
  String get displayName => _displayName;

  @override
  String get avatar => _avatar;

  @override
  ChatMember? get self => _self;

  @override
  ChatSlotInfo? get selfSlot => _slot;

  @override
  bool get isServerOwner =>
      _terminalId.isNotEmpty &&
      _serverOwnerId.isNotEmpty &&
      _serverOwnerId == _terminalId;

  @override
  String? get lastError => _lastError ?? _localSendError;

  /// 错误类别（`dns` / `network` / ...），来自 daemon 控制面。
  /// UI 据此展示可操作引导，而不是笼统提示「无法连接云端」。
  String? get lastErrorKind => _lastErrorKind;

  /// daemon 托管的会话暂不暴露控制权交接；UI 按「无人持权」展示。
  @override
  ChatControlLease get control => ChatControlLease.none;

  @override
  bool get holdsControl => false;

  @override
  void handoffControl(String targetTerminalId) {}

  @override
  void takeoverControl() {}

  @override
  void releaseControl() {}

  // ---- 当前群数据 ----
  @override
  List<ChatMessage> get groupMessages =>
      List<ChatMessage>.unmodifiable(_messages);

  @override
  List<ChatMessage> get pendingConfirms {
    final result = <ChatMessage>[];
    final seen = <String>{};
    bool isPendingConfirm(ChatMessage message) {
      final confirm = message.confirm;
      return message.kind == ChatMessageKind.confirm &&
          !message.recalled &&
          confirm != null &&
          confirm.isPending;
    }

    // 快照单独补发的列表优先：包含离线期间积压、不在当前消息窗口里的卡。
    for (final message in _snapshotPendingConfirms) {
      if (isPendingConfirm(message) && seen.add(message.id)) {
        result.add(message);
      }
    }
    for (final message in _messages) {
      if (isPendingConfirm(message) && seen.add(message.id)) {
        result.add(message);
      }
    }
    return result;
  }

  @override
  List<ChatMember> get members => List<ChatMember>.unmodifiable(_members);

  @override
  List<ChatBotDef> get bots => List<ChatBotDef>.unmodifiable(_bots);

  @override
  List<ChatBotDef> get localBots =>
      List<ChatBotDef>.unmodifiable(_bots.where((bot) => bot.isLocal));

  @override
  List<ChatDeviceStatus> get devices =>
      List<ChatDeviceStatus>.unmodifiable(_devices);

  @override
  List<RemoteProject> get projects =>
      List<RemoteProject>.unmodifiable(_projects);

  @override
  ChatTopic? get activeGroup {
    final id = _activeGroupId;
    if (id == null) {
      return null;
    }
    for (final topic in _topics) {
      if (topic.id == id) {
        return topic;
      }
    }
    return null;
  }

  @override
  List<ChatTopic> get topics =>
      List<ChatTopic>.unmodifiable(_topics.where((topic) => !topic.isArchived));

  @override
  List<ChatTopic> get allTopics => List<ChatTopic>.unmodifiable(_topics);

  @override
  List<ChatMessage> get topicMessages => _activeGroupId == null
      ? const <ChatMessage>[]
      : List<ChatMessage>.unmodifiable(_messages);

  @override
  bool get hasMoreTopicMessages => _hasMoreOlder;

  @override
  String? get activeGroupId => _activeGroupId;

  @override
  String get serverOwnerId => _serverOwnerId;

  @override
  bool get hasMoreGroupOlder => _hasMoreOlder;

  @override
  bool get loadingGroupOlder => _loadingOlder;

  @override
  int get historyPrependRevision => _prependRevision;

  @override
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

  @override
  bool isRecalling(String id) => _recalling.contains(id);

  /// 已读人数：来自 [requestReadStatus] 的结果缓存；没查过时为 0。
  ///
  /// 快照里不带已读名单（它按单条消息查），所以气泡上的数字要点开一次才准。
  @override
  int readCountFor(int seq) => _readCounts[seq] ?? 0;

  @override
  bool canDispatchTo(ChatBotDef bot) {
    if (!bot.isSatellite || _serverOwnerId.isEmpty) {
      return true;
    }
    return isServerOwner;
  }

  // ---- 生命周期 ----
  /// 连接由 daemon 托管：页面不要自己 connect 或塞凭据。
  @override
  bool get isDaemonBacked => true;

  /// daemon 持有凭据，UI 不落盘也不接管；这里只记录一次调用。
  @override
  void attachCredentials(ChatCredentials value) {
    // 控制面控制器没有本地凭据，配对/重连由 daemon 自己完成。
  }

  @override
  Future<void> connect() async {
    if (_disposed || isConnected) {
      return;
    }
    _state = ChatConnectionState.connecting;
    notifyListeners();
    try {
      _status = await _send(<String, dynamic>{'cmd': 'chat.status'});
      _applyStatus();
      await _refresh();
      await _subscribe();
      if (_disposed) {
        return;
      }
      // 不在这里强写 connected：控制面能连上不代表 daemon 那侧的 ChatSession
      // 已经收到 ready。真实状态由 status/snapshot 的 state 决定，否则 UI 会在
      // daemon 尚未连上时误报在线并允许发消息。
    } catch (error) {
      if (_disposed) {
        return;
      }
      _state = ChatConnectionState.error;
      _lastError = '连接 daemon 会话失败：$error';
    }
    if (_disposed) {
      return;
    }
    notifyListeners();
  }

  @override
  Future<void> disconnect() async {
    _refreshTimer?.cancel();
    _refreshTimer = null;
    await _eventSubscription?.cancel();
    _eventSubscription = null;
    await _events?.close();
    _events = null;
    _state = ChatConnectionState.disconnected;
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _refreshTimer?.cancel();
    unawaited(_eventSubscription?.cancel());
    unawaited(_events?.close());
    _events = null;
    super.dispose();
  }

  // ---- 动作 ----
  @override
  String? sendText(
    String text, {
    String? topicId,
    List<ChatFile> attachments = const <ChatFile>[],
  }) {
    final value = text.trim();
    if ((value.isEmpty && attachments.isEmpty) || !isConnected) {
      return null;
    }
    final id = 'ui_${DateTime.now().microsecondsSinceEpoch}_${_localSeq++}';
    final groupId = (topicId ?? _activeGroupId)?.trim() ?? '';
    // 不在 UI 本地预造 pending 占位：daemon 的 ChatSession 是唯一聊天所有者，
    // 它会把 pending / failed 消息放进快照，确认后再替换成服务端版本。
    // 只有控制面调用本身失败时，才补一条本地失败占位并保留输入供重试。
    unawaited(
      _dispatchSend(
        id: id,
        text: value,
        groupId: groupId,
        attachments: attachments,
      ),
    );
    return id;
  }

  @override
  bool retryMessage(String id) {
    if (!isConnected) {
      return false;
    }
    ChatMessage? target;
    for (final message in _messages) {
      if (message.id == id) {
        target = message;
        break;
      }
    }
    if (target == null || !target.failed) {
      return false;
    }
    final groupId = (target.topicId ?? '').trim();
    _replaceLocalMessage(target.withSendState(ChatMessageSendState.sending));
    _localSendError = null;
    notifyListeners();
    // 优先让 daemon 原地重发同一条失败消息（chat.retry）；旧版 daemon 没有
    // 这个命令、或 daemon 侧没有这条消息时，退回 chat.send 复用同一 clientId。
    unawaited(
      _dispatchRetry(
        id: id,
        text: target.text,
        groupId: groupId,
        attachments: target.attachments,
      ),
    );
    return true;
  }

  Future<void> _dispatchRetry({
    required String id,
    required String text,
    required String groupId,
    List<ChatFile> attachments = const <ChatFile>[],
  }) async {
    try {
      final data = await _send(<String, dynamic>{
        'cmd': 'chat.retry',
        'id': id,
      });
      if (data['retried'] == true) {
        _localSendError = null;
        await _refresh();
        return;
      }
    } catch (_) {
      // Daemon 不认识 chat.retry（旧版本）：下面按 chat.send 幂等重发。
    }
    await _dispatchSend(
      id: id,
      text: text,
      groupId: groupId,
      attachments: attachments,
    );
  }

  Future<void> _dispatchSend({
    required String id,
    required String text,
    required String groupId,
    List<ChatFile> attachments = const <ChatFile>[],
  }) async {
    try {
      await _send(<String, dynamic>{
        'cmd': 'chat.send',
        'text': text,
        'topicId': groupId,
        'clientId': id,
        if (attachments.isNotEmpty)
          'attachments': <Map<String, dynamic>>[
            for (final attachment in attachments) attachment.toJson(),
          ],
      });
      _localSendError = null;
      await _refresh();
    } catch (error) {
      final reason = error is StateError ? error.message : '$error';
      _localSendError = '发送失败：$reason';
      _markLocalSendFailed(id, text, groupId, reason, attachments: attachments);
      notifyListeners();
      unawaited(_refresh());
    }
  }

  void _markLocalSendFailed(
    String id,
    String text,
    String groupId,
    String reason, {
    List<ChatFile> attachments = const <ChatFile>[],
  }) {
    ChatMessage? existing;
    for (final message in _messages) {
      if (message.id == id) {
        existing = message;
        break;
      }
    }
    if (existing != null) {
      _replaceLocalMessage(
        existing.withSendState(ChatMessageSendState.failed, sendError: reason),
      );
      return;
    }
    final self =
        _self ??
        ChatMember(
          id: _terminalId,
          name: _displayName.isEmpty ? _terminalId : _displayName,
          avatar: _avatar,
        );
    _messages = <ChatMessage>[
      ..._messages,
      ChatMessage(
        id: id,
        room: _room,
        from: self,
        kind: ChatMessageKind.text,
        topicId: groupId.isEmpty ? null : groupId,
        text: text,
        attachments: attachments,
        createdAt: DateTime.now(),
        sendState: ChatMessageSendState.failed,
        sendError: reason,
      ),
    ];
  }

  void _replaceLocalMessage(ChatMessage next) {
    _messages = <ChatMessage>[
      for (final message in _messages)
        if (message.id == next.id) next else message,
    ];
  }

  @override
  void markRead(int lastSeq) {
    if (!isConnected || lastSeq <= 0) {
      return;
    }
    unawaited(
      _command(<String, dynamic>{'cmd': 'chat.read', 'lastSeq': lastSeq}),
    );
  }

  @override
  void loadOlderGroup() {
    if (!isConnected || !_hasMoreOlder || _loadingOlder) {
      return;
    }
    _loadingOlder = true;
    notifyListeners();
    unawaited(
      _command(<String, dynamic>{'cmd': 'chat.history'})
          .then((data) => _applySnapshot(data))
          .whenComplete(() {
            _loadingOlder = false;
            notifyListeners();
          }),
    );
  }

  @override
  void selectGroup(String? topicId) {
    final value = topicId?.trim() ?? '';
    _activeGroupId = value.isEmpty ? null : value;
    _messages = <ChatMessage>[];
    notifyListeners();
    if (!isConnected) {
      return;
    }
    unawaited(
      _command(<String, dynamic>{'cmd': 'chat.selectGroup', 'groupId': value})
          .then((_) => _refresh()),
    );
  }

  @override
  void loadTopicMessages(String topicId, {bool older = false}) {
    if (older) {
      loadOlderGroup();
      return;
    }
    selectGroup(topicId);
  }

  @override
  void createTopicHandoff({
    required String topicId,
    required String toTerminalId,
    String? summary,
    String? fromTaskId,
  }) {
    if (!isConnected || topicId.isEmpty || toTerminalId.trim().isEmpty) {
      return;
    }
    final note = summary?.trim() ?? '';
    final task = fromTaskId?.trim() ?? '';
    unawaited(
      _command(<String, dynamic>{
        'cmd': 'chat.topic.handoff',
        'topicId': topicId,
        'toTerminalId': toTerminalId,
        if (note.isNotEmpty) 'summary': note,
        if (task.isNotEmpty) 'fromTaskId': task,
      }).then((_) => _refresh()),
    );
  }

  @override
  void recallMessage(String id) {
    if (!isConnected || id.isEmpty) {
      return;
    }
    _recalling.add(id);
    notifyListeners();
    unawaited(
      _command(<String, dynamic>{'cmd': 'chat.recall', 'id': id})
          .then((_) => _refresh())
          .whenComplete(() => _recalling.remove(id)),
    );
  }

  @override
  void rename(String name) {
    final value = name.trim();
    if (!isConnected || value.isEmpty) {
      return;
    }
    unawaited(
      _command(<String, dynamic>{'cmd': 'chat.rename', 'displayName': value})
          .then((_) => _refresh()),
    );
  }

  @override
  void setAvatar(String avatar) {
    if (!isConnected) {
      return;
    }
    unawaited(
      _command(<String, dynamic>{'cmd': 'chat.avatar', 'avatar': avatar.trim()})
          .then((_) => _refresh()),
    );
  }

  @override
  void setReadReceipts(bool enabled) =>
      _setPrefs(<String, Object?>{'readReceipts': enabled});

  @override
  void setBotConsent(bool enabled) =>
      _setPrefs(<String, Object?>{'botConsent': enabled});

  @override
  void setBotContext(bool enabled) =>
      _setPrefs(<String, Object?>{'botContext': enabled});

  void _setPrefs(Map<String, Object?> patch) {
    if (!isConnected) {
      return;
    }
    unawaited(
      _command(<String, dynamic>{'cmd': 'chat.prefs', ...patch})
          .then((_) => _refresh()),
    );
  }

  @override
  Future<ChatReadStatus?> requestReadStatus(int seq) async {
    if (!isConnected || seq <= 0) {
      return null;
    }
    try {
      final data = await _send(<String, dynamic>{
        'cmd': 'chat.readStatus',
        'seq': seq,
      });
      final status = ChatReadStatus.tryParse(data);
      if (status != null) {
        _readCounts[seq] = status.readers.length;
        notifyListeners();
      }
      return status;
    } catch (_) {
      return null;
    }
  }

  @override
  void respondBotConfirm({required String confirmId, required bool approved}) {
    if (!isConnected || confirmId.isEmpty) {
      return;
    }
    unawaited(
      _command(<String, dynamic>{
        'cmd': 'chat.confirm',
        'confirmId': confirmId,
        'approved': approved,
      }).then((_) => _refresh()),
    );
  }

  @override
  void respondInteraction({
    required String taskId,
    required String interactionId,
    required String answer,
  }) {
    if (!isConnected || taskId.isEmpty || interactionId.isEmpty) {
      return;
    }
    unawaited(
      _command(<String, dynamic>{
        'cmd': 'chat.interaction',
        'taskId': taskId,
        'interactionId': interactionId,
        'answer': answer,
      }).then((_) => _refresh()),
    );
  }

  @override
  String? dispatchBotTask({
    required String botId,
    required String actionId,
    Map<String, dynamic>? args,
    String? instruction,
    String? script,
    String? taskId,
    String? topicId,
    String? appId,
    bool userConfirmed = false,
  }) {
    if (!isConnected || botId.isEmpty || actionId.isEmpty) {
      return null;
    }
    final id = taskId?.trim().isNotEmpty == true
        ? taskId!.trim()
        : 'ui_ct_${DateTime.now().microsecondsSinceEpoch}';
    _dispatchMeta[id] = (
      botId,
      actionId,
      DateTime.now().millisecondsSinceEpoch,
    );
    if (_dispatchMeta.length > 200) {
      _dispatchMeta.remove(_dispatchMeta.keys.first);
    }
    unawaited(
      _command(<String, dynamic>{
        'cmd': 'chat.dispatch',
        'botId': botId,
        'actionId': actionId,
        'args': args ?? const <String, dynamic>{},
        'instruction': ?instruction,
        'script': ?script,
        'taskId': id,
        'topicId': ?topicId,
        'appId': ?appId,
        if (userConfirmed) 'userConfirmed': true,
      }),
    );
    return id;
  }

  @override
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

  @override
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
    for (final entry in _appTaskBodies.entries) {
      final body = entry.value;
      if (_appTaskBotIds[entry.key] != targetBot ||
          body.appId != targetApp ||
          !_kAppManageActionIds.contains(body.actionId)) {
        continue;
      }
      final at = _appTaskAt[entry.key] ?? 0;
      if (!body.isTerminal) {
        if (at >= activeAt) {
          active = body;
          activeAt = at;
        }
      } else if (at > 0 && now - at <= _kAppTaskResultWindowMs) {
        if (at >= finishedAt) {
          finished = body;
          finishedAt = at;
        }
      }
    }
    return active ?? finished;
  }

  @override
  Future<void> refreshAppManageTasks({required String botId}) async {
    final targetBot = botId.trim();
    if (targetBot.isEmpty) {
      return;
    }
    try {
      final data = await _send(<String, dynamic>{
        'cmd': 'chat.task.list',
        'botId': targetBot,
      });
      final raw = data['tasks'];
      if (raw is! List) {
        return;
      }
      for (final item in raw) {
        final progress = RemoteBotTaskProgress.tryParse(item);
        if (progress == null) {
          continue;
        }
        var botName = progress.botId;
        for (final bot in _bots) {
          if (bot.id == progress.botId) {
            botName = bot.name;
            break;
          }
        }
        final action = progress.actionId.trim();
        final label = action.isEmpty
            ? '${botName.isEmpty ? '分身' : botName} · 任务'
            : '${botName.isEmpty ? '分身' : botName} · $action';
        final body = ChatProgressBody(
          taskId: progress.taskId,
          actionId: progress.actionId,
          appId: progress.appId,
          label: label,
          status: progress.status.isEmpty ? 'running' : progress.status,
          note: progress.note,
          phase: progress.phase,
        );
        final existing = _appTaskBodies[progress.taskId];
        if (existing != null && existing.isTerminal && !body.isTerminal) {
          continue;
        }
        _appTaskBodies[progress.taskId] = body;
        _appTaskBotIds[progress.taskId] = progress.botId.isEmpty
            ? targetBot
            : progress.botId;
        _appTaskAt[progress.taskId] = progress.at > 0
            ? progress.at
            : DateTime.now().millisecondsSinceEpoch;
      }
      if (!_disposed) {
        notifyListeners();
      }
    } catch (_) {
      // 查询失败保留已有缓存；下次重开弹窗会再查。
    }
  }

  @override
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
    if (!isConnected || name.trim().isEmpty) {
      return;
    }
    unawaited(
      _command(<String, dynamic>{
        'cmd': 'chat.topic.create',
        'name': name,
        'kind': kind,
        'appId': appId,
        'actionId': actionId,
        'projectId': projectId,
        if (scopeType.isNotEmpty) 'scopeType': scopeType,
        if (scopeId.isNotEmpty) 'scopeId': scopeId,
        'participants': participants,
        if (invokeArgs.isNotEmpty) 'invokeArgs': invokeArgs,
      }).then((_) => _refresh()),
    );
  }

  @override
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
    unawaited(
      _command(<String, dynamic>{
        'cmd': 'chat.topic.update',
        'topicId': topicId,
        'appId': ?appId,
        'actionId': ?actionId,
        'projectId': ?projectId,
        'scopeType': ?scopeType,
        'scopeId': ?scopeId,
        'participants': ?participants,
        'invokeArgs': ?invokeArgs,
      }).then((_) => _refresh()),
    );
  }

  @override
  void archiveTopic(String topicId) {
    if (!isConnected || topicId.isEmpty) {
      return;
    }
    unawaited(
      _command(<String, dynamic>{
        'cmd': 'chat.topic.archive',
        'topicId': topicId,
      }).then((_) => _refresh()),
    );
  }

  @override
  void cancelBotTask(String taskId) {
    if (!isConnected || taskId.isEmpty) {
      return;
    }
    unawaited(
      _command(<String, dynamic>{'cmd': 'chat.task.cancel', 'taskId': taskId})
          .then((_) => _refresh()),
    );
  }

  @override
  void renameTopic(String topicId, String name, {bool byUser = false}) {
    if (!isConnected || topicId.isEmpty || name.trim().isEmpty) {
      return;
    }
    unawaited(
      _command(<String, dynamic>{
        'cmd': 'chat.topic.rename',
        'topicId': topicId,
        'name': name,
        'byUser': byUser,
      }).then((_) => _refresh()),
    );
  }

  @override
  void requestTopics({bool includeArchived = true}) {
    if (!isConnected) {
      return;
    }
    unawaited(
      _command(<String, dynamic>{
        'cmd': 'chat.topic.list',
        'includeArchived': includeArchived,
      }),
    );
  }

  /// 文件通道：daemon 读盘 + 出网，字节不穿过 IPC；进度走 `chat.transfer` 事件。
  @override
  Future<ChatFile?> uploadFile(
    String path, {
    void Function(int sent, int total)? onProgress,
    String? topicId,
    String? transferId,
    bool deferMessage = false,
  }) async {
    if (!isConnected) {
      throw StateError('daemon 会话未连接');
    }
    final id = transferId?.trim().isNotEmpty == true
        ? transferId!.trim()
        : 'up_${DateTime.now().microsecondsSinceEpoch}';
    if (onProgress != null) {
      _transferSinks[id] = onProgress;
    }
    try {
      final data = await _send(<String, dynamic>{
        'cmd': 'chat.upload',
        'path': path,
        'topicId': ?topicId,
        'transferId': id,
        if (deferMessage) 'defer': true,
      });
      return ChatFile.tryParse(data);
    } finally {
      _transferSinks.remove(id);
    }
  }

  @override
  Future<void> downloadFile(
    ChatFile file,
    String targetPath, {
    String? transferId,
  }) async {
    if (!isConnected) {
      throw StateError('daemon 会话未连接');
    }
    final id = transferId?.trim().isNotEmpty == true
        ? transferId!.trim()
        : 'down_${DateTime.now().microsecondsSinceEpoch}';
    await _send(<String, dynamic>{
      'cmd': 'chat.download',
      'url': file.url,
      'targetPath': targetPath,
      'transferId': id,
    });
  }

  @override
  bool cancelTransfer(String transferId) {
    final id = transferId.trim();
    if (id.isEmpty || !isConnected) {
      return false;
    }
    unawaited(
      _command(<String, dynamic>{
        'cmd': 'chat.transfer.cancel',
        'transferId': id,
      }),
    );
    return true;
  }

  // ---- 内部 ----

  Future<void> _subscribe() async {
    final events = await transport.subscribe();
    _events = events;
    _eventSubscription = events.events.listen((frame) {
      final event = frame['event'];
      if (event == 'chat.transfer') {
        _handleTransfer(frame['data']);
        return;
      }
      if (event == 'connection') {
        _applyConnectionEvent(frame['data']);
        return;
      }
      if (event != 'chat') {
        return;
      }
      _scheduleRefresh();
    });
  }

  /// 控制面 `connection` 事件：把 daemon 的真实断线原因实时带到 UI。
  ///
  /// 以前只有 `chat` 事件会触发刷新，DNS 故障期间 daemon 每 30s 重连一次
  /// 却不改聊天快照，界面就一直停在笼统的「无法连接云端」。
  void _applyConnectionEvent(Object? data) {
    if (data is! Map) {
      return;
    }
    final connected = data['connected'] == true;
    final error = data['lastError'];
    _lastError = connected || error is! String || error.isEmpty ? null : error;
    final kind = data['errorKind'];
    _lastErrorKind = connected || kind is! String || kind.isEmpty ? null : kind;
    notifyListeners();
  }

  /// 把 `chat.transfer` 进度转给对应的上传回调；`done` 时清掉挂起项。
  void _handleTransfer(Object? data) {
    if (data is! Map) {
      return;
    }
    final id = '${data['transferId'] ?? ''}';
    final sink = _transferSinks[id];
    if (sink == null) {
      return;
    }
    if (data['done'] == true) {
      _transferSinks.remove(id);
      return;
    }
    final sent = data['sent'];
    final total = data['total'];
    if (sent is num && total is num && total > 0) {
      sink(sent.toInt(), total.toInt());
    }
  }

  /// 合并 100ms 内的连续变更：任务/消息常成串到达。
  void _scheduleRefresh() {
    if (_disposed || _refreshTimer != null) {
      return;
    }
    _refreshTimer = Timer(const Duration(milliseconds: 100), () {
      _refreshTimer = null;
      unawaited(_refresh());
    });
  }

  /// 拉一次全量快照；并发调用共享同一次请求。
  Future<void> _refresh() {
    final pending = _refreshing;
    if (pending != null) {
      return pending;
    }
    final future = _send(<String, dynamic>{'cmd': 'chat.snapshot'})
        .then(_applySnapshot)
        .catchError((Object error) {
          _lastError = '刷新 daemon 会话失败：$error';
        })
        .whenComplete(() => _refreshing = null);
    _refreshing = future;
    return future;
  }

  void _applyStatus() {
    _terminalId = '${_status['terminalId'] ?? ''}';
    _hasCredentials = _status['hasCredentials'] == true;
    _displayName = '${_status['displayName'] ?? ''}';
    _avatar = '${_status['avatar'] ?? ''}';
    final room = _nullIfEmpty(_status['room']);
    if (room != null) {
      _room = room;
    }
    _activeGroupId = _nullIfEmpty(_status['activeGroupId']);
    _serverOwnerId = '${_status['serverOwnerId'] ?? ''}';
    final error = _status['lastError'];
    _lastError = error is String && error.isNotEmpty ? error : null;
    final kind = _status['lastErrorKind'];
    _lastErrorKind = kind is String && kind.isNotEmpty ? kind : null;
    final state = _status['state'];
    if (state is String) {
      _state = ChatConnectionState.values.firstWhere(
        (value) => value.name == state,
        orElse: () => ChatConnectionState.disconnected,
      );
    }
  }

  void _applySnapshot(Map<String, dynamic> data) {
    final previousFirst = _messages.isEmpty ? null : _messages.first.id;
    final parsed = <ChatMessage>[];
    final rawMessages = data['messages'];
    if (rawMessages is List) {
      for (final item in rawMessages) {
        final message = ChatMessage.tryParse(item);
        if (message != null) {
          parsed.add(message);
        }
      }
    }
    // 本地还没被 daemon 确认的乐观 / 失败消息保留在末尾，避免闪烁或被抹掉。
    final known = <String>{for (final message in parsed) message.id};
    final pendingLocal = <ChatMessage>[
      for (final message in _messages)
        if (message.isUnconfirmed && !known.contains(message.id)) message,
    ];
    // 前插检测：新的第一条换了、且旧的第一条仍在列表里 = 往上翻了一页。
    if (previousFirst != null &&
        parsed.isNotEmpty &&
        parsed.first.id != previousFirst &&
        parsed.any((message) => message.id == previousFirst)) {
      _prependRevision++;
    }
    _messages = <ChatMessage>[...parsed, ...pendingLocal];
    final rawPendingConfirms = data['pendingConfirms'];
    if (rawPendingConfirms is List) {
      _snapshotPendingConfirms = _parseList(
        rawPendingConfirms,
        ChatMessage.tryParse,
      );
    } else {
      _snapshotPendingConfirms = <ChatMessage>[];
    }

    _members = _parseList(data['members'], ChatMember.tryParse);
    _bots = _parseList(data['bots'], ChatBotDef.tryParse);
    _devices = _parseList(data['devices'], ChatDeviceStatus.tryParse);
    _projects = _parseList(data['projects'], RemoteProject.tryParse);
    _topics = _parseList(data['topics'], ChatTopic.tryParse);
    _self = ChatMember.tryParse(data['self']);
    _slot = ChatSlotInfo.tryParse(data['selfSlot']);
    _activeGroupId = _nullIfEmpty(data['activeGroupId']);
    _serverOwnerId = '${data['serverOwnerId'] ?? _serverOwnerId}';
    _hasMoreOlder = data['hasMoreOlder'] == true;
    _loadingOlder = data['loadingOlder'] == true;
    final displayName = data['displayName'];
    if (displayName is String && displayName.isNotEmpty) {
      _displayName = displayName;
    }
    final avatar = data['avatar'];
    if (avatar is String) {
      _avatar = avatar;
    }
    final room = _nullIfEmpty(data['room']);
    if (room != null) {
      _room = room;
    }
    final error = data['lastError'];
    if (error is String) {
      _lastError = error.isEmpty ? null : error;
    }
    final kind = data['lastErrorKind'];
    if (kind is String) {
      _lastErrorKind = kind.isEmpty ? null : kind;
    }
    // daemon 侧的一次性动作错误（主题拒绝 / 机器人错误 / 撤回失败）：按序号
    // 去重后转成页面已有的 toast 回调，不再在跨进程边界上被静默吞掉。
    final actionSeq = data['actionErrorSeq'];
    if (actionSeq is num && actionSeq.toInt() > _lastActionErrorSeq) {
      _lastActionErrorSeq = actionSeq.toInt();
      final actionError = data['actionError'];
      if (actionError is String && actionError.isNotEmpty) {
        final scope = data['actionErrorScope'];
        if (scope == 'topic' && onTopicError != null) {
          onTopicError!(actionError);
        } else if (scope == 'recall' && onRecallError != null) {
          onRecallError!(actionError);
        } else if (onBotError != null) {
          onBotError!(actionError);
        } else if (scope != 'topic' && scope != 'recall') {
          _lastError = actionError;
        }
      }
    }
    // snapshot 带 daemon 会话的真实连接态：daemon 收到 ready 后事件会触发刷新，
    // 这里同步回 UI，避免控制面已连、聊天却一直是 connecting 的假在线。
    final state = data['state'];
    if (state is String) {
      _state = ChatConnectionState.values.firstWhere(
        (value) => value.name == state,
        orElse: () => _state,
      );
    }
    if (_botTaskResultListeners.isNotEmpty) {
      for (final message in parsed) {
        final body = message.body;
        if (body is! ChatProgressBody ||
            !body.isTerminal ||
            body.taskId.isEmpty ||
            !_notifiedTerminalTasks.add(body.taskId)) {
          continue;
        }
        final botId = message.from.id;
        // daemon 控制面只推终态进度卡、不推 bot_task_result；用派发时的
        // (botId, actionId, 时间) 把终态卡还原回派发方的 clientTaskId。
        var clientTaskId = '';
        int? matchedAt;
        for (final entry in _dispatchMeta.entries) {
          final meta = entry.value;
          if (meta.$1 != botId || meta.$2 != body.actionId) {
            continue;
          }
          final messageAt = message.createdAt.millisecondsSinceEpoch;
          if (messageAt < meta.$3 - 2000) {
            continue;
          }
          if (matchedAt == null || meta.$3.compareTo(matchedAt) > 0) {
            matchedAt = meta.$3;
            clientTaskId = entry.key;
          }
        }
        if (clientTaskId.isNotEmpty) {
          _dispatchMeta.remove(clientTaskId);
        }
        for (final listener
            in List<
              void Function(String, String, String, String, String, String)
            >.of(_botTaskResultListeners)) {
          listener(
            clientTaskId,
            body.taskId,
            botId,
            body.status,
            '',
            body.note,
          );
        }
      }
      if (_notifiedTerminalTasks.length > 200) {
        _notifiedTerminalTasks.clear();
      }
    }
    notifyListeners();
  }

  List<T> _parseList<T>(Object? raw, T? Function(Object?) parser) {
    if (raw is! List) {
      return <T>[];
    }
    final result = <T>[];
    for (final item in raw) {
      final parsed = parser(item);
      if (parsed != null) {
        result.add(parsed);
      }
    }
    return result;
  }

  String? _nullIfEmpty(Object? value) {
    if (value is! String) {
      return null;
    }
    final trimmed = value.trim();
    return trimmed.isEmpty ? null : trimmed;
  }

  /// 发一条命令并返回 `data`；`ok:false` 时抛错。
  Future<Map<String, dynamic>> _send(Map<String, dynamic> request) async {
    final response = await transport.send(request);
    if (response['ok'] != true) {
      throw StateError('${response['error'] ?? '控制面拒绝了请求'}');
    }
    final data = response['data'];
    return data is Map ? Map<String, dynamic>.from(data) : <String, dynamic>{};
  }

  /// 动作类命令：失败只记日志，不让 UI 崩。
  ///
  /// 会话类命令（`chat.topic.*`）失败必须交给 [onTopicError]：对话框已经关掉，
  /// 只写 `lastError` 用户看不到任何反馈，会误以为创建成功。
  Future<Map<String, dynamic>> _command(Map<String, dynamic> request) async {
    try {
      return await _send(request);
    } catch (error) {
      final reason = error is StateError ? error.message : '$error';
      final cmd = '${request['cmd']}';
      if (cmd.startsWith('chat.topic') && onTopicError != null) {
        onTopicError!(
          cmd == 'chat.topic.create' ? '创建会话失败：$reason' : '会话操作失败：$reason',
        );
        return <String, dynamic>{};
      }
      _lastError = '$cmd 失败：$reason';
      notifyListeners();
      return <String, dynamic>{};
    }
  }
}
