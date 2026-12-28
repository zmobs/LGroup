import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:lgroup_satellite_core/lgroup_satellite_core.dart';
import 'package:path/path.dart' as p;

import '../../core/atomic_file.dart';
import '../../core/app_logger.dart';
import '../../models/chat_models.dart';
import '../../models/terminal_slot.dart';
import 'account_service.dart';
import 'chat_controller.dart';
import 'chat_credentials_store.dart';
import 'inventory_service.dart';
import 'pairing_service.dart';

/// 账号级数据的本地优先缓存（房间目录 / 设备列表 / 应用清单）。
///
/// 原则：
/// - 先读本地快照立即渲染，再按领域 TTL 在后台刷新（stale-while-revalidate）；
/// - 同一领域同一时刻只有一个请求在飞，避免多个页面重复拉同一份数据；
/// - 刷新失败保留旧快照，只记录错误，不把界面清空；
/// - 快照按 `serverUrl + userId` 归属，切账号 / 登出即清空并删盘；
/// - 只缓存普通业务数据，不缓存 access / refresh token。
class AccountDataStore extends ChangeNotifier {
  AccountDataStore({
    required this.dataDirectory,
    required AccountService account,
    InventoryService? inventoryService,
    PairingService? pairingService,
    ArtifactIndexService? artifactService,
    Future<ChatCredentials?> Function()? credentialsLoader,
    this.roomsMaxAge = const Duration(seconds: 60),
    this.devicesMaxAge = const Duration(seconds: 60),
    this.inventoryMaxAge = const Duration(seconds: 30),
    this.slotsMaxAge = const Duration(seconds: 15),
    this.artifactsMaxAge = const Duration(minutes: 5),
    this.creditsMaxAge = const Duration(seconds: 30),
    this.groupPostsMaxAge = const Duration(seconds: 30),
  }) : // ignore: prefer_initializing_formals
       // ignore: prefer_initializing_formals
       _account = account,
       _inventory =
           inventoryService ?? InventoryService(dataDirectory: dataDirectory),
       _pairing = pairingService,
       _artifacts = artifactService,
       _credentialsLoader =
           credentialsLoader ??
           (() => ChatCredentialsStore(dataDirectory).read()) {
    _account.addListener(_handleAccountChanged);
  }

  final Directory dataDirectory;
  final AccountService _account;
  final InventoryService _inventory;
  final PairingService? _pairing;
  final ArtifactIndexService? _artifacts;
  final Future<ChatCredentials?> Function() _credentialsLoader;
  final Duration roomsMaxAge;
  final Duration devicesMaxAge;
  final Duration inventoryMaxAge;
  final Duration slotsMaxAge;
  final Duration artifactsMaxAge;
  final Duration creditsMaxAge;
  final Duration groupPostsMaxAge;

  ChatController? _chat;
  bool _chatConnected = false;
  List<ChatDeviceStatus> _chatDevices = const <ChatDeviceStatus>[];
  List<ChatTopic> _chatTopics = const <ChatTopic>[];
  ChatControlLease _chatControl = ChatControlLease.none;
  String? _chatSnapshot;

  static const String _tag = 'AccountData';

  File get cacheFile =>
      File(p.join(dataDirectory.path, 'account', 'account_data.json'));

  String _accountKey = '';
  bool _cacheLoaded = false;
  int _generation = 0;
  Future<void>? _cacheLoadInFlight;
  Future<void> _writeChain = Future<void>.value();
  bool _disposed = false;

  List<SharedRoomInfo> _rooms = const <SharedRoomInfo>[];
  DateTime? _roomsFetchedAt;
  bool _roomsLoading = false;
  String _roomsError = '';
  Future<List<SharedRoomInfo>>? _roomsInFlight;

  List<AccountDevice> _devices = const <AccountDevice>[];
  TerminalSlotLimits? _terminalLimits;
  DateTime? _devicesFetchedAt;
  bool _devicesLoading = false;
  String _devicesError = '';
  Future<AccountDevices>? _devicesInFlight;

  CloudInventory? _inventoryData;
  DateTime? _inventoryFetchedAt;
  bool _inventoryLoading = false;
  String _inventoryError = '';
  Future<CloudInventory?>? _inventoryInFlight;

  List<TerminalSlot> _slots = const <TerminalSlot>[];
  TerminalSlotLimits? _slotsLimits;
  DateTime? _slotsFetchedAt;
  bool _slotsLoading = false;
  String _slotsError = '';
  Future<List<TerminalSlot>>? _slotsInFlight;

  /// 上一次已写入日志的 SSH 维护状态签名，避免轮询重复刷屏。
  String _sshLogSignature = '';

  List<SatelliteArtifact> _artifactsData = const <SatelliteArtifact>[];
  DateTime? _artifactsFetchedAt;
  bool _artifactsLoading = false;
  String _artifactsError = '';
  bool _artifactsAvailable = true;
  Future<List<SatelliteArtifact>>? _artifactsInFlight;

  CreditSummary _credits = const CreditSummary();
  DateTime? _creditsFetchedAt;
  bool _creditsLoading = false;
  String _creditsError = '';
  Future<CreditSummary>? _creditsInFlight;

  List<GroupPost> _groupPosts = const <GroupPost>[];
  DateTime? _groupPostsFetchedAt;
  bool _groupPostsLoading = false;
  String _groupPostsError = '';
  Future<List<GroupPost>>? _groupPostsInFlight;

  List<SharedRoomInfo> get rooms => _rooms;
  DateTime? get roomsFetchedAt => _roomsFetchedAt;
  bool get roomsLoading => _roomsLoading;
  String get roomsError => _roomsError;

  List<AccountDevice> get devices => _devices;
  TerminalSlotLimits? get terminalLimits => _terminalLimits;
  DateTime? get devicesFetchedAt => _devicesFetchedAt;
  bool get devicesLoaded => _devicesFetchedAt != null;
  bool get devicesLoading => _devicesLoading;
  String get devicesError => _devicesError;

  CloudInventory? get inventory => _inventoryData;
  DateTime? get inventoryFetchedAt => _inventoryFetchedAt;
  bool get inventoryLoading => _inventoryLoading;
  String get inventoryError => _inventoryError;

  List<TerminalSlot> get slots => _slots;
  TerminalSlotLimits? get slotsLimits => _slotsLimits;
  DateTime? get slotsFetchedAt => _slotsFetchedAt;
  bool get slotsLoaded => _slotsFetchedAt != null;
  bool get slotsLoading => _slotsLoading;
  String get slotsError => _slotsError;

  List<SatelliteArtifact> get artifacts => _artifactsData;
  DateTime? get artifactsFetchedAt => _artifactsFetchedAt;
  bool get artifactsLoaded => _artifactsFetchedAt != null;
  bool get artifactsLoading => _artifactsLoading;
  String get artifactsError => _artifactsError;
  bool get artifactsAvailable => _artifactsAvailable;

  CreditSummary get credits => _credits;
  DateTime? get creditsFetchedAt => _creditsFetchedAt;
  bool get creditsLoaded => _creditsFetchedAt != null;
  bool get creditsLoading => _creditsLoading;
  String get creditsError => _creditsError;

  List<GroupPost> get groupPosts => _groupPosts;
  DateTime? get groupPostsFetchedAt => _groupPostsFetchedAt;
  bool get groupPostsLoaded => _groupPostsFetchedAt != null;
  bool get groupPostsLoading => _groupPostsLoading;
  String get groupPostsError => _groupPostsError;

  bool get chatConnected => _chatConnected;
  List<ChatDeviceStatus> get chatDevices => _chatDevices;
  List<ChatTopic> get chatTopics => _chatTopics;
  ChatControlLease get chatControl => _chatControl;

  bool get cacheLoaded => _cacheLoaded;

  /// 确保当前账号的本地快照已从磁盘读取（同一账号只读一次）。
  Future<void> ensureLoaded() async {
    final key = _keyForSession(_account.session);
    if (key != _accountKey) {
      _accountKey = key;
      _cacheLoaded = false;
      _cacheLoadInFlight = null;
      _resetMemory();
    }
    if (_cacheLoaded) {
      return;
    }
    final existing = _cacheLoadInFlight;
    if (existing != null) {
      return existing;
    }
    final future = _loadCache(key);
    _cacheLoadInFlight = future;
    try {
      await future;
    } finally {
      if (identical(_cacheLoadInFlight, future)) {
        _cacheLoadInFlight = null;
      }
    }
  }

  /// 读聊天室目录。[refresh] 会按 [roomsMaxAge] 判断是否真的联网；
  /// [force] 跳过 TTL 强制刷新。
  Future<List<SharedRoomInfo>> loadRooms({
    bool refresh = false,
    bool force = false,
  }) async {
    await ensureLoaded();
    if (!_account.signedIn) {
      return _rooms;
    }
    if (!refresh || (!force && _isFresh(_roomsFetchedAt, roomsMaxAge))) {
      return _rooms;
    }
    final existing = _roomsInFlight;
    if (existing != null) {
      return existing;
    }
    final future = _fetchRooms();
    _roomsInFlight = future;
    try {
      return await future;
    } finally {
      if (identical(_roomsInFlight, future)) {
        _roomsInFlight = null;
      }
    }
  }

  /// 强制刷新聊天室目录（建/加入/归档等写操作之后用）。
  Future<List<SharedRoomInfo>> refreshRooms() =>
      loadRooms(refresh: true, force: true);

  /// 读设备列表。[refresh] 按 [devicesMaxAge] 决定是否联网，[force] 跳过 TTL。
  Future<AccountDevices> loadDevices({
    bool refresh = false,
    bool force = false,
  }) async {
    await ensureLoaded();
    if (!_account.signedIn) {
      return AccountDevices(devices: _devices, limits: _terminalLimits);
    }
    if (!refresh || (!force && _isFresh(_devicesFetchedAt, devicesMaxAge))) {
      return AccountDevices(devices: _devices, limits: _terminalLimits);
    }
    final existing = _devicesInFlight;
    if (existing != null) {
      return existing;
    }
    final future = _fetchDevices();
    _devicesInFlight = future;
    try {
      return await future;
    } finally {
      if (identical(_devicesInFlight, future)) {
        _devicesInFlight = null;
      }
    }
  }

  /// 强制刷新设备列表（吊销 / 轮换 / 手动刷新之后用）。
  Future<AccountDevices> refreshDevices() =>
      loadDevices(refresh: true, force: true);

  /// 读账号应用清单。[refresh] 按 [inventoryMaxAge] 决定是否联网，
  /// [force] 跳过 TTL；[credentials] 可显式传入终端凭据。
  Future<CloudInventory?> loadInventory({
    bool refresh = false,
    bool force = false,
    ChatCredentials? credentials,
  }) async {
    await ensureLoaded();
    if (!_account.signedIn) {
      return _inventoryData;
    }
    if (!refresh ||
        (!force && _isFresh(_inventoryFetchedAt, inventoryMaxAge))) {
      return _inventoryData;
    }
    final existing = _inventoryInFlight;
    if (existing != null) {
      return existing;
    }
    final future = _fetchInventory(credentials);
    _inventoryInFlight = future;
    try {
      return await future;
    } finally {
      if (identical(_inventoryInFlight, future)) {
        _inventoryInFlight = null;
      }
    }
  }

  /// 强制刷新应用清单。
  Future<CloudInventory?> refreshInventory({ChatCredentials? credentials}) =>
      loadInventory(refresh: true, force: true, credentials: credentials);

  /// 读终端名额 + 配额；只看账号会话，未登录不发起请求。
  Future<List<TerminalSlot>> loadSlots({
    bool refresh = false,
    bool force = false,
  }) async {
    await ensureLoaded();
    if (!_account.signedIn) {
      return _slots;
    }
    if (!refresh || (!force && _isFresh(_slotsFetchedAt, slotsMaxAge))) {
      return _slots;
    }
    final existing = _slotsInFlight;
    if (existing != null) {
      return existing;
    }
    final future = _fetchSlots();
    _slotsInFlight = future;
    try {
      return await future;
    } finally {
      if (identical(_slotsInFlight, future)) {
        _slotsInFlight = null;
      }
    }
  }

  Future<List<TerminalSlot>> refreshSlots() =>
      loadSlots(refresh: true, force: true);

  /// 读产物索引；按账号域缓存，未登录不发起请求。
  Future<List<SatelliteArtifact>> loadArtifacts({
    bool refresh = false,
    bool force = false,
  }) async {
    await ensureLoaded();
    if (!_account.signedIn) {
      return _artifactsData;
    }
    if (!refresh ||
        (!force && _isFresh(_artifactsFetchedAt, artifactsMaxAge))) {
      return _artifactsData;
    }
    final existing = _artifactsInFlight;
    if (existing != null) {
      return existing;
    }
    final future = _fetchArtifacts();
    _artifactsInFlight = future;
    try {
      return await future;
    } finally {
      if (identical(_artifactsInFlight, future)) {
        _artifactsInFlight = null;
      }
    }
  }

  Future<List<SatelliteArtifact>> refreshArtifacts() =>
      loadArtifacts(refresh: true, force: true);

  /// 读积分概况；未登录不发起请求。
  Future<CreditSummary> loadCredits({
    bool refresh = false,
    bool force = false,
  }) async {
    await ensureLoaded();
    if (!_account.signedIn) {
      return _credits;
    }
    if (!refresh || (!force && _isFresh(_creditsFetchedAt, creditsMaxAge))) {
      return _credits;
    }
    final existing = _creditsInFlight;
    if (existing != null) {
      return existing;
    }
    final future = _fetchCredits();
    _creditsInFlight = future;
    try {
      return await future;
    } finally {
      if (identical(_creditsInFlight, future)) {
        _creditsInFlight = null;
      }
    }
  }

  Future<CreditSummary> refreshCredits() =>
      loadCredits(refresh: true, force: true);

  /// 读组团信息；未登录不发起请求。
  Future<List<GroupPost>> loadGroupPosts({
    bool refresh = false,
    bool force = false,
  }) async {
    await ensureLoaded();
    if (!_account.signedIn) {
      return _groupPosts;
    }
    if (!refresh ||
        (!force && _isFresh(_groupPostsFetchedAt, groupPostsMaxAge))) {
      return _groupPosts;
    }
    final existing = _groupPostsInFlight;
    if (existing != null) {
      return existing;
    }
    final future = _fetchGroupPosts();
    _groupPostsInFlight = future;
    try {
      return await future;
    } finally {
      if (identical(_groupPostsInFlight, future)) {
        _groupPostsInFlight = null;
      }
    }
  }

  Future<List<GroupPost>> refreshGroupPosts() =>
      loadGroupPosts(refresh: true, force: true);

  /// 挂接聊天连接：把它下发的设备能力快照写入统一读模型。
  void attachChat(ChatController? chat) {
    if (identical(_chat, chat)) {
      return;
    }
    _chat?.removeListener(_handleChatChanged);
    _chat = chat;
    _chat?.addListener(_handleChatChanged);
    _handleChatChanged();
  }

  void _handleChatChanged() {
    if (_disposed) {
      return;
    }
    final chat = _chat;
    final nextConnected = chat?.isConnected ?? false;
    final nextDevices = chat == null
        ? const <ChatDeviceStatus>[]
        : List<ChatDeviceStatus>.unmodifiable(chat.devices);
    final nextTopics = chat == null
        ? const <ChatTopic>[]
        : List<ChatTopic>.unmodifiable(chat.topics);
    final nextControl = chat?.control ?? ChatControlLease.none;
    final snapshot = _chatSnapshotSignature(
      connected: nextConnected,
      devices: nextDevices,
      topics: nextTopics,
      control: nextControl,
    );
    // 聊天室每条消息/输入中/成员变化都会触发 chat 通知；这里只关心设备在线
    // 快照、主题与控制权。内容未变不向上传播，避免整条账号/目录/重连链被噪声驱动。
    if (snapshot == _chatSnapshot) {
      return;
    }
    _chatSnapshot = snapshot;
    _chatConnected = nextConnected;
    _chatDevices = nextDevices;
    _chatTopics = nextTopics;
    _chatControl = nextControl;
    _notify();
  }

  static String _chatSnapshotSignature({
    required bool connected,
    required List<ChatDeviceStatus> devices,
    required List<ChatTopic> topics,
    required ChatControlLease control,
  }) {
    final buffer = StringBuffer()
      ..write(connected ? 1 : 0)
      ..write('|c:')
      ..write(control.holderTerminalId)
      ..write(',')
      ..write(control.holderOnline ? 1 : 0)
      ..write(',')
      ..write(control.epoch)
      ..write(',')
      ..write(control.deviceLabel)
      ..write(',')
      ..write(control.updatedAt?.millisecondsSinceEpoch ?? 0);
    for (final device in devices) {
      buffer
        ..write('\nd:')
        ..write(device.terminalId)
        ..write(',')
        ..write(device.botId)
        ..write(',')
        ..write(device.slotId)
        ..write(',')
        ..write(device.name)
        ..write(',')
        ..write(device.kind.name)
        ..write(',')
        ..write(device.platform)
        ..write(',')
        ..write(device.version)
        ..write(',')
        ..write(device.online ? 1 : 0)
        ..write(',')
        ..write(device.ready ? 1 : 0)
        ..write(',')
        ..write(device.reasons.join(';'))
        ..write(',')
        ..write(device.capabilities.join(';'))
        ..write(',')
        ..write(device.writeCapabilities.join(';'))
        ..write(',')
        ..write(
          device.capabilitySpecs
              .map((spec) => '${spec.id}:${spec.write}')
              .join(';'),
        )
        ..write(',')
        ..write(device.currentTask)
        ..write(',')
        ..write(device.lastSeenAt)
        ..write(',')
        ..write(device.approvalMode)
        ..write(',')
        ..write(device.allowWriteAuto ? 1 : 0)
        ..write(',')
        ..write(device.allowMediumAuto ? 1 : 0)
        ..write(',')
        ..write(device.dialogDefaultEngineEnabled ? 1 : 0)
        ..write(',')
        ..write(device.runtimePolicy.toString())
        ..write(',')
        ..write(
          device.apps
              .map(
                (app) =>
                    '${app.appId}:${app.installed ? 1 : 0}:${app.unsupported ? 1 : 0}',
              )
              .join(';'),
        );
    }
    for (final topic in topics) {
      final run = topic.run;
      buffer
        ..write('\nt:')
        ..write(topic.id)
        ..write(',')
        ..write(topic.name)
        ..write(',')
        ..write(topic.nameSource)
        ..write(',')
        ..write(topic.origin)
        ..write(',')
        ..write(topic.appId)
        ..write(',')
        ..write(topic.kind)
        ..write(',')
        ..write(topic.dialogMode)
        ..write(',')
        ..write(topic.instanceId)
        ..write(',')
        ..write(topic.actionId)
        ..write(',')
        ..write(topic.projectId)
        ..write(',')
        ..write(topic.scopeType)
        ..write(',')
        ..write(topic.scopeId)
        ..write(',')
        ..write(topic.participants.join(';'))
        ..write(',')
        ..write(topic.appSessionId)
        ..write(',')
        ..write(topic.invokeArgs.toString())
        ..write(',')
        ..write(topic.status)
        ..write(',')
        ..write(topic.createdBy)
        ..write(',')
        ..write(topic.createdAt)
        ..write(',')
        ..write(topic.lastActiveAt)
        ..write(',')
        ..write(topic.seedSeq ?? '')
        ..write(',')
        ..write(topic.archivedAt ?? '')
        ..write(',')
        ..write(run?.taskId ?? '')
        ..write(',')
        ..write(run?.state ?? '')
        ..write(',')
        ..write(run?.phase ?? '')
        ..write(',')
        ..write(run?.label ?? '')
        ..write(',')
        ..write(run?.updatedAt ?? 0);
    }
    return buffer.toString();
  }

  /// 清空内存快照与磁盘缓存（退出登录 / 手动清理）。
  Future<void> clear() async {
    _generation++;
    _cacheLoaded = false;
    _cacheLoadInFlight = null;
    _resetMemory();
    _notify();
    try {
      await _writeChain;
    } catch (_) {
      // 忽略已记录的写缓存失败，保证删除不被旧写入覆盖。
    }
    await _deleteCacheFile();
  }

  // ---- 内部 ---------------------------------------------------------------

  static String _keyForSession(AccountSession? session) {
    if (session == null) {
      return '';
    }
    return '${session.serverUrl}|${session.user.id}';
  }

  static bool _isFresh(DateTime? fetchedAt, Duration maxAge) {
    if (fetchedAt == null) {
      return false;
    }
    return DateTime.now().difference(fetchedAt) < maxAge;
  }

  void _handleAccountChanged() {
    if (_disposed) {
      return;
    }
    final key = _keyForSession(_account.session);
    if (key == _accountKey) {
      return;
    }
    _accountKey = key;
    _generation++;
    _cacheLoaded = false;
    _cacheLoadInFlight = null;
    _resetMemory();
    _notify();
    unawaited(_switchAccount(key));
  }

  Future<void> _switchAccount(String key) async {
    try {
      await _writeChain;
    } catch (_) {
      // 写缓存失败已在 _persist 内记录，这里只确保删除顺序不被旧写入覆盖。
    }
    if (key != _accountKey) {
      return;
    }
    await _deleteCacheFile();
    if (key != _accountKey) {
      return;
    }
    if (key.isNotEmpty) {
      await ensureLoaded();
    }
  }

  void _resetMemory() {
    _rooms = const <SharedRoomInfo>[];
    _roomsFetchedAt = null;
    _roomsLoading = false;
    _roomsError = '';
    _roomsInFlight = null;
    _devices = const <AccountDevice>[];
    _terminalLimits = null;
    _devicesFetchedAt = null;
    _devicesLoading = false;
    _devicesError = '';
    _devicesInFlight = null;
    _inventoryData = null;
    _inventoryFetchedAt = null;
    _inventoryLoading = false;
    _inventoryError = '';
    _inventoryInFlight = null;
    _slots = const <TerminalSlot>[];
    _slotsLimits = null;
    _slotsFetchedAt = null;
    _slotsLoading = false;
    _slotsError = '';
    _slotsInFlight = null;
    _sshLogSignature = '';
    _artifactsData = const <SatelliteArtifact>[];
    _artifactsFetchedAt = null;
    _artifactsLoading = false;
    _artifactsError = '';
    _artifactsAvailable = true;
    _artifactsInFlight = null;
    _credits = const CreditSummary();
    _creditsFetchedAt = null;
    _creditsLoading = false;
    _creditsError = '';
    _creditsInFlight = null;
    _groupPosts = const <GroupPost>[];
    _groupPostsFetchedAt = null;
    _groupPostsLoading = false;
    _groupPostsError = '';
    _groupPostsInFlight = null;
    _chatConnected = false;
    _chatDevices = const <ChatDeviceStatus>[];
    _chatTopics = const <ChatTopic>[];
    _chatControl = ChatControlLease.none;
    _chatSnapshot = null;
  }

  Future<void> _loadCache(String key) async {
    final generation = _generation;
    if (key.isEmpty) {
      _cacheLoaded = true;
      _notify();
      return;
    }
    Map<String, dynamic>? map;
    try {
      if (await cacheFile.exists()) {
        final decoded = jsonDecode(await cacheFile.readAsString());
        if (decoded is Map) {
          map = Map<String, dynamic>.from(decoded);
        }
      }
    } catch (error, stackTrace) {
      AppLogger.instance.warn(
        _tag,
        '读取账号数据缓存失败，按空缓存处理',
        error: error,
        stackTrace: stackTrace,
      );
    }
    if (generation != _generation || key != _accountKey) {
      return;
    }
    if (map != null && map['accountKey'] == key) {
      _applyCachedMap(map);
    }
    _cacheLoaded = true;
    _notify();
  }

  void _applyCachedMap(Map<String, dynamic> map) {
    final roomsSection = map['rooms'];
    if (roomsSection is Map) {
      final roomsMap = Map<String, dynamic>.from(roomsSection);
      _roomsFetchedAt = _timeOrNull(roomsMap['fetchedAt']);
      final items = roomsMap['items'];
      if (items is List) {
        final parsed = <SharedRoomInfo>[];
        for (final item in items) {
          final room = SharedRoomInfo.tryParse(item);
          if (room != null) {
            parsed.add(room);
          }
        }
        _rooms = List<SharedRoomInfo>.unmodifiable(parsed);
      }
    }
    final devicesSection = map['devices'];
    if (devicesSection is Map) {
      final devicesMap = Map<String, dynamic>.from(devicesSection);
      _devicesFetchedAt = _timeOrNull(devicesMap['fetchedAt']);
      final items = devicesMap['items'];
      if (items is List) {
        final parsed = <AccountDevice>[];
        for (final item in items) {
          final device = AccountDevice.tryParse(item);
          if (device != null) {
            parsed.add(device);
          }
        }
        _devices = List<AccountDevice>.unmodifiable(parsed);
      }
      _terminalLimits = TerminalSlotLimits.tryParse(devicesMap['limits']);
    }
    final inventorySection = map['inventory'];
    if (inventorySection is Map) {
      final inventoryMap = Map<String, dynamic>.from(inventorySection);
      _inventoryFetchedAt = _timeOrNull(inventoryMap['fetchedAt']);
      final inventory = CloudInventory.tryParse(inventoryMap['data']);
      if (inventory != null) {
        _inventoryData = inventory;
      }
    }
    final slotsSection = map['slots'];
    if (slotsSection is Map) {
      final slotsMap = Map<String, dynamic>.from(slotsSection);
      _slotsFetchedAt = _timeOrNull(slotsMap['fetchedAt']);
      final items = slotsMap['items'];
      if (items is List) {
        final parsed = <TerminalSlot>[];
        for (final item in items) {
          final slot = TerminalSlot.tryParse(item);
          if (slot != null) {
            parsed.add(slot);
          }
        }
        _slots = List<TerminalSlot>.unmodifiable(parsed);
      }
      _slotsLimits = TerminalSlotLimits.tryParse(slotsMap['limits']);
    }
    final artifactsSection = map['artifacts'];
    if (artifactsSection is Map) {
      final artifactsMap = Map<String, dynamic>.from(artifactsSection);
      _artifactsFetchedAt = _timeOrNull(artifactsMap['fetchedAt']);
      _artifactsAvailable = artifactsMap['available'] != false;
      final items = artifactsMap['items'];
      if (items is List) {
        final parsed = <SatelliteArtifact>[];
        for (final item in items) {
          final artifact = _artifactFromJson(item);
          if (artifact != null) {
            parsed.add(artifact);
          }
        }
        _artifactsData = List<SatelliteArtifact>.unmodifiable(parsed);
      }
    }
    final creditsSection = map['credits'];
    if (creditsSection is Map) {
      final creditsMap = Map<String, dynamic>.from(creditsSection);
      _creditsFetchedAt = _timeOrNull(creditsMap['fetchedAt']);
      _credits = CreditSummary.tryParse(creditsMap['data']);
    }
    final groupPostsSection = map['groupPosts'];
    if (groupPostsSection is Map) {
      final postsMap = Map<String, dynamic>.from(groupPostsSection);
      _groupPostsFetchedAt = _timeOrNull(postsMap['fetchedAt']);
      final items = postsMap['items'];
      if (items is List) {
        final parsed = <GroupPost>[];
        for (final item in items) {
          final post = GroupPost.tryParse(item);
          if (post != null) {
            parsed.add(post);
          }
        }
        _groupPosts = List<GroupPost>.unmodifiable(parsed);
      }
    }
  }

  static Map<String, Object?> _artifactToJson(SatelliteArtifact artifact) =>
      <String, Object?>{
        'platform': artifact.platform,
        'arch': artifact.arch,
        'kind': artifact.kind,
        'sha': artifact.sha,
        'file': artifact.file,
        'size': artifact.size,
        'sha256': artifact.sha256,
        'builtAt': artifact.builtAt,
        'runner': artifact.runner,
      };

  static SatelliteArtifact? _artifactFromJson(Object? raw) =>
      SatelliteArtifact.tryParse(raw);

  Future<List<SharedRoomInfo>> _fetchRooms() async {
    final key = _accountKey;
    _roomsLoading = true;
    _roomsError = '';
    _notify();
    try {
      final rooms = await _account.rooms();
      if (key != _accountKey) {
        return _rooms;
      }
      _rooms = List<SharedRoomInfo>.unmodifiable(rooms);
      _roomsFetchedAt = DateTime.now();
      _roomsError = '';
      await _persist();
      return _rooms;
    } on AccountException catch (error) {
      if (key == _accountKey) {
        _roomsError = error.message;
        AppLogger.instance.warn(_tag, '刷新聊天室目录失败：${error.message}');
      }
      return _rooms;
    } catch (error, stackTrace) {
      if (key == _accountKey) {
        _roomsError = '刷新聊天室目录失败';
        AppLogger.instance.warn(
          _tag,
          '刷新聊天室目录失败',
          error: error,
          stackTrace: stackTrace,
        );
      }
      return _rooms;
    } finally {
      if (key == _accountKey) {
        _roomsLoading = false;
        _notify();
      }
    }
  }

  Future<AccountDevices> _fetchDevices() async {
    final key = _accountKey;
    _devicesLoading = true;
    _devicesError = '';
    _notify();
    try {
      final page = await _account.devicesPage();
      if (key != _accountKey) {
        return AccountDevices(devices: _devices, limits: _terminalLimits);
      }
      _devices = List<AccountDevice>.unmodifiable(page.devices);
      _terminalLimits =
          page.limits ??
          TerminalSlotLimits.fallback(
            page.devices.where((device) => device.isSatellite).length,
          );
      _devicesFetchedAt = DateTime.now();
      _devicesError = '';
      await _persist();
      return AccountDevices(devices: _devices, limits: _terminalLimits);
    } on AccountException catch (error) {
      if (key == _accountKey) {
        _devicesError = error.message;
        AppLogger.instance.warn(_tag, '刷新设备列表失败：${error.message}');
      }
      return AccountDevices(devices: _devices, limits: _terminalLimits);
    } catch (error, stackTrace) {
      if (key == _accountKey) {
        _devicesError = '刷新设备列表失败';
        AppLogger.instance.warn(
          _tag,
          '刷新设备列表失败',
          error: error,
          stackTrace: stackTrace,
        );
      }
      return AccountDevices(devices: _devices, limits: _terminalLimits);
    } finally {
      if (key == _accountKey) {
        _devicesLoading = false;
        _notify();
      }
    }
  }

  Future<CloudInventory?> _fetchInventory(ChatCredentials? credentials) async {
    final key = _accountKey;
    _inventoryLoading = true;
    _inventoryError = '';
    _notify();
    try {
      final creds = credentials ?? await _credentialsLoader();
      if (creds == null || key != _accountKey) {
        return _inventoryData;
      }
      final fetched = await _inventory.fetch(creds);
      if (key != _accountKey) {
        return _inventoryData;
      }
      if (fetched == null) {
        if (_inventoryData == null) {
          _inventoryError = '刷新应用清单失败';
        }
        return _inventoryData;
      }
      final fetchedAt = DateTime.now();
      _inventoryData = CloudInventory(
        rev: fetched.rev,
        projects: fetched.projects,
        projectGroups: fetched.projectGroups,
        apps: fetched.apps,
        plugins: fetched.plugins,
        fetchedAt: fetchedAt,
      );
      _inventoryFetchedAt = fetchedAt;
      _inventoryError = '';
      await _persist();
      return _inventoryData;
    } catch (error, stackTrace) {
      if (key == _accountKey) {
        if (_inventoryData == null) {
          _inventoryError = '刷新应用清单失败';
        }
        AppLogger.instance.warn(
          _tag,
          '刷新应用清单失败',
          error: error,
          stackTrace: stackTrace,
        );
      }
      return _inventoryData;
    } finally {
      if (key == _accountKey) {
        _inventoryLoading = false;
        _notify();
      }
    }
  }

  PairingService? _managedPairing;
  ArtifactIndexService? _managedArtifacts;

  PairingService get _pairingClient {
    final injected = _pairing;
    if (injected != null) {
      return injected;
    }
    return _managedPairing ??= PairingService();
  }

  ArtifactIndexService get _artifactClient {
    final injected = _artifacts;
    if (injected != null) {
      return injected;
    }
    return _managedArtifacts ??= ArtifactIndexService();
  }

  Future<List<TerminalSlot>> _fetchSlots() async {
    final key = _accountKey;
    _slotsLoading = true;
    _slotsError = '';
    _notify();
    try {
      final credentials = await _credentialsLoader();
      if (credentials == null || key != _accountKey) {
        if (key == _accountKey) {
          _slotsError = '本机终端凭据未就绪';
        }
        return _slots;
      }
      final page = await _pairingClient.readSlotsPage(
        credentials: credentials,
        room: credentials.room,
      );
      if (key != _accountKey) {
        return _slots;
      }
      _slots = List<TerminalSlot>.unmodifiable(page.slots);
      _slotsLimits = page.limits;
      _slotsFetchedAt = DateTime.now();
      _slotsError = '';
      _logSshStatus();
      await _persist();
      return _slots;
    } on PairingException catch (error) {
      if (key == _accountKey) {
        _slotsError = error.message;
        AppLogger.instance.warn(_tag, '刷新终端名额失败：${error.message}');
      }
      return _slots;
    } catch (error, stackTrace) {
      if (key == _accountKey) {
        _slotsError = '刷新终端名额失败';
        AppLogger.instance.warn(
          _tag,
          '刷新终端名额失败',
          error: error,
          stackTrace: stackTrace,
        );
      }
      return _slots;
    } finally {
      if (key == _accountKey) {
        _slotsLoading = false;
        _notify();
      }
    }
  }

  Future<List<SatelliteArtifact>> _fetchArtifacts() async {
    final key = _accountKey;
    _artifactsLoading = true;
    _artifactsError = '';
    _notify();
    try {
      final credentials = await _credentialsLoader();
      if (credentials == null || key != _accountKey) {
        return _artifactsData;
      }
      final artifacts = await _artifactClient.fetchLatest(
        credentials: credentials,
      );
      if (key != _accountKey) {
        return _artifactsData;
      }
      _artifactsData = List<SatelliteArtifact>.unmodifiable(artifacts);
      _artifactsAvailable = true;
      _artifactsFetchedAt = DateTime.now();
      _artifactsError = '';
      await _persist();
      return _artifactsData;
    } on ArtifactIndexException catch (error) {
      if (key == _accountKey) {
        _artifactsAvailable = false;
        _artifactsError = error.message;
        AppLogger.instance.warn(_tag, '刷新产物索引失败：${error.message}');
      }
      return _artifactsData;
    } catch (error, stackTrace) {
      if (key == _accountKey) {
        _artifactsAvailable = false;
        _artifactsError = '刷新产物索引失败';
        AppLogger.instance.warn(
          _tag,
          '刷新产物索引失败',
          error: error,
          stackTrace: stackTrace,
        );
      }
      return _artifactsData;
    } finally {
      if (key == _accountKey) {
        _artifactsLoading = false;
        _notify();
      }
    }
  }

  /// 名额刷新后记录分身的 SSH 维护通道状态（仅变化时写一条），便于排查开启失败。
  void _logSshStatus() {
    final signature = <String>[
      for (final slot in _slots)
        if (!slot.isPrimary) '${slot.id}|${slot.sshStatus}|${slot.sshNote}',
    ]..sort();
    final joined = signature.join(';');
    if (joined == _sshLogSignature) {
      return;
    }
    _sshLogSignature = joined;
    for (final slot in _slots) {
      if (slot.isPrimary) {
        continue;
      }
      AppLogger.instance.info(
        'SSH',
        '${slot.deviceName}(${slot.id}) ssh=${slot.sshStatus.isEmpty ? 'unknown' : slot.sshStatus} user=${slot.sshUser} port=${slot.sshPort} note=${slot.sshNote}',
      );
    }
  }

  Future<CreditSummary> _fetchCredits() async {
    final key = _accountKey;
    _creditsLoading = true;
    _creditsError = '';
    _notify();
    try {
      final credits = await _account.creditSummary();
      if (key != _accountKey) {
        return _credits;
      }
      _credits = credits;
      _creditsFetchedAt = DateTime.now();
      _creditsError = '';
      await _persist();
      return _credits;
    } on AccountException catch (error) {
      if (key == _accountKey) {
        _creditsError = error.message;
        AppLogger.instance.warn(_tag, '刷新积分概况失败：${error.message}');
      }
      return _credits;
    } catch (error, stackTrace) {
      if (key == _accountKey) {
        _creditsError = '刷新积分概况失败';
        AppLogger.instance.warn(
          _tag,
          '刷新积分概况失败',
          error: error,
          stackTrace: stackTrace,
        );
      }
      return _credits;
    } finally {
      if (key == _accountKey) {
        _creditsLoading = false;
        _notify();
      }
    }
  }

  Future<List<GroupPost>> _fetchGroupPosts() async {
    final key = _accountKey;
    _groupPostsLoading = true;
    _groupPostsError = '';
    _notify();
    try {
      final posts = await _account.groupPosts();
      if (key != _accountKey) {
        return _groupPosts;
      }
      _groupPosts = List<GroupPost>.unmodifiable(posts);
      _groupPostsFetchedAt = DateTime.now();
      _groupPostsError = '';
      await _persist();
      return _groupPosts;
    } on AccountException catch (error) {
      if (key == _accountKey) {
        _groupPostsError = error.message;
        AppLogger.instance.warn(_tag, '刷新组团信息失败：${error.message}');
      }
      return _groupPosts;
    } catch (error, stackTrace) {
      if (key == _accountKey) {
        _groupPostsError = '刷新组团信息失败';
        AppLogger.instance.warn(
          _tag,
          '刷新组团信息失败',
          error: error,
          stackTrace: stackTrace,
        );
      }
      return _groupPosts;
    } finally {
      if (key == _accountKey) {
        _groupPostsLoading = false;
        _notify();
      }
    }
  }

  Future<void> _persist() {
    final key = _accountKey;
    if (key.isEmpty) {
      return Future<void>.value();
    }
    final inventory = _inventoryData;
    final snapshot = <String, Object?>{
      'version': 2,
      'accountKey': key,
      'rooms': <String, Object?>{
        'fetchedAt': _roomsFetchedAt?.millisecondsSinceEpoch,
        'items': <Map<String, Object?>>[
          for (final room in _rooms) room.toJson(),
        ],
      },
      'devices': <String, Object?>{
        'fetchedAt': _devicesFetchedAt?.millisecondsSinceEpoch,
        'items': <Map<String, Object?>>[
          for (final device in _devices) device.toJson(),
        ],
        'limits': _terminalLimits?.toJson(),
      },
      if (inventory != null)
        'inventory': <String, Object?>{
          'fetchedAt': _inventoryFetchedAt?.millisecondsSinceEpoch,
          'data': inventory.toJson(),
        },
      'slots': <String, Object?>{
        'fetchedAt': _slotsFetchedAt?.millisecondsSinceEpoch,
        'items': <Map<String, Object?>>[
          for (final slot in _slots) slot.toJson(),
        ],
        'limits': _slotsLimits?.toJson(),
      },
      'artifacts': <String, Object?>{
        'fetchedAt': _artifactsFetchedAt?.millisecondsSinceEpoch,
        'available': _artifactsAvailable,
        'items': <Map<String, Object?>>[
          for (final artifact in _artifactsData) _artifactToJson(artifact),
        ],
      },
      'credits': <String, Object?>{
        'fetchedAt': _creditsFetchedAt?.millisecondsSinceEpoch,
        'data': _credits.toJson(),
      },
      'groupPosts': <String, Object?>{
        'fetchedAt': _groupPostsFetchedAt?.millisecondsSinceEpoch,
        'items': <Map<String, Object?>>[
          for (final post in _groupPosts) post.toJson(),
        ],
      },
    };
    final text = jsonEncode(snapshot);
    _writeChain = _writeChain.then((_) async {
      if (key != _accountKey) {
        return;
      }
      try {
        await cacheFile.parent.create(recursive: true);
        await writeStringAtomically(cacheFile, text);
      } catch (error, stackTrace) {
        AppLogger.instance.warn(
          _tag,
          '写账号数据缓存失败',
          error: error,
          stackTrace: stackTrace,
        );
      }
    });
    return _writeChain;
  }

  Future<void> _deleteCacheFile() async {
    try {
      if (await cacheFile.exists()) {
        await cacheFile.delete();
      }
    } catch (error, stackTrace) {
      AppLogger.instance.warn(
        _tag,
        '删除账号数据缓存失败',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }

  DateTime? _timeOrNull(Object? raw) {
    if (raw is num && raw > 0) {
      return DateTime.fromMillisecondsSinceEpoch(raw.toInt());
    }
    return null;
  }

  void _notify() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _chat?.removeListener(_handleChatChanged);
    _chat = null;
    _account.removeListener(_handleAccountChanged);
    _inventory.close();
    _managedPairing?.close();
    _managedArtifacts?.close();
    super.dispose();
  }
}
