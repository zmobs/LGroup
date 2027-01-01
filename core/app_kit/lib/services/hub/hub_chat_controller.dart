import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart' as crypto;
import 'package:flutter/foundation.dart';
import 'package:lgroup_chat_core/lgroup_chat_core.dart';
import 'package:lgroup_hub_core/hub_core.dart';
import 'package:path/path.dart' as p;

import '../../core/app_logger.dart';
import '../../data/app_config.dart';
import '../../models/llm_agent.dart';
import '../../models/llm_config.dart';
import '../chat/chat_controller.dart';
import '../chat/lan_direct_status.dart';
import 'hub_client_cache.dart';
import 'hub_device_controller.dart';
import 'hub_pairing_controller.dart';
import 'hub_process_launcher.dart';

/// 桌面 UI 的 Hub 客户端控制器（P1）：把聊天界面接到主终端本地 Hub daemon
/// 的回环控制端点（[HubControlClient]），不再依赖云端 Room 连接。
///
/// - 读写都走 Hub 命令（`chat.*`），事件由 `/v1/events` SSE 推送；
/// - `isDaemonBacked == true`，页面只订阅渲染，不读也不落云端凭据；
/// - 冷启动连上后把桌面端已解析的大模型配置推给 Hub（`hub.llm.configure`），
///   模型密钥只落在本地 `hub/llm.json`；桌面 UI 关闭后 daemon 仍可完成多轮对话。
class HubChatController extends ChangeNotifier
    implements
        ChatController,
        HubPairingCodeController,
        HubSatelliteController,
        HubDeviceManagementController {
  HubChatController({
    required Directory dataDirectory,
    HubControlClient? client,
    HubProcessLauncher? launcher,
    AppConfig? config,
    HubClientCacheStore? cacheStore,
    this.autoLaunchHub = true,
    String displayName = '桌面',
  }) : _client = client ?? HubControlClient(HubPaths(dataDirectory.path)),
       _launcher = launcher ?? HubProcessLauncher(),
       _config = config ?? AppConfig.instance,
       _cacheStore = cacheStore ?? HubClientCacheStore(dataDirectory),
       _displayName = displayName.trim().isEmpty ? '桌面' : displayName.trim() {
    _credentials = ChatCredentials(
      serverUrl: 'http://127.0.0.1',
      terminalId: _terminalId,
      token: 'hub',
      room: kChatDefaultRoom,
      displayName: _displayName,
    );
  }

  final HubControlClient _client;
  final HubProcessLauncher _launcher;
  final AppConfig _config;
  final HubClientCacheStore _cacheStore;
  final bool autoLaunchHub;
  final Random _random = Random.secure();

  late ChatCredentials _credentials;
  String _terminalId = 'hub-local';
  String _serverOwnerId = '';
  int _epoch = 1;
  String _displayName;
  String _avatar = '';
  final bool _hasCredentials = true;

  ChatConnectionState _state = ChatConnectionState.disconnected;
  String? _lastError;
  HubLaunchStatus? _launchStatus;
  Map<String, dynamic>? _lastHubStatus;
  bool _disposed = false;
  bool _manualDisconnect = false;
  StreamSubscription<Map<String, dynamic>>? _eventSubscription;
  Timer? _reconnectTimer;
  void Function()? _llmListener;

  List<ChatMessage> _messages = <ChatMessage>[];
  List<ChatMessage> _topicMessages = <ChatMessage>[];
  List<ChatTopic> _topics = <ChatTopic>[];
  List<ChatBotDef> _bots = <ChatBotDef>[];
  List<ChatBotDef> _localBots = <ChatBotDef>[];
  List<ChatDeviceStatus> _devices = const <ChatDeviceStatus>[];
  List<Map<String, dynamic>> _hubPeers = const <Map<String, dynamic>>[];
  bool _hubPeersLoaded = false;
  bool _hubPeersLoading = false;
  bool _hubPeersIncludeRevoked = false;
  int _hubPeersRevision = 0;
  String? _hubPeersError;
  String? _hubPeerActionError;
  List<Map<String, dynamic>> _hubSatellites = const <Map<String, dynamic>>[];
  bool _hubSatellitesLoaded = false;
  bool _hubSatellitesLoading = false;
  bool _hubSatellitesIncludeRevoked = false;
  int _hubSatellitesRevision = 0;
  String? _hubSatellitesError;
  String? _hubSatelliteActionError;
  Map<String, dynamic>? _hubPairCode;
  String? _hubPairError;
  bool _hubPairBusy = false;
  List<Map<String, dynamic>> _hubDevices = const <Map<String, dynamic>>[];
  bool _hubDevicesLoaded = false;
  bool _hubDevicesLoading = false;
  int _hubDevicesRevision = 0;
  String? _hubDevicesError;
  String? _hubDeviceActionError;
  final Set<String> _activeTransfers = <String>{};
  final Set<String> _cancelledTransfers = <String>{};
  String? _activeGroupId;
  bool _hasMoreOlder = false;
  bool _loadingOlder = false;
  int _prependRevision = 0;
  bool _topicHasMore = false;
  bool _topicLoadingOlder = false;
  int _latestSeqValue = 0;
  final Set<String> _recalling = <String>{};
  List<ChatMessage> _pendingConfirms = <ChatMessage>[];
  final Map<String, Map<String, dynamic>> _pendingConfirmMeta =
      <String, Map<String, dynamic>>{};
  final Map<String, String> _taskIdByClientId = <String, String>{};
  final Map<String, String> _clientIdByTaskId = <String, String>{};
  int _lastSentReadSeq = 0;

  bool _usingReadOnlyCache = false;
  bool _offlineCacheLoadInFlight = false;
  String _boundHubIdForCache = '';
  int? _cacheUpdatedAtMs;
  bool _cacheDirty = false;
  Timer? _cacheSaveTimer;
  Future<void>? _cachePersistFuture;
  Future<void>? _cacheCleanupFuture;
  final List<Map<String, dynamic>> _rawLobbyMessages = <Map<String, dynamic>>[];
  final Map<String, List<Map<String, dynamic>>> _rawTopicMessages =
      <String, List<Map<String, dynamic>>>{};
  final List<Map<String, dynamic>> _rawTopics = <Map<String, dynamic>>[];
  final List<Map<String, dynamic>> _rawBots = <Map<String, dynamic>>[];
  final List<Map<String, dynamic>> _rawDevices = <Map<String, dynamic>>[];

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

  final List<
    void Function(
      String clientTaskId,
      String serverTaskId,
      String botId,
      String status,
      String preview,
      String error,
    )
  >
  _botTaskResultListeners =
      <
        void Function(
          String clientTaskId,
          String serverTaskId,
          String botId,
          String status,
          String preview,
          String error,
        )
      >[];

  void _notify() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  static String _errorText(Object error) {
    if (error is HubControlException) {
      return error.message;
    }
    if (error is HubNotRunningException) {
      return error.message;
    }
    return '$error';
  }

  Future<Map<String, dynamic>> _invoke(
    String command, [
    Map<String, dynamic> args = const <String, dynamic>{},
    String? reqId,
  ]) {
    return _client.invoke(
      command,
      args: args,
      principalId: 'ui:$_terminalId',
      reqId: reqId,
    );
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
      throw StateError('主终端会话尚未就绪');
    }
    return _credentials;
  }

  @override
  String get displayName => _displayName;

  @override
  String get avatar => _avatar;

  @override
  ChatMember? get self =>
      ChatMember(id: _terminalId, name: _displayName, avatar: _avatar);

  @override
  ChatSlotInfo? get selfSlot => null;

  @override
  bool get isServerOwner => true;

  @override
  ChatControlLease get control => ChatControlLease(
    holderTerminalId: _serverOwnerId.isEmpty ? _terminalId : _serverOwnerId,
    holderOnline: isConnected,
    epoch: _epoch,
    deviceLabel: _displayName,
  );

  @override
  bool get holdsControl => true;

  @override
  void handoffControl(String targetTerminalId) {}

  @override
  void takeoverControl() {}

  @override
  void releaseControl() {}

  @override
  void cancelBotTask(String taskId) {
    if (!isConnected || taskId.trim().isEmpty) {
      return;
    }
    final serverTaskId = _taskIdByClientId[taskId.trim()] ?? taskId.trim();
    unawaited(() async {
      try {
        await _invoke('task.cancel', <String, dynamic>{
          'taskId': serverTaskId,
          'byId': _terminalId,
        });
      } on Object catch (error) {
        onBotError?.call(_errorText(error));
      }
    }());
  }

  @override
  String? get lastError => _lastError;

  /// 最近一次自动拉起主终端服务的结果；未尝试或已成功连接后可能为 null。
  HubLaunchStatus? get hubLaunchStatus => _launchStatus;

  /// 主终端服务未安装（未找到 lgroup-hub 可执行文件）时为 true。
  bool get hubNeedsInstall => _launchStatus == HubLaunchStatus.notInstalled;

  /// 当前是否正在展示本地只读缓存（主终端服务未运行/不可达且缓存已加载）。
  bool get isReadOnlyCache => _usingReadOnlyCache && !isConnected;

  /// 本地只读缓存快照的写入时间；未加载缓存时为 null。
  DateTime? get cacheUpdatedAt => _cacheUpdatedAtMs == null
      ? null
      : DateTime.fromMillisecondsSinceEpoch(_cacheUpdatedAtMs!);

  /// 当前只读缓存所属的 Hub id；未加载缓存时为空串。
  String get cacheHubId => _boundHubIdForCache;

  /// 隐私清理接口：删除本机全部 Hub 客户端只读缓存（退出/注销时可调用）。
  Future<void> clearLocalCache() async {
    _cacheSaveTimer?.cancel();
    _cacheSaveTimer = null;
    _cacheDirty = false;
    await _cacheStore.clearAll();
    _rawLobbyMessages.clear();
    _rawTopicMessages.clear();
    _rawTopics.clear();
    _rawBots.clear();
    _rawDevices.clear();
    _usingReadOnlyCache = false;
    _cacheUpdatedAtMs = null;
    _boundHubIdForCache = '';
    if (!isConnected) {
      _messages = <ChatMessage>[];
      _topicMessages = <ChatMessage>[];
      _topics = <ChatTopic>[];
      _bots = <ChatBotDef>[];
      _localBots = <ChatBotDef>[];
      _devices = const <ChatDeviceStatus>[];
      _hubDevices = const <Map<String, dynamic>>[];
      _hubDevicesLoaded = false;
      _activeGroupId = null;
      _pendingConfirms = <ChatMessage>[];
      _pendingConfirmMeta.clear();
    }
    _notify();
  }

  // ---- 数据 ----

  @override
  List<ChatMessage> get groupMessages {
    if (_activeGroupId == null) {
      return List<ChatMessage>.unmodifiable(_messages);
    }
    return List<ChatMessage>.unmodifiable(_topicMessages);
  }

  @override
  List<ChatMessage> get pendingConfirms =>
      List<ChatMessage>.unmodifiable(_pendingConfirms);

  @override
  List<ChatMember> get members {
    final result = <ChatMember>[];
    final seen = <String>{};
    void add(ChatMember member) {
      if (seen.add(member.id)) {
        result.add(member);
      }
    }

    final me = self;
    if (me != null) {
      add(me);
    }
    for (final bot in _bots) {
      add(ChatMember(id: bot.id, name: bot.name, isBot: true));
    }
    for (final message in <ChatMessage>[..._messages, ..._topicMessages]) {
      add(message.from);
    }
    return List<ChatMember>.unmodifiable(result);
  }

  @override
  List<ChatBotDef> get bots => List<ChatBotDef>.unmodifiable(_bots);

  @override
  List<ChatBotDef> get localBots =>
      List<ChatBotDef>.unmodifiable(_bots.where((bot) => bot.isLocal));

  @override
  List<ChatDeviceStatus> get devices =>
      List<ChatDeviceStatus>.unmodifiable(_devices);

  @override
  List<RemoteProject> get projects => const <RemoteProject>[];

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
      : List<ChatMessage>.unmodifiable(_topicMessages);

  @override
  bool get hasMoreTopicMessages => _topicHasMore;

  @override
  String get serverOwnerId =>
      _serverOwnerId.isEmpty ? _terminalId : _serverOwnerId;

  @override
  bool canDispatchTo(ChatBotDef bot) => true;

  @override
  String? get activeGroupId => _activeGroupId;

  @override
  bool get hasMoreGroupOlder =>
      _activeGroupId == null ? _hasMoreOlder : _topicHasMore;

  @override
  bool get loadingGroupOlder =>
      _activeGroupId == null ? _loadingOlder : _topicLoadingOlder;

  @override
  int get historyPrependRevision => _prependRevision;

  @override
  int get latestSeq {
    var max = _latestSeqValue;
    final list = _activeGroupId == null ? _messages : _topicMessages;
    for (final message in list) {
      final seq = message.seq;
      if (seq != null && seq > max) {
        max = seq;
      }
    }
    return max;
  }

  @override
  bool isRecalling(String id) => _recalling.contains(id);

  @override
  int readCountFor(int seq) => 0;

  // ---- 生命周期 ----

  @override
  bool get isDaemonBacked => true;

  @override
  void attachCredentials(ChatCredentials value) {
    // Hub 模式没有云端凭据；身份与令牌都由主终端服务给出。
  }

  @override
  Future<void> connect() async {
    if (_disposed ||
        _state == ChatConnectionState.connected ||
        _state == ChatConnectionState.connecting) {
      return;
    }
    _manualDisconnect = false;
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    _state = ChatConnectionState.connecting;
    _lastError = null;
    _launchStatus = null;
    _notify();
    try {
      if (autoLaunchHub) {
        final result = await _launcher.ensureRunning(
          _client.paths.dataDirectory,
        );
        if (_disposed || _manualDisconnect) {
          return;
        }
        _launchStatus = result.status;
        if (!result.isReady) {
          _state = ChatConnectionState.error;
          _lastError = result.message;
          _notify();
          unawaited(_loadOfflineCache());
          if (result.status == HubLaunchStatus.failed) {
            _scheduleReconnect();
          }
          return;
        }
      }
      final stream = _client.events();
      _eventSubscription = stream.listen(
        _onEvent,
        onError: _onEventError,
        onDone: _onEventClosed,
        cancelOnError: false,
      );
    } on Object catch (error) {
      _state = ChatConnectionState.error;
      _lastError = '连接主终端服务失败：${_errorText(error)}';
      _notify();
      unawaited(_loadOfflineCache());
      _scheduleReconnect();
    }
  }

  @override
  Future<void> disconnect() async {
    _manualDisconnect = true;
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    final subscription = _eventSubscription;
    _eventSubscription = null;
    if (subscription != null) {
      try {
        await subscription.cancel();
      } on Object {
        // 连接已断开时忽略。
      }
    }
    if (_disposed) {
      return;
    }
    _state = ChatConnectionState.disconnected;
    _cacheSaveTimer?.cancel();
    _cacheSaveTimer = null;
    final persist = _cachePersistFuture;
    if (persist != null) {
      try {
        await persist;
      } on Object {
        // 断开时等待缓存收尾，失败不影响断开。
      }
    }
    final cleanup = _cacheCleanupFuture;
    if (cleanup != null) {
      try {
        await cleanup;
      } on Object {
        // 清理失败不影响断开。
      }
    }
    if (_disposed) {
      return;
    }
    _notify();
  }

  @override
  void dispose() {
    if (_disposed) {
      return;
    }
    _disposed = true;
    _manualDisconnect = true;
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    _cacheSaveTimer?.cancel();
    _cacheSaveTimer = null;
    final listener = _llmListener;
    if (listener != null) {
      _config.llmAgentConfigs.removeListener(listener);
      _llmListener = null;
    }
    unawaited(_eventSubscription?.cancel());
    _eventSubscription = null;
    _client.close();
    super.dispose();
  }

  void _scheduleReconnect() {
    if (_disposed || _manualDisconnect || _reconnectTimer != null) {
      return;
    }
    _reconnectTimer = Timer(const Duration(seconds: 2), () {
      _reconnectTimer = null;
      if (_disposed || _manualDisconnect || isConnected) {
        return;
      }
      unawaited(connect());
    });
  }

  void _onEventError(Object error, StackTrace stackTrace) {
    if (_disposed || _manualDisconnect) {
      return;
    }
    _state = ChatConnectionState.error;
    _lastError = '主终端服务连接异常：${_errorText(error)}';
    _notify();
    unawaited(_loadOfflineCache());
    _scheduleReconnect();
  }

  void _onEventClosed() {
    if (_disposed || _manualDisconnect) {
      return;
    }
    _eventSubscription = null;
    if (_state != ChatConnectionState.error) {
      _state = ChatConnectionState.error;
      _lastError = '与主终端服务的连接已断开';
    }
    _notify();
    unawaited(_loadOfflineCache());
    _scheduleReconnect();
  }

  void _onEvent(Map<String, dynamic> event) {
    if (_disposed) {
      return;
    }
    switch (event['type']) {
      case 'stream.ready':
        _handleReady();
      case 'message.created':
      case 'message.updated':
        final raw = event['message'];
        if (raw is Map) {
          final map = Map<String, dynamic>.from(raw);
          final message = ChatMessage.tryParse(map);
          if (message != null) {
            _cacheUpsertMessageRaw(map);
            _upsertMessage(message);
            _scheduleCacheSave();
          }
        }
      case 'topic.created':
        _handleTopicEvent(event, created: true);
      case 'topic.updated':
        _handleTopicEvent(event);
      case 'bots.updated':
        _handleBotsUpdated(event['bots']);
      case 'confirm.requested':
        _handleConfirmEvent(event['confirmation'], resolved: false);
      case 'confirm.resolved':
        _handleConfirmEvent(event['confirmation'], resolved: true);
      case 'devices.updated':
        unawaited(_refreshDevices());
      case 'peers.updated':
        unawaited(refreshHubPeers(includeRevoked: _hubPeersIncludeRevoked));
      case 'satellites.updated':
        unawaited(
          refreshHubSatellites(includeRevoked: _hubSatellitesIncludeRevoked),
        );
      case 'link.changed':
        unawaited(refreshHubPeers(includeRevoked: _hubPeersIncludeRevoked));
      case 'task.created':
      case 'task.updated':
        _handleTaskEvent(event['task']);
      case 'task.result':
        _handleTaskResultEvent(event);
      default:
        break;
    }
  }

  void _handleReady() {
    if (_disposed) {
      return;
    }
    _state = ChatConnectionState.connected;
    _lastError = null;
    _manualDisconnect = false;
    _usingReadOnlyCache = false;
    _cacheUpdatedAtMs = null;
    _notify();
    unawaited(_loadInitial());
  }

  Future<void> _loadInitial() async {
    try {
      await _refreshStatus();
    } on Object catch (error, stackTrace) {
      AppLogger.instance.warn(
        'Hub',
        '读取主终端状态失败',
        error: error,
        stackTrace: stackTrace,
      );
    }
    await Future.wait<void>(<Future<void>>[
      _refreshHistory(),
      _refreshTopics(),
      _refreshBots(),
      _refreshDevices(),
      refreshHubPeers(includeRevoked: _hubPeersIncludeRevoked),
      refreshHubSatellites(includeRevoked: _hubSatellitesIncludeRevoked),
      _refreshPendingConfirmations(),
    ]);
    await _persistCache(force: true);
    try {
      final configs = await _config.readLlmAgentConfigs();
      await _pushLlmConfigs(configs);
      _startLlmSync();
    } on Object catch (error, stackTrace) {
      AppLogger.instance.warn(
        'Hub',
        '推送模型配置到主终端失败',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }

  /// 最近一次 `hub.status` 快照（含 `hubId` / `hubKey` / `hubKeyId` 等）。
  Map<String, dynamic>? get hubStatus => _lastHubStatus;

  /// 主终端 Hub 身份与公钥（配对时供对端 pin；未连接时为空串）。
  @override
  String get hubId => '${_lastHubStatus?['hubId'] ?? ''}';
  @override
  String get hubPublicKey => '${_lastHubStatus?['hubKey'] ?? ''}';
  @override
  String get hubKeyId => '${_lastHubStatus?['hubKeyId'] ?? ''}';

  @override
  List<Map<String, dynamic>> get hubPeers =>
      List<Map<String, dynamic>>.unmodifiable(_hubPeers);

  @override
  bool get hubPeersLoaded => _hubPeersLoaded;

  @override
  bool get hubPeersLoading => _hubPeersLoading;

  @override
  String? get hubPeersError => _hubPeersError;

  @override
  String? get hubPeerActionError => _hubPeerActionError;

  @override
  void clearHubPeerActionError() {
    if (_hubPeerActionError == null) {
      return;
    }
    _hubPeerActionError = null;
    _notify();
  }

  /// 列出已配对终端 pin（`hub.peers.list`）；未连接返回空列表。
  Future<List<Map<String, dynamic>>> listHubPeers({
    bool includeRevoked = false,
  }) async {
    if (!isConnected) {
      return const <Map<String, dynamic>>[];
    }
    try {
      final result = await _invoke('hub.peers.list', <String, dynamic>{
        'includeRevoked': includeRevoked,
      });
      return _parseHubPeersList(result['peers']);
    } on Object catch (error, stackTrace) {
      AppLogger.instance.warn(
        'Hub',
        '读取配对终端失败',
        error: error,
        stackTrace: stackTrace,
      );
      return const <Map<String, dynamic>>[];
    }
  }

  /// 刷新配对终端列表并合并在线链路状态（`hub.peers.list` + `hub.link.status`）。
  ///
  /// 结果写入 [hubPeers]，同时维护 loading / error 状态并通过 `notifyListeners`
  /// 通知 UI；错误不清空已有列表，便于保留旧内容并给出错误条。
  @override
  Future<void> refreshHubPeers({bool includeRevoked = false}) async {
    if (_disposed) {
      return;
    }
    _hubPeersIncludeRevoked = includeRevoked;
    final revision = ++_hubPeersRevision;
    if (!isConnected) {
      _hubPeersLoading = false;
      _hubPeersError = _hubPeersLoaded ? null : '未连接到主终端服务';
      _notify();
      return;
    }
    _hubPeersLoading = true;
    _hubPeersError = null;
    _notify();
    try {
      final peersResult = await _invoke('hub.peers.list', <String, dynamic>{
        'includeRevoked': includeRevoked,
      });
      final linksResult = await _invoke('hub.link.status');
      if (_disposed || revision != _hubPeersRevision) {
        return;
      }
      final linksById = <String, Map<String, dynamic>>{};
      final rawLinks = linksResult['peers'];
      if (rawLinks is List) {
        for (final item in rawLinks) {
          if (item is! Map) {
            continue;
          }
          final link = Map<String, dynamic>.from(item);
          final id = '${link['peerId'] ?? ''}'.trim();
          if (id.isNotEmpty) {
            linksById[id] = link;
          }
        }
      }
      final peers = _parseHubPeersList(peersResult['peers']);
      final merged = <Map<String, dynamic>>[];
      for (final peer in peers) {
        final id = '${peer['peerId'] ?? ''}'.trim();
        final link = linksById[id];
        final revoked = peer['revoked'] == true;
        final transportsRaw = link?['transports'];
        final transports = <String>[
          if (transportsRaw is List)
            for (final item in transportsRaw)
              if (item is String && item.trim().isNotEmpty) item.trim(),
        ];
        merged.add(<String, dynamic>{
          ...peer,
          'online': !revoked && link?['online'] == true,
          'transports': transports,
          if (link?['lastSeenAt'] != null)
            'lastLinkSeenAt': link!['lastSeenAt'],
        });
      }
      _hubPeers = merged;
      _hubPeersLoaded = true;
      _hubPeersError = null;
    } on Object catch (error, stackTrace) {
      if (_disposed || revision != _hubPeersRevision) {
        return;
      }
      AppLogger.instance.warn(
        'Hub',
        '加载配对终端失败',
        error: error,
        stackTrace: stackTrace,
      );
      _hubPeersError = _errorText(error);
    } finally {
      if (!_disposed && revision == _hubPeersRevision) {
        _hubPeersLoading = false;
        _notify();
      }
    }
  }

  List<Map<String, dynamic>> _parseHubPeersList(Object? raw) {
    if (raw is! List) {
      return const <Map<String, dynamic>>[];
    }
    return <Map<String, dynamic>>[
      for (final item in raw)
        if (item is Map) Map<String, dynamic>.from(item),
    ];
  }

  /// 写入已配对终端 pin（`hub.peers.pair`）。
  @override
  Future<Map<String, dynamic>?> pairHubPeer({
    required String peerId,
    required String kind,
    required String publicKey,
    String keyId = '',
    String name = '',
    String platform = '',
    Map<String, dynamic>? profile,
  }) async {
    if (!isConnected) {
      _setHubPeerActionError('未连接到主终端服务');
      return null;
    }
    final target = peerId.trim();
    final peerKind = kind.trim();
    final key = publicKey.trim();
    if (target.isEmpty || peerKind.isEmpty || key.isEmpty) {
      _setHubPeerActionError('配对需要 peerId / kind / publicKey');
      return null;
    }
    _hubPeerActionError = null;
    try {
      final result = await _invoke('hub.peers.pair', <String, dynamic>{
        'peerId': target,
        'kind': peerKind,
        'publicKey': key,
        if (keyId.trim().isNotEmpty) 'keyId': keyId.trim(),
        if (name.trim().isNotEmpty) 'name': name.trim(),
        if (platform.trim().isNotEmpty) 'platform': platform.trim(),
        'profile': ?profile,
      });
      final raw = result['peer'];
      final peer = raw is Map ? Map<String, dynamic>.from(raw) : null;
      if (peer == null) {
        _setHubPeerActionError('主终端没有返回配对结果');
        return null;
      }
      await refreshHubPeers(includeRevoked: _hubPeersIncludeRevoked);
      return peer;
    } on Object catch (error, stackTrace) {
      AppLogger.instance.warn(
        'Hub',
        '写入配对终端失败',
        error: error,
        stackTrace: stackTrace,
      );
      _setHubPeerActionError(_errorText(error));
      onBotError?.call(_errorText(error));
      return null;
    }
  }

  /// 撤销已配对终端 pin 并断开链路（`hub.peers.revoke`）。
  @override
  Future<bool> revokeHubPeer(String peerId) async {
    final target = peerId.trim();
    if (!isConnected || target.isEmpty) {
      _setHubPeerActionError(isConnected ? '缺少 peerId' : '未连接到主终端服务');
      return false;
    }
    _hubPeerActionError = null;
    try {
      final result = await _invoke('hub.peers.revoke', <String, dynamic>{
        'peerId': target,
      });
      final revoked = result['revoked'] == true;
      if (!revoked) {
        _setHubPeerActionError('没有可撤销的配对记录：$target');
        return false;
      }
      await refreshHubPeers(includeRevoked: _hubPeersIncludeRevoked);
      return true;
    } on Object catch (error, stackTrace) {
      AppLogger.instance.warn(
        'Hub',
        '撤销配对终端失败',
        error: error,
        stackTrace: stackTrace,
      );
      _setHubPeerActionError(_errorText(error));
      onBotError?.call(_errorText(error));
      return false;
    }
  }

  /// 删除已配对终端 pin（`hub.peers.remove`）。
  @override
  Future<bool> removeHubPeer(String peerId) async {
    final target = peerId.trim();
    if (!isConnected || target.isEmpty) {
      _setHubPeerActionError(isConnected ? '缺少 peerId' : '未连接到主终端服务');
      return false;
    }
    _hubPeerActionError = null;
    try {
      final result = await _invoke('hub.peers.remove', <String, dynamic>{
        'peerId': target,
      });
      final removed = result['removed'] == true;
      if (!removed) {
        _setHubPeerActionError('没有可移除的配对记录：$target');
        return false;
      }
      await refreshHubPeers(includeRevoked: _hubPeersIncludeRevoked);
      return true;
    } on Object catch (error, stackTrace) {
      AppLogger.instance.warn(
        'Hub',
        '删除配对终端失败',
        error: error,
        stackTrace: stackTrace,
      );
      _setHubPeerActionError(_errorText(error));
      onBotError?.call(_errorText(error));
      return false;
    }
  }

  void _setHubPeerActionError(String message) {
    _hubPeerActionError = message;
    _notify();
  }

  // ---- 分身列表与操作（hub.satellites.*） ----

  @override
  List<Map<String, dynamic>> get hubSatellites =>
      List<Map<String, dynamic>>.unmodifiable(_hubSatellites);

  @override
  bool get hubSatellitesLoaded => _hubSatellitesLoaded;

  @override
  bool get hubSatellitesLoading => _hubSatellitesLoading;

  @override
  String? get hubSatellitesError => _hubSatellitesError;

  @override
  String? get hubSatelliteActionError => _hubSatelliteActionError;

  @override
  void clearHubSatelliteActionError() {
    if (_hubSatelliteActionError == null) {
      return;
    }
    _hubSatelliteActionError = null;
    _notify();
  }

  void _setHubSatelliteActionError(String message) {
    _hubSatelliteActionError = message;
    _notify();
  }

  /// 刷新分身列表（`hub.satellites.list`）；失败保留旧列表并写入错误。
  @override
  Future<void> refreshHubSatellites({bool includeRevoked = false}) async {
    if (_disposed) {
      return;
    }
    _hubSatellitesIncludeRevoked = includeRevoked;
    final revision = ++_hubSatellitesRevision;
    if (!isConnected) {
      _hubSatellitesLoading = false;
      _hubSatellitesError = _hubSatellitesLoaded ? null : '未连接到主终端服务';
      _notify();
      return;
    }
    _hubSatellitesLoading = true;
    _hubSatellitesError = null;
    _notify();
    try {
      final result = await _invoke('hub.satellites.list', <String, dynamic>{
        'includeRevoked': includeRevoked,
      });
      if (_disposed || revision != _hubSatellitesRevision) {
        return;
      }
      final raw = result['satellites'];
      final rows = <Map<String, dynamic>>[];
      if (raw is List) {
        for (final item in raw) {
          if (item is Map) {
            rows.add(Map<String, dynamic>.from(item));
          }
        }
      }
      _hubSatellites = rows;
      _hubSatellitesLoaded = true;
      _hubSatellitesError = null;
    } on Object catch (error, stackTrace) {
      if (_disposed || revision != _hubSatellitesRevision) {
        return;
      }
      AppLogger.instance.warn(
        'Hub',
        '加载分身列表失败',
        error: error,
        stackTrace: stackTrace,
      );
      _hubSatellitesError = _errorText(error);
    } finally {
      if (!_disposed && revision == _hubSatellitesRevision) {
        _hubSatellitesLoading = false;
        _notify();
      }
    }
  }

  @override
  Future<Map<String, dynamic>?> createHubSatellite({
    required String label,
    required String platform,
    String arch = '',
    String approvalMode = 'confirm',
    bool allowWriteAuto = false,
    bool allowMediumAuto = false,
  }) async {
    if (!isConnected) {
      _setHubSatelliteActionError('未连接到主终端服务');
      return null;
    }
    final trimmedLabel = label.trim();
    final trimmedPlatform = platform.trim();
    if (trimmedLabel.isEmpty || trimmedPlatform.isEmpty) {
      _setHubSatelliteActionError('新增分身需要名称与平台');
      return null;
    }
    _hubSatelliteActionError = null;
    try {
      final result = await _invoke('hub.satellites.create', <String, dynamic>{
        'label': trimmedLabel,
        'platform': trimmedPlatform,
        'arch': arch.trim(),
        'approvalMode': approvalMode,
        'allowWriteAuto': allowWriteAuto,
        'allowMediumAuto': allowMediumAuto,
      });
      final raw = result['satellite'];
      if (raw is! Map) {
        _setHubSatelliteActionError('主终端没有返回分身记录');
        return null;
      }
      await refreshHubSatellites(includeRevoked: _hubSatellitesIncludeRevoked);
      return Map<String, dynamic>.from(result);
    } on Object catch (error, stackTrace) {
      AppLogger.instance.warn(
        'Hub',
        '新增分身失败',
        error: error,
        stackTrace: stackTrace,
      );
      _setHubSatelliteActionError(_errorText(error));
      onBotError?.call(_errorText(error));
      return null;
    }
  }

  @override
  Future<Map<String, dynamic>?> rotateHubSatelliteJoinCode(String id) async {
    final target = id.trim();
    if (!isConnected || target.isEmpty) {
      _setHubSatelliteActionError(isConnected ? '缺少分身 id' : '未连接到主终端服务');
      return null;
    }
    _hubSatelliteActionError = null;
    try {
      final result = await _invoke('hub.satellites.rotate', <String, dynamic>{
        'id': target,
      });
      await refreshHubSatellites(includeRevoked: _hubSatellitesIncludeRevoked);
      return Map<String, dynamic>.from(result);
    } on Object catch (error, stackTrace) {
      AppLogger.instance.warn(
        'Hub',
        '轮换分身 join code 失败',
        error: error,
        stackTrace: stackTrace,
      );
      _setHubSatelliteActionError(_errorText(error));
      onBotError?.call(_errorText(error));
      return null;
    }
  }

  @override
  Future<Map<String, dynamic>?> updateHubSatellite({
    required String id,
    String? label,
    String? platform,
    String? arch,
    String? approvalMode,
    bool? allowWriteAuto,
    bool? allowMediumAuto,
  }) async {
    final target = id.trim();
    if (!isConnected || target.isEmpty) {
      _setHubSatelliteActionError(isConnected ? '缺少分身 id' : '未连接到主终端服务');
      return null;
    }
    _hubSatelliteActionError = null;
    try {
      final result = await _invoke('hub.satellites.update', <String, dynamic>{
        'id': target,
        'label': ?label,
        'platform': ?platform,
        'arch': ?arch,
        'approvalMode': ?approvalMode,
        'allowWriteAuto': ?allowWriteAuto,
        'allowMediumAuto': ?allowMediumAuto,
      });
      final raw = result['satellite'];
      await refreshHubSatellites(includeRevoked: _hubSatellitesIncludeRevoked);
      return raw is Map ? Map<String, dynamic>.from(raw) : null;
    } on Object catch (error, stackTrace) {
      AppLogger.instance.warn(
        'Hub',
        '更新分身失败',
        error: error,
        stackTrace: stackTrace,
      );
      _setHubSatelliteActionError(_errorText(error));
      onBotError?.call(_errorText(error));
      return null;
    }
  }

  @override
  Future<bool> revokeHubSatellite(String id) async {
    final target = id.trim();
    if (!isConnected || target.isEmpty) {
      _setHubSatelliteActionError(isConnected ? '缺少分身 id' : '未连接到主终端服务');
      return false;
    }
    _hubSatelliteActionError = null;
    try {
      final result = await _invoke('hub.satellites.revoke', <String, dynamic>{
        'id': target,
      });
      final revoked = result['revoked'] == true;
      if (!revoked) {
        _setHubSatelliteActionError('该分身尚未接入设备，无法撤销信任');
        return false;
      }
      await refreshHubSatellites(includeRevoked: _hubSatellitesIncludeRevoked);
      return true;
    } on Object catch (error, stackTrace) {
      AppLogger.instance.warn(
        'Hub',
        '撤销分身信任失败',
        error: error,
        stackTrace: stackTrace,
      );
      _setHubSatelliteActionError(_errorText(error));
      onBotError?.call(_errorText(error));
      return false;
    }
  }

  @override
  Future<bool> restoreHubSatellite(String id) async {
    final target = id.trim();
    if (!isConnected || target.isEmpty) {
      _setHubSatelliteActionError(isConnected ? '缺少分身 id' : '未连接到主终端服务');
      return false;
    }
    _hubSatelliteActionError = null;
    try {
      final result = await _invoke('hub.satellites.restore', <String, dynamic>{
        'id': target,
      });
      final restored = result['restored'] == true;
      if (!restored) {
        _setHubSatelliteActionError('该分身尚未接入设备，无需恢复');
        return false;
      }
      await refreshHubSatellites(includeRevoked: _hubSatellitesIncludeRevoked);
      return true;
    } on Object catch (error, stackTrace) {
      AppLogger.instance.warn(
        'Hub',
        '恢复分身信任失败',
        error: error,
        stackTrace: stackTrace,
      );
      _setHubSatelliteActionError(_errorText(error));
      onBotError?.call(_errorText(error));
      return false;
    }
  }

  @override
  Future<bool> removeHubSatellite(String id) async {
    final target = id.trim();
    if (!isConnected || target.isEmpty) {
      _setHubSatelliteActionError(isConnected ? '缺少分身 id' : '未连接到主终端服务');
      return false;
    }
    _hubSatelliteActionError = null;
    try {
      final result = await _invoke('hub.satellites.remove', <String, dynamic>{
        'id': target,
      });
      final removed = result['removed'] == true;
      if (!removed) {
        _setHubSatelliteActionError('分身不存在：$target');
        return false;
      }
      await refreshHubSatellites(includeRevoked: _hubSatellitesIncludeRevoked);
      return true;
    } on Object catch (error, stackTrace) {
      AppLogger.instance.warn(
        'Hub',
        '移除分身失败',
        error: error,
        stackTrace: stackTrace,
      );
      _setHubSatelliteActionError(_errorText(error));
      onBotError?.call(_errorText(error));
      return false;
    }
  }

  // ---- 一次性配对码会合（hub.pair.*） ----

  @override
  Map<String, dynamic>? get hubPairCode => _hubPairCode == null
      ? null
      : Map<String, dynamic>.unmodifiable(_hubPairCode!);

  @override
  String? get hubPairError => _hubPairError;

  @override
  bool get hubPairBusy => _hubPairBusy;

  @override
  void clearHubPairError() {
    if (_hubPairError == null) {
      return;
    }
    _hubPairError = null;
    _notify();
  }

  /// 生成一次性配对码（`hub.pair.code`）；失败时写入 [hubPairError]。
  @override
  Future<Map<String, dynamic>?> generateHubPairCode({String? hubName}) async {
    if (_disposed) {
      return null;
    }
    if (!isConnected) {
      _hubPairError = '未连接到主终端服务';
      _notify();
      return null;
    }
    if (_hubPairBusy) {
      return _hubPairCode;
    }
    _hubPairBusy = true;
    _hubPairError = null;
    _notify();
    try {
      final result = await _invoke('hub.pair.code', <String, dynamic>{
        if ((hubName ?? '').trim().isNotEmpty) 'hubName': hubName!.trim(),
      });
      if (_disposed) {
        return null;
      }
      if ('${result['code'] ?? ''}'.trim().isEmpty) {
        _hubPairError = '主终端没有返回配对码';
        return null;
      }
      _hubPairCode = Map<String, dynamic>.from(result);
      _hubPairError = null;
      return _hubPairCode;
    } on Object catch (error, stackTrace) {
      AppLogger.instance.warn(
        'Hub',
        '生成一次性配对码失败',
        error: error,
        stackTrace: stackTrace,
      );
      _hubPairError = _errorText(error);
      return null;
    } finally {
      if (!_disposed) {
        _hubPairBusy = false;
        _notify();
      }
    }
  }

  /// 轮询配对码状态（`hub.pair.status`）；配对完成后自动刷新已配对列表。
  @override
  Future<Map<String, dynamic>?> refreshHubPairStatus() async {
    if (_disposed || !isConnected) {
      return null;
    }
    final code = '${_hubPairCode?['code'] ?? ''}'.trim();
    try {
      final result = await _invoke('hub.pair.status', <String, dynamic>{
        if (code.isNotEmpty) 'code': code,
      });
      if (_disposed) {
        return null;
      }
      _hubPairCode = Map<String, dynamic>.from(result);
      _hubPairError = null;
      final status = '${result['status'] ?? ''}'.trim();
      if (status == 'consumed' || result['peer'] is Map) {
        await refreshHubPeers(includeRevoked: _hubPeersIncludeRevoked);
      }
      if (!_disposed) {
        _notify();
      }
      return _hubPairCode;
    } on Object catch (error, stackTrace) {
      if (_disposed) {
        return null;
      }
      AppLogger.instance.warn(
        'Hub',
        '查询一次性配对码状态失败',
        error: error,
        stackTrace: stackTrace,
      );
      _hubPairError = _errorText(error);
      _notify();
      return null;
    }
  }

  /// 取消/清理当前配对码（`hub.pair.cancel`）。
  @override
  Future<bool> cancelHubPairCode() async {
    if (_disposed) {
      return false;
    }
    if (!isConnected) {
      _hubPairError = '未连接到主终端服务';
      _notify();
      return false;
    }
    _hubPairError = null;
    try {
      final result = await _invoke('hub.pair.cancel');
      if (_disposed) {
        return false;
      }
      _hubPairCode = null;
      _hubPairError = null;
      _notify();
      return result['cancelled'] == true;
    } on Object catch (error, stackTrace) {
      if (_disposed) {
        return false;
      }
      AppLogger.instance.warn(
        'Hub',
        '取消一次性配对码失败',
        error: error,
        stackTrace: stackTrace,
      );
      _hubPairError = _errorText(error);
      _notify();
      return false;
    }
  }

  /// `<数据目录>/network/status.json` 的 `hub` 诊断区块（§10）。
  Map<String, Object?> diagnosticSnapshot() {
    final status = _lastHubStatus;
    final connected = isConnected;
    final peers = status?['peers'];
    final tasks = status?['tasks'];
    final blobs = status?['blobs'];
    final backup = status?['backup'];
    return <String, Object?>{
      'hubId': status?['hubId'] ?? '',
      'alive': connected,
      'pid': status?['pid'] ?? 0,
      'dbPath': status?['dbPath'] ?? '',
      'version': status?['version'] ?? '',
      'peers': connected ? (peers ?? const <Object?>[]) : const <Object?>[],
      'tasks':
          tasks ?? const <String, Object?>{'active': 0, 'pendingApproval': 0},
      'blobs':
          blobs ??
          const <String, Object?>{
            'localCount': 0,
            'localBytes': 0,
            'stagingPending': 0,
          },
      'backup':
          backup ??
          const <String, Object?>{
            'enabled': false,
            'cloudReachable': false,
            'outboxPending': 0,
            'lastAckAt': null,
          },
      if ((_lastError ?? '').isNotEmpty) 'lastError': _lastError,
      if (_launchStatus != null) 'launchStatus': _launchStatus!.name,
    };
  }

  Future<void> _refreshStatus() async {
    final status = await _client.status();
    _lastHubStatus = Map<String, dynamic>.from(status);
    final primary = status['primaryTerminalId'];
    if (primary is String && primary.trim().isNotEmpty) {
      _serverOwnerId = primary.trim();
      _terminalId = _serverOwnerId;
    }
    final epoch = status['epoch'];
    if (epoch is num && epoch > 0) {
      _epoch = epoch.toInt();
    }
    _credentials = _credentials.copyWith(
      terminalId: _terminalId,
      displayName: _displayName,
      avatar: _avatar,
    );
    final nextHubId = hubId.trim();
    if (nextHubId.isNotEmpty) {
      if (_boundHubIdForCache.isNotEmpty && _boundHubIdForCache != nextHubId) {
        _resetCacheDataForHubSwitch();
      }
      _boundHubIdForCache = nextHubId;
      final cleanup = _cacheStore.cleanupExpired();
      _cacheCleanupFuture = cleanup;
      unawaited(
        cleanup.whenComplete(() {
          if (identical(_cacheCleanupFuture, cleanup)) {
            _cacheCleanupFuture = null;
          }
        }),
      );
    }
  }

  Future<void> _refreshHistory() async {
    try {
      final page = await _invoke('chat.history.list', <String, dynamic>{
        'room': kChatDefaultRoom,
        'limit': 50,
      });
      final raw = page['messages'];
      final parsed = <ChatMessage>[];
      final rawMessages = <Map<String, dynamic>>[];
      if (raw is List) {
        for (final item in raw) {
          if (item is Map) {
            final map = Map<String, dynamic>.from(item);
            final message = ChatMessage.tryParse(map);
            if (message != null) {
              parsed.add(message);
              rawMessages.add(map);
            }
          }
        }
      }
      _messages = parsed;
      _rawLobbyMessages
        ..clear()
        ..addAll(rawMessages);
      final latest = page['latestSeq'];
      if (latest is num) {
        _latestSeqValue = latest.toInt();
      }
      _hasMoreOlder = page['hasMore'] == true;
      _notify();
      _scheduleCacheSave();
    } on Object catch (error, stackTrace) {
      AppLogger.instance.warn(
        'Hub',
        '加载聊天历史失败',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }

  Future<void> _refreshTopics() async {
    try {
      final result = await _invoke('chat.topics.list', <String, dynamic>{
        'includeArchived': true,
      });
      _replaceTopics(result['topics']);
    } on Object catch (error, stackTrace) {
      AppLogger.instance.warn(
        'Hub',
        '加载主题列表失败',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }

  void _handleTaskEvent(Object? raw) {
    if (raw is! Map) {
      return;
    }
    final task = Map<String, dynamic>.from(raw);
    final taskId = '${task['id'] ?? ''}'.trim();
    final trigger = '${task['triggerMessageId'] ?? ''}'.trim();
    if (taskId.isEmpty || !trigger.startsWith('dispatch:')) {
      return;
    }
    final clientId = trigger.substring('dispatch:'.length).trim();
    if (clientId.isEmpty) {
      return;
    }
    _taskIdByClientId[clientId] = taskId;
    _clientIdByTaskId[taskId] = clientId;
  }

  void _handleTaskResultEvent(Map<String, dynamic> event) {
    final rawTask = event['task'];
    final task = rawTask is Map
        ? Map<String, dynamic>.from(rawTask)
        : const <String, dynamic>{};
    final taskId = '${task['id'] ?? ''}'.trim();
    final clientId = _clientIdByTaskId[taskId] ?? taskId;
    final botId = '${task['botId'] ?? ''}'.trim();
    final status = '${event['status'] ?? task['status'] ?? ''}'.trim();
    final preview = '${event['preview'] ?? ''}'.trim();
    final error = '${event['error'] ?? task['error'] ?? ''}'.trim();
    onBotTaskResult?.call(clientId, status, preview, error);
    for (final listener
        in List<
          void Function(
            String clientTaskId,
            String serverTaskId,
            String botId,
            String status,
            String preview,
            String error,
          )
        >.of(_botTaskResultListeners)) {
      listener(clientId, taskId, botId, status, preview, error);
    }
  }

  Future<void> _refreshDevices() => refreshHubDevices();

  @override
  List<Map<String, dynamic>> get hubDevices =>
      List<Map<String, dynamic>>.unmodifiable(_hubDevices);

  @override
  bool get hubDevicesLoaded => _hubDevicesLoaded;

  @override
  bool get hubDevicesLoading => _hubDevicesLoading;

  @override
  String? get hubDevicesError => _hubDevicesError;

  @override
  String? get hubDeviceActionError => _hubDeviceActionError;

  @override
  void clearHubDeviceActionError() {
    if (_hubDeviceActionError == null) {
      return;
    }
    _hubDeviceActionError = null;
    _notify();
  }

  /// 刷新设备名册（`hub.devices.list`），同步更新聊天 `devices` / `bots` 投影。
  /// 失败保留旧列表并写入 [hubDevicesError]。
  @override
  Future<void> refreshHubDevices() async {
    if (_disposed) {
      return;
    }
    final revision = ++_hubDevicesRevision;
    if (!isConnected) {
      _hubDevicesLoading = false;
      _hubDevicesError = _hubDevicesLoaded ? null : '未连接到主终端服务';
      _notify();
      return;
    }
    _hubDevicesLoading = true;
    _hubDevicesError = null;
    _notify();
    try {
      final result = await _invoke('hub.devices.list');
      if (_disposed || revision != _hubDevicesRevision) {
        return;
      }
      final raw = result['devices'];
      final entries = <Map<String, dynamic>>[];
      final parsed = <ChatDeviceStatus>[];
      if (raw is List) {
        for (final item in raw) {
          if (item is! Map) {
            continue;
          }
          final map = Map<String, dynamic>.from(item);
          entries.add(map);
          final status = ChatDeviceStatus.tryParse(map);
          if (status != null) {
            parsed.add(status);
          }
        }
      }
      _hubDevices = entries;
      _hubDevicesLoaded = true;
      _hubDevicesError = null;
      _devices = parsed;
      _rawDevices
        ..clear()
        ..addAll(entries);
      _bots = _mergeBotRoster();
      _scheduleCacheSave();
    } on Object catch (error, stackTrace) {
      if (_disposed || revision != _hubDevicesRevision) {
        return;
      }
      AppLogger.instance.warn(
        'Hub',
        '加载设备名册失败',
        error: error,
        stackTrace: stackTrace,
      );
      _hubDevicesError = _errorText(error);
    } finally {
      if (!_disposed && revision == _hubDevicesRevision) {
        _hubDevicesLoading = false;
        _notify();
      }
    }
  }

  @override
  Future<Map<String, dynamic>?> updateHubDevicePolicy({
    required String botId,
    required String approvalMode,
    required bool allowWriteAuto,
    required bool allowMediumAuto,
  }) async {
    final target = botId.trim();
    if (!isConnected || target.isEmpty) {
      _setHubDeviceActionError(isConnected ? '缺少 botId' : '未连接到主终端服务');
      return null;
    }
    Map<String, dynamic>? existing;
    for (final device in _hubDevices) {
      if ('${device['botId'] ?? ''}'.trim() == target) {
        existing = device;
        break;
      }
    }
    if (existing == null) {
      _setHubDeviceActionError('设备不在名册里：$target');
      return null;
    }
    final dialogEnabled = existing['dialogDefaultEngineEnabled'];
    final args = <String, dynamic>{
      'botId': target,
      'terminalId': '${existing['terminalId'] ?? ''}',
      'name': '${existing['name'] ?? ''}',
      'slotId': '${existing['slotId'] ?? ''}',
      'platform': '${existing['platform'] ?? ''}',
      'kind': '${existing['kind'] ?? 'satellite'}',
      'version': '${existing['version'] ?? ''}',
      'capabilities': existing['capabilities'] ?? const <String>[],
      'writeCapabilities': existing['writeCapabilities'] ?? const <String>[],
      'capabilitySpecs': existing['capabilitySpecs'] ?? const <dynamic>[],
      'apps': existing['apps'] ?? const <dynamic>[],
      'approvalMode': approvalMode,
      'allowWriteAuto': allowWriteAuto,
      'allowMediumAuto': allowMediumAuto,
      'runtimePolicy': existing['runtimePolicy'] ?? const <String, dynamic>{},
      'dialogDefaultEngine': dialogEnabled == false ? 'false' : 'true',
      if (existing['lastSeenAt'] is num) 'lastSeenAt': existing['lastSeenAt'],
    };
    _hubDeviceActionError = null;
    try {
      final result = await _invoke('hub.device.upsert', args);
      final rawDevice = result['device'];
      await refreshHubDevices();
      return rawDevice is Map ? Map<String, dynamic>.from(rawDevice) : null;
    } on Object catch (error, stackTrace) {
      AppLogger.instance.warn(
        'Hub',
        '更新设备策略失败',
        error: error,
        stackTrace: stackTrace,
      );
      _setHubDeviceActionError(_errorText(error));
      onBotError?.call(_errorText(error));
      return null;
    }
  }

  @override
  Future<bool> removeHubDevice(String botId) async {
    final target = botId.trim();
    if (!isConnected || target.isEmpty) {
      _setHubDeviceActionError(isConnected ? '缺少 botId' : '未连接到主终端服务');
      return false;
    }
    _hubDeviceActionError = null;
    try {
      final result = await _invoke('hub.device.remove', <String, dynamic>{
        'botId': target,
      });
      final removed = result['removed'] == true;
      if (!removed) {
        _setHubDeviceActionError('设备不在名册里：$target');
        return false;
      }
      await refreshHubDevices();
      return true;
    } on Object catch (error, stackTrace) {
      AppLogger.instance.warn(
        'Hub',
        '移除设备失败',
        error: error,
        stackTrace: stackTrace,
      );
      _setHubDeviceActionError(_errorText(error));
      onBotError?.call(_errorText(error));
      return false;
    }
  }

  void _setHubDeviceActionError(String message) {
    _hubDeviceActionError = message;
    _notify();
  }

  Future<void> _refreshPendingConfirmations() async {
    try {
      final result = await _invoke('task.confirm.pending');
      final raw = result['confirmations'];
      _pendingConfirms = <ChatMessage>[];
      _pendingConfirmMeta.clear();
      if (raw is List) {
        for (final item in raw) {
          if (item is Map) {
            _applyConfirmation(Map<String, dynamic>.from(item));
          }
        }
      }
      _notify();
    } on Object catch (error, stackTrace) {
      AppLogger.instance.warn(
        'Hub',
        '加载待确认卡片失败',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }

  void _handleConfirmEvent(Object? raw, {required bool resolved}) {
    if (raw is! Map) {
      return;
    }
    final confirmation = Map<String, dynamic>.from(raw);
    if (resolved) {
      final confirmId = '${confirmation['confirmId'] ?? ''}'.trim();
      if (confirmId.isEmpty) {
        return;
      }
      _pendingConfirms = <ChatMessage>[
        for (final message in _pendingConfirms)
          if (message.id != confirmId) message,
      ];
      _pendingConfirmMeta.remove(confirmId);
      _notify();
      return;
    }
    _applyConfirmation(confirmation);
    _notify();
  }

  void _applyConfirmation(Map<String, dynamic> confirmation) {
    final confirmId = '${confirmation['confirmId'] ?? ''}'.trim();
    final botId = '${confirmation['botId'] ?? ''}'.trim();
    if (confirmId.isEmpty || botId.isEmpty) {
      return;
    }
    final status = '${confirmation['status'] ?? 'pending'}';
    if (status != 'pending') {
      _pendingConfirms = <ChatMessage>[
        for (final message in _pendingConfirms)
          if (message.id != confirmId) message,
      ];
      _pendingConfirmMeta.remove(confirmId);
      return;
    }
    final actionLabel = '${confirmation['actionLabel'] ?? ''}'.trim();
    final target = '${confirmation['target'] ?? ''}'.trim();
    final requester = '${confirmation['requester'] ?? ''}'.trim();
    final createdAtRaw = confirmation['createdAt'];
    final createdAtMs = createdAtRaw is num
        ? createdAtRaw.toInt()
        : DateTime.now().millisecondsSinceEpoch;
    var botName = '';
    for (final bot in _bots) {
      if (bot.id == botId) {
        botName = bot.name.trim();
        break;
      }
    }
    final message = ChatMessage(
      id: confirmId,
      room: kChatDefaultRoom,
      from: ChatMember(
        id: botId,
        name: botName.isEmpty ? botId : botName,
        isBot: true,
      ),
      kind: ChatMessageKind.confirm,
      text: '$actionLabel：$target',
      createdAt: DateTime.fromMillisecondsSinceEpoch(createdAtMs),
      confirm: ChatBotConfirm(
        status: BotConfirmStatus.pending,
        actionLabel: actionLabel,
        target: target,
        requesterName: requester,
        expiresAt: DateTime.fromMillisecondsSinceEpoch(
          createdAtMs + HubTaskPolicy.confirmTtl.inMilliseconds,
        ),
      ),
    );
    _pendingConfirms = <ChatMessage>[
      for (final existing in _pendingConfirms)
        if (existing.id != confirmId) existing,
      message,
    ];
    _pendingConfirmMeta[confirmId] = <String, dynamic>{
      'botId': botId,
      'taskId': '${confirmation['taskId'] ?? ''}',
    };
  }

  Future<void> _refreshBots() async {
    try {
      final result = await _invoke('chat.bots.list');
      _handleBotsUpdated(result['bots']);
    } on Object catch (error, stackTrace) {
      AppLogger.instance.warn(
        'Hub',
        '加载助手名册失败',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }

  Future<void> _pushLlmConfigs(Map<LlmAgentId, LlmConfig?> configs) async {
    Map<String, dynamic> encode(LlmConfig config) => <String, dynamic>{
      'providerId': config.providerId,
      'baseUrl': config.baseUrl,
      'apiKey': config.apiKey,
      'model': config.model,
      'keyLocked': config.keyLocked,
    };

    final agents = <String, dynamic>{};
    final chat = configs[LlmAgentId.chat];
    if (chat != null) {
      agents['assistant'] = encode(chat);
    }
    final review = configs[LlmAgentId.review];
    if (review != null) {
      agents['review'] = encode(review);
    }
    if (agents.isEmpty) {
      return;
    }
    await _invoke('hub.llm.configure', <String, dynamic>{'agents': agents});
  }

  void _startLlmSync() {
    if (_llmListener != null) {
      return;
    }
    void listener() {
      final snapshot = _config.llmAgentConfigs.value;
      if (snapshot.isEmpty || !isConnected || _disposed) {
        return;
      }
      unawaited(
        _pushLlmConfigs(snapshot).catchError((Object error, StackTrace st) {
          AppLogger.instance.debug('Hub', '同步模型配置失败：$error');
        }),
      );
    }

    _llmListener = listener;
    _config.llmAgentConfigs.addListener(listener);
  }

  // ---- 事件应用 ----

  void _replaceTopics(Object? raw) {
    final parsed = <ChatTopic>[];
    final rawTopics = <Map<String, dynamic>>[];
    if (raw is List) {
      for (final item in raw) {
        if (item is Map) {
          final map = Map<String, dynamic>.from(item);
          final topic = ChatTopic.tryParse(map);
          if (topic != null) {
            parsed.add(topic);
            rawTopics.add(map);
          }
        }
      }
    }
    _topics = parsed;
    _rawTopics
      ..clear()
      ..addAll(rawTopics);
    if (_activeGroupId != null &&
        !_topics.any(
          (topic) => topic.id == _activeGroupId && !topic.isArchived,
        )) {
      _activeGroupId = null;
      _topicMessages = <ChatMessage>[];
      _topicHasMore = false;
    }
    _notify();
    _scheduleCacheSave();
  }

  void _upsertTopic(ChatTopic topic) {
    final index = _topics.indexWhere((item) => item.id == topic.id);
    if (index >= 0) {
      _topics[index] = topic;
    } else {
      _topics = <ChatTopic>[..._topics, topic];
    }
    _topics.sort((a, b) {
      final byActive = b.lastActiveAt.compareTo(a.lastActiveAt);
      if (byActive != 0) {
        return byActive;
      }
      final byCreated = b.createdAt.compareTo(a.createdAt);
      if (byCreated != 0) {
        return byCreated;
      }
      return a.id.compareTo(b.id);
    });
  }

  void _handleTopicEvent(Map<String, dynamic> event, {bool created = false}) {
    final raw = event['topic'];
    if (raw is! Map) {
      return;
    }
    final map = Map<String, dynamic>.from(raw);
    final topic = ChatTopic.tryParse(map);
    if (topic == null) {
      return;
    }
    _upsertTopic(topic);
    _upsertRawTopic(map);
    _scheduleCacheSave();
    if (created) {
      if (!topic.isArchived) {
        selectGroup(topic.id);
        return;
      }
    } else if (_activeGroupId == topic.id && topic.isArchived) {
      selectGroup(null);
      return;
    }
    _notify();
  }

  void _handleBotsUpdated(Object? raw) {
    if (raw is! List) {
      return;
    }
    final parsed = <ChatBotDef>[];
    final rawBots = <Map<String, dynamic>>[];
    for (final item in raw) {
      if (item is Map) {
        final map = Map<String, dynamic>.from(item);
        final bot = ChatBotDef.tryParse(map);
        if (bot != null) {
          parsed.add(bot);
          rawBots.add(map);
        }
      }
    }
    _localBots = parsed;
    _rawBots
      ..clear()
      ..addAll(rawBots);
    _bots = _mergeBotRoster();
    _notify();
    _scheduleCacheSave();
  }

  /// 本地助手名册 + 设备名册投影的远程 bot（供聊天 `@设备` 与名册展示）。
  List<ChatBotDef> _mergeBotRoster() {
    final result = <ChatBotDef>[..._localBots];
    final seen = <String>{for (final bot in result) bot.id};
    for (final device in _devices) {
      final botId = device.botId.trim();
      if (botId.isEmpty || !seen.add(botId)) {
        continue;
      }
      result.add(
        ChatBotDef(
          id: botId,
          name: device.name.trim().isEmpty ? botId : device.name.trim(),
          type: ChatBotType.remote,
          ownerTerminalId: device.terminalId,
          capabilities: device.capabilities,
          writeCapabilities: device.writeCapabilities,
          online: device.online,
          source: 'device',
          deviceKind: device.kind,
          slotId: device.slotId,
          approvalMode: device.approvalMode,
        ),
      );
    }
    return result;
  }

  void _upsertMessage(ChatMessage message) {
    var changed = false;
    final topicId = message.topicId;
    if (topicId == null || topicId.isEmpty) {
      final index = _messages.indexWhere((item) => item.id == message.id);
      if (index >= 0) {
        _messages[index] = message;
      } else {
        _messages = <ChatMessage>[..._messages, message];
      }
      final seq = message.seq;
      if (seq != null && seq > _latestSeqValue) {
        _latestSeqValue = seq;
      }
      changed = true;
    } else if (topicId == _activeGroupId) {
      final index = _topicMessages.indexWhere((item) => item.id == message.id);
      if (index >= 0) {
        _topicMessages[index] = message;
      } else {
        _topicMessages = <ChatMessage>[..._topicMessages, message];
      }
      changed = true;
    }
    if (changed) {
      _notify();
    }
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
    final list = (next.topicId == null || next.topicId!.isEmpty)
        ? _messages
        : _topicMessages;
    final index = list.indexWhere((item) => item.id == next.id);
    if (index >= 0) {
      list[index] = next;
    } else {
      list.add(next);
    }
    _notify();
  }

  String _newMessageId() {
    final stamp = DateTime.now().millisecondsSinceEpoch.toRadixString(36);
    final suffix = List<int>.generate(
      4,
      (_) => _random.nextInt(256),
    ).map((byte) => byte.toRadixString(16).padLeft(2, '0')).join();
    return 'msg_${stamp}_$suffix';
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
    final id = _newMessageId();
    final groupId = (topicId ?? _activeGroupId)?.trim() ?? '';
    final selfMember =
        self ??
        ChatMember(id: _terminalId, name: _displayName, avatar: _avatar);
    final optimistic = ChatMessage(
      id: id,
      room: kChatDefaultRoom,
      from: selfMember,
      kind: ChatMessageKind.text,
      topicId: groupId.isEmpty ? null : groupId,
      text: value,
      attachments: attachments,
      createdAt: DateTime.now(),
      sendState: ChatMessageSendState.sending,
    );
    if (groupId.isEmpty) {
      _messages = <ChatMessage>[..._messages, optimistic];
    } else if (groupId == _activeGroupId) {
      _topicMessages = <ChatMessage>[..._topicMessages, optimistic];
    }
    _notify();
    unawaited(
      _dispatchSend(
        id: id,
        text: value,
        groupId: groupId,
        retry: false,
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
    final target = _findMessage(id);
    if (target == null || !target.failed) {
      return false;
    }
    final groupId = (target.topicId ?? '').trim();
    _replaceMessage(
      target.withSendState(ChatMessageSendState.sending, sendError: null),
    );
    unawaited(
      _dispatchSend(
        id: id,
        text: target.text,
        groupId: groupId,
        retry: true,
        attachments: target.attachments,
      ),
    );
    return true;
  }

  Future<void> _dispatchSend({
    required String id,
    required String text,
    required String groupId,
    required bool retry,
    List<ChatFile> attachments = const <ChatFile>[],
  }) async {
    try {
      final result = await _invoke('chat.message.send', <String, dynamic>{
        'id': id,
        'room': kChatDefaultRoom,
        'topicId': groupId,
        'text': text,
        'senderId': _terminalId,
        'senderName': _displayName,
        'senderAvatar': _avatar,
        if (attachments.isNotEmpty)
          'attachments': <Map<String, dynamic>>[
            for (final attachment in attachments) attachment.toJson(),
          ],
      }, 'send_$id');
      final raw = result['message'];
      if (raw is Map) {
        final map = Map<String, dynamic>.from(raw);
        final message = ChatMessage.tryParse(map);
        if (message != null) {
          _replaceMessage(message);
          _cacheUpsertMessageRaw(map);
          _scheduleCacheSave();
          return;
        }
      }
    } on Object catch (error) {
      final existing = _findMessage(id);
      if (existing != null) {
        _replaceMessage(
          existing.withSendState(
            ChatMessageSendState.failed,
            sendError: _errorText(error),
          ),
        );
      }
    }
  }

  @override
  void markRead(int lastSeq) {
    if (!isConnected || lastSeq <= 0 || lastSeq <= _lastSentReadSeq) {
      return;
    }
    _lastSentReadSeq = lastSeq;
    final topicId = _activeGroupId ?? '';
    unawaited(
      _invoke('chat.read.mark', <String, dynamic>{
        'room': kChatDefaultRoom,
        'topicId': topicId,
        'seq': lastSeq,
      }).catchError((Object error) {
        AppLogger.instance.debug('Hub', '推进已读水位失败：$error');
        return <String, dynamic>{};
      }),
    );
  }

  @override
  void loadOlderGroup() {
    final topicId = _activeGroupId;
    if (topicId != null) {
      loadTopicMessages(topicId, older: true);
      return;
    }
    if (!isConnected || !_hasMoreOlder || _loadingOlder) {
      return;
    }
    final firstSeq = _firstSeq(_messages);
    if (firstSeq == null) {
      return;
    }
    _loadingOlder = true;
    _notify();
    unawaited(() async {
      try {
        final page = await _invoke('chat.history.list', <String, dynamic>{
          'room': kChatDefaultRoom,
          'beforeSeq': firstSeq,
          'limit': 50,
        });
        final older = _parseMessages(page['messages']);
        _messages = _mergeOlder(older, _messages);
        final rawOlder = _rawMessageMaps(page['messages']);
        final mergedRaw = _mergeRawOlder(rawOlder, _rawLobbyMessages);
        _rawLobbyMessages
          ..clear()
          ..addAll(mergedRaw);
        _hasMoreOlder = page['hasMore'] == true;
        _prependRevision++;
        _scheduleCacheSave();
      } on Object catch (error) {
        AppLogger.instance.warn('Hub', '加载更早历史失败：${_errorText(error)}');
      } finally {
        _loadingOlder = false;
        _notify();
      }
    }());
  }

  @override
  void selectGroup(String? topicId) {
    final value = topicId?.trim() ?? '';
    if (value.isEmpty) {
      if (_activeGroupId == null) {
        return;
      }
      _activeGroupId = null;
      _topicMessages = <ChatMessage>[];
      _topicHasMore = false;
      _notify();
      return;
    }
    if (!_topics.any((topic) => topic.id == value && !topic.isArchived)) {
      return;
    }
    _activeGroupId = value;
    _topicMessages = <ChatMessage>[];
    _topicHasMore = false;
    _notify();
    if (!isConnected) {
      _loadCachedTopicMessages(value);
      return;
    }
    loadTopicMessages(value);
  }

  @override
  void recallMessage(String id) {
    if (!isConnected || _recalling.contains(id)) {
      return;
    }
    _recalling.add(id);
    _notify();
    unawaited(() async {
      try {
        final result = await _invoke('chat.message.recall', <String, dynamic>{
          'id': id,
          'byId': _terminalId,
        });
        final raw = result['message'];
        if (raw is Map) {
          final map = Map<String, dynamic>.from(raw);
          final message = ChatMessage.tryParse(map);
          if (message != null) {
            _replaceMessage(message);
            _cacheUpsertMessageRaw(map);
            _scheduleCacheSave();
          }
        }
        onRecallSuccess?.call();
      } on Object catch (error) {
        onRecallError?.call(_errorText(error));
      } finally {
        _recalling.remove(id);
        _notify();
      }
    }());
  }

  @override
  void rename(String name) {
    final value = name.trim();
    if (value.isEmpty) {
      return;
    }
    _displayName = value;
    _credentials = _credentials.copyWith(displayName: value);
    _notify();
  }

  @override
  void setAvatar(String avatar) {
    _avatar = avatar;
    _credentials = _credentials.copyWith(avatar: avatar);
    _notify();
  }

  @override
  void setReadReceipts(bool enabled) {
    _credentials = _credentials.copyWith(readReceiptsEnabled: enabled);
    _notify();
  }

  @override
  void setBotConsent(bool enabled) {
    _credentials = _credentials.copyWith(botConsentAccepted: enabled);
    _notify();
  }

  @override
  void setBotContext(bool enabled) {
    _credentials = _credentials.copyWith(botContextEnabled: enabled);
    _notify();
  }

  @override
  Future<ChatReadStatus?> requestReadStatus(int seq) async => null;

  @override
  void respondInteraction({
    required String taskId,
    required String interactionId,
    required String answer,
  }) {
    if (!isConnected || taskId.isEmpty || interactionId.isEmpty) {
      return;
    }
    unawaited(() async {
      try {
        await _invoke('task.interaction.resolve', <String, dynamic>{
          'taskId': taskId,
          'interactionId': interactionId,
          'answer': answer,
          'resolvedBy': _terminalId,
        });
        await _refreshHistory();
      } on Object catch (error) {
        onBotError?.call(_errorText(error));
      }
    }());
  }

  @override
  void respondBotConfirm({required String confirmId, required bool approved}) {
    if (!isConnected) {
      return;
    }
    final meta = _pendingConfirmMeta[confirmId];
    final botId = '${meta?['botId'] ?? ''}'.trim();
    if (botId.isEmpty) {
      onBotError?.call('确认卡不存在或已处理');
      return;
    }
    unawaited(() async {
      try {
        await _invoke('task.confirm.resolve', <String, dynamic>{
          'botId': botId,
          'confirmId': confirmId,
          'approved': approved,
          'resolvedBy': _terminalId,
        });
        _pendingConfirms = <ChatMessage>[
          for (final message in _pendingConfirms)
            if (message.id != confirmId) message,
        ];
        _pendingConfirmMeta.remove(confirmId);
        _notify();
      } on Object catch (error) {
        onBotError?.call(_errorText(error));
      }
    }());
  }

  @override
  Future<ChatFile?> uploadFile(
    String path, {
    void Function(int sent, int total)? onProgress,
    String? topicId,
    String? transferId,
    bool deferMessage = false,
  }) async {
    if (!isConnected) {
      throw const ChatException('未连接到主终端服务');
    }
    final file = File(path);
    if (!await file.exists()) {
      throw const ChatException('文件不存在');
    }
    final length = await file.length();
    if (length > kChatMaxUploadBytes) {
      throw const ChatException('文件超过 90 MB 上限');
    }
    final transferKey = transferId?.trim() ?? '';
    if (transferKey.isNotEmpty) {
      _activeTransfers.add(transferKey);
      _cancelledTransfers.remove(transferKey);
    }
    try {
      onProgress?.call(0, length);
      final name = p.basename(file.path);
      Map<String, dynamic>? attachment;
      try {
        attachment = await _uploadFileChunked(
          file,
          length: length,
          name: name,
          transferKey: transferKey,
          cancelled: () => _isTransferCancelled(transferKey),
          onProgress: onProgress,
        );
        if (attachment == null) {
          // 旧版 daemon 不支持分块控制命令：退回本机回环 attachment.put。
          final bytes = await file.readAsBytes();
          final result = await _invoke('attachment.put', <String, dynamic>{
            'data': base64Encode(bytes),
            'name': name,
            'source': 'ui:$_terminalId',
          }, transferKey.isEmpty ? null : 'att_up_$transferKey');
          final raw = result['attachment'];
          if (raw is! Map) {
            throw const ChatException('主终端没有返回附件信息');
          }
          attachment = Map<String, dynamic>.from(raw);
        }
      } on HubControlException catch (error) {
        throw ChatException(_errorText(error));
      } on ChatException {
        rethrow;
      } on Object catch (error) {
        throw ChatException(_errorText(error));
      }
      onProgress?.call(length, length);
      final attachmentId = '${attachment['id'] ?? ''}';
      final resolvedName = '${attachment['name'] ?? name}';
      final fileJson = <String, dynamic>{
        'id': attachmentId,
        'name': resolvedName,
        'size': attachment['size'] ?? length,
        'contentType': '${attachment['mime'] ?? ''}',
        'url': 'hub://attachment/$attachmentId',
      };
      final chatFile = ChatFile.tryParse(fileJson);
      if (chatFile == null) {
        throw const ChatException('附件索引格式非法');
      }
      // 远程应用会话附件：只返回元数据，不落独立文件消息；发送时随任务派发。
      if (deferMessage) {
        return chatFile;
      }
      // 文件消息经 Hub 落库并广播（发送方同 id 幂等）。
      final messageId = _newMessageId();
      final groupId = (topicId ?? _activeGroupId)?.trim() ?? '';
      try {
        final sent = await _invoke('chat.message.send', <String, dynamic>{
          'id': messageId,
          'room': kChatDefaultRoom,
          'topicId': groupId,
          'kind': 'file',
          'text': resolvedName,
          'file': fileJson,
          'senderId': _terminalId,
          'senderName': _displayName,
          'senderAvatar': _avatar,
        }, 'send_$messageId');
        final rawMessage = sent['message'];
        if (rawMessage is Map) {
          final map = Map<String, dynamic>.from(rawMessage);
          final parsed = ChatMessage.tryParse(map);
          if (parsed != null) {
            _replaceMessage(parsed);
            _cacheUpsertMessageRaw(map);
            _scheduleCacheSave();
          }
        }
      } on Object catch (error) {
        throw ChatException(_errorText(error));
      }
      return chatFile;
    } finally {
      if (transferKey.isNotEmpty) {
        _activeTransfers.remove(transferKey);
        _cancelledTransfers.remove(transferKey);
      }
    }
  }

  Future<Map<String, dynamic>?> _uploadFileChunked(
    File file, {
    required int length,
    required String name,
    required String transferKey,
    required bool Function() cancelled,
    required void Function(int sent, int total)? onProgress,
  }) async {
    final digest = await crypto.sha256.bind(file.openRead()).first;
    final blobId = digest.toString();
    if (cancelled()) {
      throw const ChatException('已取消上传');
    }
    try {
      await _invoke('attachment.blob.put.begin', <String, dynamic>{
        'blobId': blobId,
        'size': length,
        'chunkSize': kHubBlobChunkSize,
        'name': name,
        'source': 'ui:$_terminalId',
      });
    } on HubControlException catch (error) {
      if (error.code == 'unknown_command') {
        return null;
      }
      throw ChatException(_errorText(error));
    }
    var finished = false;
    try {
      final handle = await file.open(mode: FileMode.read);
      try {
        var sent = 0;
        var index = 0;
        while (sent < length) {
          if (cancelled()) {
            throw const ChatException('已取消上传');
          }
          final toRead = min(kHubBlobChunkSize, length - sent);
          final chunk = await handle.read(toRead);
          if (chunk.isEmpty) {
            break;
          }
          await _invoke('attachment.blob.put.chunk', <String, dynamic>{
            'blobId': blobId,
            'index': index,
            'data': base64Encode(chunk),
          });
          sent += chunk.length;
          index += 1;
          onProgress?.call(sent, length);
        }
      } finally {
        await handle.close();
      }
      if (cancelled()) {
        throw const ChatException('已取消上传');
      }
      final end = await _invoke('attachment.blob.put.end', <String, dynamic>{
        'blobId': blobId,
        'name': name,
        'source': 'ui:$_terminalId',
      }, transferKey.isEmpty ? null : 'att_up_$transferKey');
      finished = true;
      final raw = end['attachment'];
      if (raw is! Map) {
        throw const ChatException('主终端没有返回附件信息');
      }
      return Map<String, dynamic>.from(raw);
    } on Object catch (error) {
      if (!finished) {
        unawaited(_abortChunkedUpload(blobId));
      }
      if (error is ChatException) {
        rethrow;
      }
      throw ChatException(_errorText(error));
    }
  }

  Future<void> _abortChunkedUpload(String blobId) async {
    try {
      await _invoke('attachment.blob.put.abort', <String, dynamic>{
        'blobId': blobId,
      });
    } on Object {
      // 取消/失败后清理尽力而为。
    }
  }

  @override
  Future<void> downloadFile(
    ChatFile file,
    String targetPath, {
    String? transferId,
  }) async {
    if (!isConnected) {
      throw const ChatException('未连接到主终端服务');
    }
    final transferKey = transferId?.trim() ?? '';
    if (transferKey.isNotEmpty) {
      _activeTransfers.add(transferKey);
      _cancelledTransfers.remove(transferKey);
    }
    final target = File(targetPath);
    await target.parent.create(recursive: true);
    final tmp = File(
      p.join(
        target.parent.path,
        '.${p.basename(target.path)}.${DateTime.now().microsecondsSinceEpoch}.tmp',
      ),
    );
    try {
      final chunked = await _downloadFileChunked(
        file,
        tmp,
        cancelled: () => _isTransferCancelled(transferKey),
      );
      if (!chunked) {
        // 旧版 daemon 不支持分块控制命令：退回 attachment.get 整文件读取。
        Map<String, dynamic> result;
        try {
          result = await _invoke('attachment.get', <String, dynamic>{
            'attachmentId': file.id,
          });
        } on HubControlException catch (error) {
          throw ChatException(_errorText(error));
        }
        final raw = result['data'];
        if (raw is! String || raw.isEmpty) {
          throw const ChatException('主终端没有返回附件数据');
        }
        final List<int> bytes;
        try {
          bytes = base64Decode(raw);
        } on FormatException {
          throw const ChatException('附件数据不是合法 base64');
        }
        await tmp.writeAsBytes(bytes, flush: true);
      }
      if (_isTransferCancelled(transferKey)) {
        throw const ChatException('已取消下载');
      }
      if (await target.exists()) {
        await target.delete();
      }
      await tmp.rename(target.path);
    } on HubControlException catch (error) {
      throw ChatException(_errorText(error));
    } on ChatException {
      rethrow;
    } on Object catch (error) {
      throw ChatException(_errorText(error));
    } finally {
      if (await tmp.exists()) {
        try {
          await tmp.delete();
        } on Object {
          // 临时文件清理失败不影响主流程。
        }
      }
      if (transferKey.isNotEmpty) {
        _activeTransfers.remove(transferKey);
        _cancelledTransfers.remove(transferKey);
      }
    }
  }

  /// 返回 true 表示分块下载完成；false 表示旧版 daemon 需退回 `attachment.get`。
  Future<bool> _downloadFileChunked(
    ChatFile file,
    File tmp, {
    required bool Function() cancelled,
  }) async {
    Map<String, dynamic> begin;
    try {
      begin = await _invoke('attachment.blob.get.begin', <String, dynamic>{
        'attachmentId': file.id,
        'chunkSize': kHubBlobChunkSize,
      });
    } on HubControlException catch (error) {
      if (error.code == 'unknown_command') {
        return false;
      }
      throw ChatException(_errorText(error));
    }
    final chunkSize = begin['chunkSize'] is num
        ? (begin['chunkSize'] as num).toInt()
        : kHubBlobChunkSize;
    final total = begin['size'] is num ? (begin['size'] as num).toInt() : 0;
    final sink = tmp.openWrite();
    var failed = false;
    try {
      var index = 0;
      var written = 0;
      while (true) {
        if (cancelled()) {
          throw const ChatException('已取消下载');
        }
        final result = await _invoke(
          'attachment.blob.get.chunk',
          <String, dynamic>{
            'attachmentId': file.id,
            'index': index,
            'chunkSize': chunkSize,
          },
        );
        final raw = result['data'];
        if (raw is! String) {
          throw const ChatException('主终端没有返回附件分块');
        }
        final List<int> bytes;
        try {
          bytes = raw.isEmpty ? const <int>[] : base64Decode(raw);
        } on FormatException {
          throw const ChatException('附件分块不是合法 base64');
        }
        if (bytes.isNotEmpty) {
          sink.add(bytes);
          written += bytes.length;
        }
        index += 1;
        final last = result['last'] == true;
        if (last) {
          break;
        }
        if (total > 0 && written >= total) {
          break;
        }
      }
      await sink.flush();
      await sink.close();
      try {
        await _invoke('attachment.blob.get.ack', <String, dynamic>{
          'attachmentId': file.id,
        });
      } on Object {
        // ack 只作收尾提示，失败不影响已下载字节。
      }
      return true;
    } on HubControlException catch (error) {
      failed = true;
      throw ChatException(_errorText(error));
    } on Object catch (error) {
      failed = true;
      if (error is ChatException) {
        rethrow;
      }
      throw ChatException(_errorText(error));
    } finally {
      if (failed) {
        try {
          await sink.close();
        } on Object {
          // 忽略关闭失败。
        }
      }
    }
  }

  bool _isTransferCancelled(String transferKey) =>
      transferKey.isNotEmpty && _cancelledTransfers.contains(transferKey);

  @override
  bool cancelTransfer(String transferId) {
    final id = transferId.trim();
    if (id.isEmpty || !_activeTransfers.contains(id)) {
      return false;
    }
    _cancelledTransfers.add(id);
    return true;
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
    if (!isConnected) {
      return null;
    }
    ChatDeviceStatus? target;
    for (final device in _devices) {
      if (device.botId == botId) {
        target = device;
        break;
      }
    }
    if (target == null) {
      onBotError?.call('目标设备不在名册里：$botId');
      return null;
    }
    final preview = target;
    final clientTaskId = (taskId != null && taskId.trim().isNotEmpty)
        ? taskId.trim()
        : 'ui_task_${DateTime.now().microsecondsSinceEpoch}';
    final requestArgs = args == null
        ? const <String, dynamic>{}
        : Map<String, dynamic>.from(args);
    unawaited(() async {
      try {
        final result = await _invoke('task.submit', <String, dynamic>{
          'botId': preview.botId,
          'botName': preview.name,
          'ownerTerminalId': preview.terminalId,
          'capabilities': preview.capabilities,
          'writeCapabilities': preview.writeCapabilities,
          'approvalMode': preview.approvalMode,
          'allowWriteAuto': preview.allowWriteAuto,
          'allowMediumAuto': preview.allowMediumAuto,
          'actionId': actionId,
          'args': requestArgs,
          'script': script ?? '',
          'instruction': instruction ?? '',
          'requesterId': _terminalId,
          'triggerMessageId': 'dispatch:$clientTaskId',
          'userConfirmed': userConfirmed,
        }, 'submit_$clientTaskId');
        final rawTask = result['task'];
        if (rawTask is Map) {
          _handleTaskEvent(Map<String, dynamic>.from(rawTask));
          final task = Map<String, dynamic>.from(rawTask);
          if (task['status'] == 'failed') {
            final error = '${task['error'] ?? '任务派发失败'}';
            onBotError?.call(error);
            onBotTaskResult?.call(clientTaskId, 'failed', '', error);
            for (final listener
                in List<
                  void Function(
                    String clientTaskId,
                    String serverTaskId,
                    String botId,
                    String status,
                    String preview,
                    String error,
                  )
                >.of(_botTaskResultListeners)) {
              listener(
                clientTaskId,
                '${task['id'] ?? ''}',
                preview.botId,
                'failed',
                '',
                error,
              );
            }
          }
        }
      } on Object catch (error) {
        final message = _errorText(error);
        onBotError?.call(message);
        onBotTaskResult?.call(clientTaskId, 'failed', '', message);
      }
    }());
    return clientTaskId;
  }

  static const List<String> _kAppManageActionIds = <String>[
    'app.install',
    'app.update',
    'app.uninstall',
  ];
  static const int _kAppTaskResultWindowMs = 10 * 60 * 1000;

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
    for (final message in _messages) {
      if (message.from.id != targetBot) {
        continue;
      }
      final body = message.body;
      if (body is! ChatProgressBody ||
          body.appId != targetApp ||
          !_kAppManageActionIds.contains(body.actionId)) {
        continue;
      }
      final at = message.createdAt.millisecondsSinceEpoch;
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
    if (targetBot.isEmpty || !isConnected) {
      return;
    }
    try {
      await _invoke('task.list', <String, dynamic>{
        'botId': targetBot,
        'limit': 20,
      });
      await _refreshHistory();
    } on Object catch (error, stackTrace) {
      AppLogger.instance.warn(
        'Hub',
        '刷新应用管理任务失败',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }

  // ---- 会话（主题） ----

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
    if (!isConnected) {
      onTopicError?.call('主终端服务未运行，当前为只读缓存');
      return;
    }
    unawaited(() async {
      try {
        final result = await _invoke('chat.topic.create', <String, dynamic>{
          'name': name,
          'room': kChatDefaultRoom,
          'kind': kind,
          'appId': appId,
          'actionId': actionId,
          'projectId': projectId,
          'scopeType': scopeType,
          'scopeId': scopeId,
          'participants': participants,
          'invokeArgs': invokeArgs,
          'createdBy': _terminalId,
        });
        final raw = result['topic'];
        if (raw is Map) {
          final map = Map<String, dynamic>.from(raw);
          final topic = ChatTopic.tryParse(map);
          if (topic != null) {
            _upsertTopic(topic);
            _upsertRawTopic(map);
            _scheduleCacheSave();
            if (!topic.isArchived && _activeGroupId != topic.id) {
              selectGroup(topic.id);
            } else {
              _notify();
            }
          }
        }
      } on Object catch (error) {
        onTopicError?.call(_errorText(error));
      }
    }());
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
    if (!isConnected) {
      onTopicError?.call('主终端服务未运行，当前为只读缓存');
      return;
    }
    unawaited(() async {
      try {
        final args = <String, dynamic>{'topicId': topicId};
        if (appId != null) args['appId'] = appId;
        if (actionId != null) args['actionId'] = actionId;
        if (projectId != null) args['projectId'] = projectId;
        if (scopeType != null) args['scopeType'] = scopeType;
        if (scopeId != null) args['scopeId'] = scopeId;
        if (participants != null) args['participants'] = participants;
        if (invokeArgs != null) args['invokeArgs'] = invokeArgs;
        final result = await _invoke('chat.topic.update', args);
        final raw = result['topic'];
        if (raw is Map) {
          final map = Map<String, dynamic>.from(raw);
          final topic = ChatTopic.tryParse(map);
          if (topic != null) {
            _upsertTopic(topic);
            _upsertRawTopic(map);
            _scheduleCacheSave();
            _notify();
          }
        }
      } on Object catch (error) {
        onTopicError?.call(_errorText(error));
      }
    }());
  }

  @override
  void archiveTopic(String topicId) {
    if (!isConnected) {
      onTopicError?.call('主终端服务未运行，当前为只读缓存');
      return;
    }
    unawaited(() async {
      try {
        final result = await _invoke('chat.topic.archive', <String, dynamic>{
          'topicId': topicId,
        });
        final raw = result['topic'];
        if (raw is Map) {
          final map = Map<String, dynamic>.from(raw);
          final topic = ChatTopic.tryParse(map);
          if (topic != null) {
            _upsertTopic(topic);
            _upsertRawTopic(map);
            _scheduleCacheSave();
            if (_activeGroupId == topic.id && topic.isArchived) {
              selectGroup(null);
            } else {
              _notify();
            }
          }
        }
      } on Object catch (error) {
        onTopicError?.call(_errorText(error));
      }
    }());
  }

  @override
  void renameTopic(String topicId, String name, {bool byUser = false}) {
    if (!isConnected) {
      onTopicError?.call('主终端服务未运行，当前为只读缓存');
      return;
    }
    unawaited(() async {
      try {
        final result = await _invoke('chat.topic.rename', <String, dynamic>{
          'topicId': topicId,
          'name': name,
          'byId': _terminalId,
        });
        final raw = result['topic'];
        if (raw is Map) {
          final map = Map<String, dynamic>.from(raw);
          final topic = ChatTopic.tryParse(map);
          if (topic != null) {
            _upsertTopic(topic);
            _upsertRawTopic(map);
            _scheduleCacheSave();
            _notify();
          }
        }
      } on Object catch (error) {
        onTopicError?.call(_errorText(error));
      }
    }());
  }

  @override
  void requestTopics({bool includeArchived = true}) {
    if (!isConnected) {
      return;
    }
    unawaited(() async {
      try {
        final result = await _invoke('chat.topics.list', <String, dynamic>{
          'includeArchived': includeArchived,
        });
        _replaceTopics(result['topics']);
      } on Object catch (error) {
        onTopicError?.call(_errorText(error));
      }
    }());
  }

  @override
  void loadTopicMessages(String topicId, {bool older = false}) {
    if (!isConnected) {
      if (!older) {
        _loadCachedTopicMessages(topicId);
      }
      return;
    }
    final active = _activeGroupId;
    if (older) {
      if (_topicLoadingOlder || !_topicHasMore) {
        return;
      }
      final firstSeq = _firstSeq(_topicMessages);
      if (firstSeq == null) {
        return;
      }
      _topicLoadingOlder = true;
      _notify();
      unawaited(() async {
        try {
          final page = await _invoke('chat.history.list', <String, dynamic>{
            'topicId': topicId,
            'beforeSeq': firstSeq,
            'limit': 50,
          });
          if (_activeGroupId != active) {
            return;
          }
          final olderMessages = _parseMessages(page['messages']);
          _topicMessages = _mergeOlder(olderMessages, _topicMessages);
          final rawOlder = _rawMessageMaps(page['messages']);
          final existingRaw =
              _rawTopicMessages[topicId] ?? <Map<String, dynamic>>[];
          _rawTopicMessages[topicId] = _mergeRawOlder(rawOlder, existingRaw);
          _topicHasMore = page['hasMore'] == true;
          _prependRevision++;
          _scheduleCacheSave();
        } on Object catch (error) {
          AppLogger.instance.warn('Hub', '加载更早主题消息失败：${_errorText(error)}');
        } finally {
          _topicLoadingOlder = false;
          _notify();
        }
      }());
      return;
    }
    if (_topicLoadingOlder) {
      return;
    }
    _topicLoadingOlder = true;
    _notify();
    unawaited(() async {
      try {
        final page = await _invoke('chat.history.list', <String, dynamic>{
          'topicId': topicId,
          'limit': 50,
        });
        if (_activeGroupId != active) {
          return;
        }
        _topicMessages = _parseMessages(page['messages']);
        final rawMessages = _rawMessageMaps(page['messages']);
        if (rawMessages.isEmpty) {
          _rawTopicMessages.remove(topicId);
        } else {
          _rawTopicMessages[topicId] = rawMessages;
        }
        _topicHasMore = page['hasMore'] == true;
        _scheduleCacheSave();
      } on Object catch (error) {
        AppLogger.instance.warn('Hub', '加载主题消息失败：${_errorText(error)}');
      } finally {
        _topicLoadingOlder = false;
        _notify();
      }
    }());
  }

  @override
  void createTopicHandoff({
    required String topicId,
    required String toTerminalId,
    String? summary,
    String? fromTaskId,
  }) {}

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

  Future<void> _loadOfflineCache() async {
    if (_disposed ||
        isConnected ||
        _usingReadOnlyCache ||
        _offlineCacheLoadInFlight ||
        !_cacheStore.root.existsSync()) {
      return;
    }
    _offlineCacheLoadInFlight = true;
    try {
      final snapshot = await _cacheStore.loadActive();
      if (_disposed || isConnected) {
        return;
      }
      if (snapshot == null) {
        if (_messages.isNotEmpty || _topics.isNotEmpty) {
          _usingReadOnlyCache = true;
          _notify();
        }
        return;
      }
      _applyCacheSnapshot(snapshot);
    } on Object catch (error, stackTrace) {
      AppLogger.instance.warn(
        'Hub',
        '加载只读缓存失败',
        error: error,
        stackTrace: stackTrace,
      );
    } finally {
      _offlineCacheLoadInFlight = false;
    }
  }

  void _applyCacheSnapshot(HubClientCacheSnapshot snapshot) {
    _boundHubIdForCache = snapshot.hubId;
    _cacheUpdatedAtMs = snapshot.updatedAt;

    _rawLobbyMessages
      ..clear()
      ..addAll(snapshot.lobbyMessages);
    _rawTopicMessages
      ..clear()
      ..addAll(<String, List<Map<String, dynamic>>>{
        for (final entry in snapshot.topicMessages.entries)
          entry.key: List<Map<String, dynamic>>.of(entry.value),
      });
    _rawTopics
      ..clear()
      ..addAll(snapshot.topics);
    _rawBots
      ..clear()
      ..addAll(snapshot.bots);
    _rawDevices
      ..clear()
      ..addAll(snapshot.devices);

    _messages = _parseMessages(snapshot.lobbyMessages);
    final topics = <ChatTopic>[];
    for (final item in snapshot.topics) {
      final topic = ChatTopic.tryParse(item);
      if (topic != null) {
        topics.add(topic);
      }
    }
    _topics = topics;
    final localBots = <ChatBotDef>[];
    for (final item in snapshot.bots) {
      final bot = ChatBotDef.tryParse(item);
      if (bot != null) {
        localBots.add(bot);
      }
    }
    _localBots = localBots;
    final devices = <ChatDeviceStatus>[];
    for (final item in snapshot.devices) {
      final device = ChatDeviceStatus.tryParse(item);
      if (device != null) {
        devices.add(device);
      }
    }
    _devices = devices;
    _hubDevices = List<Map<String, dynamic>>.of(snapshot.devices);
    _hubDevicesLoaded = snapshot.devices.isNotEmpty;
    _hubDevicesLoading = false;
    _hubDevicesError = null;
    _hubPeers = const <Map<String, dynamic>>[];
    _hubPeersLoaded = false;
    _hubPeersError = null;
    _pendingConfirms = <ChatMessage>[];
    _pendingConfirmMeta.clear();

    if (_activeGroupId != null &&
        !_topics.any(
          (topic) => topic.id == _activeGroupId && !topic.isArchived,
        )) {
      _activeGroupId = null;
    }
    _topicMessages = _activeGroupId == null
        ? <ChatMessage>[]
        : _parseMessages(
            _rawTopicMessages[_activeGroupId] ?? const <Map<String, dynamic>>[],
          );
    _hasMoreOlder = false;
    _loadingOlder = false;
    _topicHasMore = false;
    _topicLoadingOlder = false;

    var maxSeq = 0;
    for (final message in _messages) {
      final seq = message.seq;
      if (seq != null && seq > maxSeq) {
        maxSeq = seq;
      }
    }
    for (final list in _rawTopicMessages.values) {
      for (final raw in list) {
        final seq = raw['seq'];
        if (seq is num && seq.toInt() > maxSeq) {
          maxSeq = seq.toInt();
        }
      }
    }
    _latestSeqValue = maxSeq;
    _bots = _mergeBotRoster();
    _usingReadOnlyCache = true;
    _notify();
  }

  void _resetCacheDataForHubSwitch() {
    _rawLobbyMessages.clear();
    _rawTopicMessages.clear();
    _rawTopics.clear();
    _rawBots.clear();
    _rawDevices.clear();
    _messages = <ChatMessage>[];
    _topicMessages = <ChatMessage>[];
    _topics = <ChatTopic>[];
    _bots = <ChatBotDef>[];
    _localBots = <ChatBotDef>[];
    _devices = const <ChatDeviceStatus>[];
    _hubDevices = const <Map<String, dynamic>>[];
    _hubDevicesLoaded = false;
    _hubDevicesError = null;
    _hubPeers = const <Map<String, dynamic>>[];
    _hubPeersLoaded = false;
    _hubPeersError = null;
    _pendingConfirms = <ChatMessage>[];
    _pendingConfirmMeta.clear();
    _activeGroupId = null;
    _topicHasMore = false;
    _topicLoadingOlder = false;
    _hasMoreOlder = false;
    _loadingOlder = false;
    _latestSeqValue = 0;
    _prependRevision++;
    _cacheUpdatedAtMs = null;
    _usingReadOnlyCache = false;
    _notify();
  }

  void _loadCachedTopicMessages(String topicId) {
    if (_activeGroupId != topicId) {
      return;
    }
    _topicMessages = _parseMessages(
      _rawTopicMessages[topicId] ?? const <Map<String, dynamic>>[],
    );
    _topicHasMore = false;
    _topicLoadingOlder = false;
    _notify();
  }

  void _cacheUpsertMessageRaw(Map<String, dynamic> raw) {
    final id = '${raw['id'] ?? ''}'.trim();
    if (id.isEmpty) {
      return;
    }
    final map = Map<String, dynamic>.from(raw);
    final topicValue = map['topicId'];
    final topicId = topicValue is String ? topicValue.trim() : '';
    if (topicId.isEmpty) {
      _upsertRawMessageInList(_rawLobbyMessages, map);
    } else {
      final list = _rawTopicMessages.putIfAbsent(
        topicId,
        () => <Map<String, dynamic>>[],
      );
      _upsertRawMessageInList(list, map);
    }
  }

  static void _upsertRawMessageInList(
    List<Map<String, dynamic>> list,
    Map<String, dynamic> raw,
  ) {
    final id = '${raw['id'] ?? ''}';
    final index = list.indexWhere((item) => '${item['id'] ?? ''}' == id);
    if (index >= 0) {
      list[index] = raw;
    } else {
      list.add(raw);
    }
  }

  void _upsertRawTopic(Map<String, dynamic> raw) {
    final id = '${raw['id'] ?? ''}'.trim();
    if (id.isEmpty) {
      return;
    }
    final index = _rawTopics.indexWhere(
      (item) => '${item['id'] ?? ''}'.trim() == id,
    );
    if (index >= 0) {
      _rawTopics[index] = Map<String, dynamic>.from(raw);
    } else {
      _rawTopics.add(Map<String, dynamic>.from(raw));
    }
  }

  static List<Map<String, dynamic>> _rawMessageMaps(Object? raw) {
    if (raw is! List) {
      return const <Map<String, dynamic>>[];
    }
    final result = <Map<String, dynamic>>[];
    for (final item in raw) {
      if (item is Map) {
        final map = Map<String, dynamic>.from(item);
        if ('${map['id'] ?? ''}'.trim().isNotEmpty) {
          result.add(map);
        }
      }
    }
    return result;
  }

  static List<Map<String, dynamic>> _mergeRawOlder(
    List<Map<String, dynamic>> older,
    List<Map<String, dynamic>> existing,
  ) {
    final seen = <String>{for (final item in existing) '${item['id'] ?? ''}'};
    return <Map<String, dynamic>>[
      for (final item in older)
        if (seen.add('${item['id'] ?? ''}')) item,
      ...existing,
    ];
  }

  void _scheduleCacheSave() {
    if (_disposed || !isConnected || hubId.trim().isEmpty) {
      return;
    }
    _cacheDirty = true;
    _cacheSaveTimer?.cancel();
    _cacheSaveTimer = Timer(const Duration(milliseconds: 250), () {
      _cacheSaveTimer = null;
      unawaited(_persistCache());
    });
  }

  Future<void> _persistCache({bool force = false}) {
    if (_disposed || !isConnected) {
      return Future<void>.value();
    }
    final currentHubId = hubId.trim();
    if (currentHubId.isEmpty) {
      return Future<void>.value();
    }
    _cacheSaveTimer?.cancel();
    _cacheSaveTimer = null;
    if (!force && !_cacheDirty) {
      return Future<void>.value();
    }
    _cacheDirty = false;
    final now = DateTime.now().millisecondsSinceEpoch;
    final snapshot = HubClientCacheSnapshot(
      hubId: currentHubId,
      updatedAt: now,
      lobbyMessages: List<Map<String, dynamic>>.of(_rawLobbyMessages),
      topicMessages: <String, List<Map<String, dynamic>>>{
        for (final entry in _rawTopicMessages.entries)
          entry.key: List<Map<String, dynamic>>.of(entry.value),
      },
      topics: List<Map<String, dynamic>>.of(_rawTopics),
      bots: List<Map<String, dynamic>>.of(_rawBots),
      devices: List<Map<String, dynamic>>.of(_rawDevices),
    );
    final future = _writeCacheSnapshot(snapshot, currentHubId, now);
    _cachePersistFuture = future;
    return future.whenComplete(() {
      if (identical(_cachePersistFuture, future)) {
        _cachePersistFuture = null;
      }
    });
  }

  Future<void> _writeCacheSnapshot(
    HubClientCacheSnapshot snapshot,
    String currentHubId,
    int now,
  ) async {
    try {
      await _cacheStore.save(snapshot);
      _boundHubIdForCache = currentHubId;
      _cacheUpdatedAtMs = now;
    } on Object catch (error, stackTrace) {
      AppLogger.instance.warn(
        'Hub',
        '保存只读缓存失败',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }

  static List<ChatMessage> _parseMessages(Object? raw) {
    final parsed = <ChatMessage>[];
    if (raw is List) {
      for (final item in raw) {
        if (item is Map) {
          final message = ChatMessage.tryParse(Map<String, dynamic>.from(item));
          if (message != null) {
            parsed.add(message);
          }
        }
      }
    }
    return parsed;
  }

  static int? _firstSeq(List<ChatMessage> messages) {
    for (final message in messages) {
      final seq = message.seq;
      if (seq != null) {
        return seq;
      }
    }
    return null;
  }

  static List<ChatMessage> _mergeOlder(
    List<ChatMessage> older,
    List<ChatMessage> existing,
  ) {
    final seen = <String>{for (final message in existing) message.id};
    final merged = <ChatMessage>[
      for (final message in older)
        if (seen.add(message.id)) message,
      ...existing,
    ];
    return merged;
  }
}
