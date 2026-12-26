import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../../core/atomic_file.dart';
import '../../core/app_logger.dart';
import '../../models/chat_models.dart';
import '../../models/terminal_slot.dart';
import 'account_service.dart';
import 'chat_credentials_store.dart';
import 'inventory_service.dart';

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
    this.roomsMaxAge = const Duration(seconds: 60),
    this.devicesMaxAge = const Duration(seconds: 60),
    this.inventoryMaxAge = const Duration(seconds: 30),
  }) :
       // ignore: prefer_initializing_formals
       _account = account,
       _inventory =
           inventoryService ??
           InventoryService(dataDirectory: dataDirectory) {
    _account.addListener(_handleAccountChanged);
  }

  final Directory dataDirectory;
  final AccountService _account;
  final InventoryService _inventory;
  final Duration roomsMaxAge;
  final Duration devicesMaxAge;
  final Duration inventoryMaxAge;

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
  }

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

  Future<CloudInventory?> _fetchInventory(
    ChatCredentials? credentials,
  ) async {
    final key = _accountKey;
    _inventoryLoading = true;
    _inventoryError = '';
    _notify();
    try {
      final creds =
          credentials ?? await ChatCredentialsStore(dataDirectory).read();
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

  Future<void> _persist() {
    final key = _accountKey;
    if (key.isEmpty) {
      return Future<void>.value();
    }
    final inventory = _inventoryData;
    final snapshot = <String, Object?>{
      'version': 1,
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
    _account.removeListener(_handleAccountChanged);
    _inventory.close();
    super.dispose();
  }
}
