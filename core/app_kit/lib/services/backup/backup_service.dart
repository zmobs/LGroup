import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../../core/app_logger.dart';
import '../../core/atomic_file.dart';
import '../../core/formatters.dart';
import '../../data/backup_store.dart';
import '../../models/task_record.dart';
import '../../modules/task/records/task_center_service.dart';
import '../vault/vault_folder_coordinator.dart';
import 'backup_cipher.dart';
import 'backup_config_store.dart';
import '../../models/backup_models.dart';
import 'backup_paths.dart';
import 'backup_provider.dart';
import 'backup_provider_config.dart';
import 'backup_scanner.dart';
import 'backup_snapshot.dart';
import 'backup_support.dart';
import 'backup_transport.dart';
import 'backup_trash.dart';
import 'baidu_oauth.dart';

/// 把本地数据目录镜像到一个或多个备份位置。
///
/// 每个备份位置的结构相同：
///
/// ```
/// LGroup/
///   diary/2026-10-29.md.dbb          日记（按日期派生密钥加密）
///   diary/attachments/2026-10-29/... 日记附件（同样加密）
///   diary/diary_annotations.db.dbb   日记元数据（标签/话题/提醒，加密）
///   music_data/夜曲.mp3.dbb          曲库音频（固定日期键加密）
///   music_data/music.db.dbb          曲库数据库（快照后加密）
///   db/do_builder.db                 SQLCipher 密码库（原样上传）
///   web_bookmarks.json.dbb           网址收藏（固定日期键加密）
///   apps/config.json.dbb             应用安装包配置（固定日期键加密）
///   apps/installers/<应用>/<平台>/... 归档的第三方应用安装包（同样加密）
///   trash/<时间戳>/...                回收站，最多 30 个文件，密码库 2 个
/// ```
///
/// 同步是手动触发的：每个位置只保留与本地一致的最新状态，没有历史版本。
/// 百度网盘和任意数量的本地目录可以同时启用，也可以只启用其中一个。
class BackupService extends ChangeNotifier {
  factory BackupService({
    required Directory dataDirectory,
    required String masterPassword,
    Database? database,
    BackupProviderConfig? builtInConfig,
    http.Client? httpClient,
    BaiduOAuth? oauth,
    BackupStore? store,
    BackupProvider Function(BackupConfig config)? providerFactory,
    BackupProviderRegistry? providerRegistry,
    TaskCenterService? taskCenter,
    Future<void> Function()? beforeSync,
  }) {
    final client = httpClient ?? http.Client();
    return BackupService._(
      dataDirectory,
      masterPassword,
      database,
      builtInConfig,
      BackupConfigStore(store ?? BackupStore(dataDirectory)),
      BackupTransport(
        httpClient: client,
        oauth: oauth ?? BaiduOAuth(client: client),
        providerFactory: providerFactory,
        ownsClient: httpClient == null,
        registry: providerRegistry,
      ),
      taskCenter ?? TaskCenterService.instance,
      beforeSync,
    );
  }

  BackupService._(
    this._dataDirectory,
    this._masterPassword,
    this._database,
    this._builtInConfig,
    this._store,
    this._transport,
    this._taskCenter,
    this._beforeSync,
  );

  static const String baiduDestinationId = 'baidu';
  static const String databaseKey = backupDatabaseKey;
  static const String databaseRemotePath = 'db/do_builder.db';
  static const int trashFileLimit = 30;
  static const int trashDatabaseLimit = 2;

  final Directory _dataDirectory;
  final String _masterPassword;
  final Database? _database;
  final BackupProviderConfig? _builtInConfig;
  final BackupConfigStore _store;
  final BackupTransport _transport;
  final TaskCenterService _taskCenter;

  /// 扫描前的刷盘钩子（托管文件夹把工作目录里未提交的改动落成密文）。
  final Future<void> Function()? _beforeSync;

  BackupConfig get _config => _store.config;
  set _config(BackupConfig value) => _store.config = value;
  BackupState get _state => _store.state;

  BackupCipher? _cipher;
  BackupSummary _summary = const BackupSummary();
  final Map<String, BaiduDriveQuota> _quotas = <String, BaiduDriveQuota>{};
  final Map<String, String> _quotaErrors = <String, String>{};
  final Map<String, int> _capacityBytes = <String, int>{};
  bool _quotaLoading = false;
  Future<BaiduDriveQuota?>? _quotaFuture;
  int _quotaGeneration = 0;
  List<BackupItem> _items = const [];
  List<BackupTrashEntry> _trashEntries = const [];

  Future<bool>? _activeSync;
  TaskRecord? _activeSyncTask;
  List<BackupDestinationRef> _activeSyncRefs = const [];
  Future<void>? _pendingRefresh;
  Timer? _dirtyTimer;
  int _pendingGeneration = 0;

  bool _initialized = false;
  bool _disposed = false;
  bool _connecting = false;
  bool _syncing = false;
  final Map<String, BackupSyncProgress> _progress =
      <String, BackupSyncProgress>{};
  final Map<String, String> _errors = <String, String>{};
  final Map<String, int> _pendingByDestination = <String, int>{};
  int _pendingChanges = 0;
  int _trashCount = 0;
  String? _activeDestinationId;
  String? _message;
  String? _error;

  BackupConfig get config => _config;
  BackupSummary get summary => _summary;

  /// 默认容量来源（百度网盘）最近一次查询到的容量；未连接或查询失败时为 null。
  BaiduDriveQuota? get quota => _quotas[_defaultQuotaRef()?.id];

  /// 默认容量来源的查询失败原因；成功或未查询时为 null。
  String? get quotaError => _quotaErrors[_defaultQuotaRef()?.id];

  bool get quotaLoading => _quotaLoading;

  /// 指定备份仓最近一次查询到的容量。
  BaiduDriveQuota? quotaFor(String destinationId) => _quotas[destinationId];

  /// 指定备份仓的容量查询失败原因。
  String? quotaErrorFor(String destinationId) => _quotaErrors[destinationId];

  /// 指定备份仓的总容量（字节）。
  int? capacityBytesFor(String destinationId) => _capacityBytes[destinationId];

  /// 全局备份空间上限：所有已启用且已配置、能上报容量的备份仓中总容量的最小值。
  BackupSpaceLimit? get backupSpaceLimit {
    int? limit;
    BackupDestinationRef? limiting;
    for (final ref in _enabledRefs) {
      if (!ref.configured) {
        continue;
      }
      final capacity = _capacityBytes[ref.id];
      if (capacity == null || capacity <= 0) {
        continue;
      }
      if (limit == null || capacity < limit) {
        limit = capacity;
        limiting = ref;
      }
    }
    if (limit == null || limiting == null) {
      return null;
    }
    return BackupSpaceLimit(
      totalBytes: limit,
      destinationId: limiting.id,
      destinationName: limiting.name,
    );
  }

  /// 当前备份内容是否超过全局备份空间上限。
  bool get exceedsBackupSpaceLimit {
    final limit = backupSpaceLimit;
    return limit != null && _summary.totalBytes > limit.totalBytes;
  }

  /// 某个本地文件（相对数据目录的 key）在已启用备份位置中的最新同步记录。
  ///
  /// 只读内存状态，不做磁盘 IO。
  BackupFileEntry? backedUpEntry(String key) {
    for (final ref in _allRefs) {
      if (!ref.enabled || !ref.configured) {
        continue;
      }
      final entry = _state.destinations[ref.id]?.files[key];
      if (entry != null) {
        return entry;
      }
    }
    return null;
  }

  /// 最近一次扫描到的本地文件，用于展示备份内容明细。
  List<BackupItem> get items => _items;
  List<BackupTrashEntry> get trashEntries => _trashEntries;
  int get pendingCount => _pendingChanges;
  int get trashCount => _trashCount;
  bool get isBusy => _connecting || _syncing;
  bool get hasBuiltInProvider => _builtInConfig != null;
  bool get hasEnabledDestination => _config.hasEnabledDestination;

  /// 至少有一个启用且可用的备份位置。
  bool get isConnected => _enabledRefs.any((ref) => ref.ready);

  String get baiduProviderName => _builtInConfig?.displayName ?? '百度网盘';

  String get remoteDisplayPath {
    final appName = _config.appName.trim();
    return '我的应用数据 / ${appName.isEmpty ? '应用名' : appName} / LGroup';
  }

  /// 所有备份位置的展示状态，包含未启用的百度网盘。
  List<BackupDestinationSnapshot> get destinations {
    final refs = _allRefs;
    return [for (final ref in refs) _snapshotFor(ref)];
  }

  BackupSnapshot get snapshot {
    final enabled = destinations.where((item) => item.enabled).toList();
    final syncing = enabled.any((item) => item.phase == BackupPhase.syncing);
    final firstError = firstOrNull(
      enabled
          .map((item) => item.error)
          .whereType<String>()
          .where((error) => error.isNotEmpty),
    );

    final BackupPhase phase;
    if (syncing) {
      phase = BackupPhase.syncing;
    } else if (firstError != null) {
      phase = BackupPhase.error;
    } else if (enabled.isEmpty) {
      phase = BackupPhase.unconfigured;
    } else if (enabled.every((item) => !item.connected)) {
      phase = BackupPhase.disconnected;
    } else if (enabled.any((item) => item.lastSyncAt != null)) {
      phase = BackupPhase.success;
    } else {
      phase = BackupPhase.idle;
    }

    DateTime? lastSyncAt;
    for (final item in enabled) {
      final value = item.lastSyncAt;
      if (value != null && (lastSyncAt == null || value.isAfter(lastSyncAt))) {
        lastSyncAt = value;
      }
    }

    final message = firstOrNull(
      enabled.map((item) => item.message).whereType<String>(),
    );

    return BackupSnapshot(
      phase: phase,
      connected: enabled.any((item) => item.connected),
      lastSyncAt: lastSyncAt,
      error: _error ?? firstError,
      userName: _config.userName,
      uploaded: enabled.fold(0, (sum, item) => sum + item.uploaded),
      pending: enabled.fold(0, (sum, item) => sum + item.pendingUploads),
      message: message ?? _message,
    );
  }

  /// 备份供应商注册表（UI 与外部扩展入口）。
  BackupProviderRegistry get providers => _transport.registry;

  /// 所有已注册备份供应商的能力描述。
  List<BackupProviderDescriptor> get providerDescriptors =>
      _transport.registry.descriptors;

  BackupProviderDriver? driverFor(String kind) =>
      _transport.registry.driverFor(kind);

  /// 动态注册新的备份供应商驱动（扩展点）。
  void registerProvider(BackupProviderDriver driver) {
    _transport.registry.register(driver);
    _notify();
  }

  List<BackupDestinationRef> get _allRefs => [
    for (final destination in _config.destinations) _refFor(destination),
  ];

  BackupDestinationRef _refFor(BackupDestinationConfig destination) {
    final driver = _transport.registry.driverForDestination(destination);
    final isLocal = destination.kind.isLocal;
    final name = destination.name.isNotEmpty
        ? destination.name
        : isLocal
        ? (driver?.defaultName(destination) ?? '本地目录')
        : destination.kind == BackupDestinationKind.baidu
        ? baiduProviderName
        : (driver?.defaultName(destination) ?? destination.kind.id);
    return BackupDestinationRef(
      id: destination.id,
      kind: destination.kind,
      name: name,
      enabled: destination.enabled,
      configured: driver?.isConfigured(destination) ?? false,
      connected: driver?.isConnected(destination) ?? false,
      target: isLocal
          ? LocalBackupTarget(
              id: destination.id,
              path: destination.path ?? '',
              enabled: destination.enabled,
              lastSyncAt: destination.lastSyncAt,
              lastError: destination.lastError,
            )
          : null,
      destination: destination,
    );
  }

  Iterable<BackupDestinationRef> get _enabledRefs =>
      _allRefs.where((ref) => ref.enabled);

  BackupDestinationRef? _refById(String id) {
    for (final ref in _allRefs) {
      if (ref.id == id) {
        return ref;
      }
    }
    return null;
  }

  BackupDestinationSnapshot _snapshotFor(BackupDestinationRef ref) {
    final destination = ref.destination;
    final target = ref.target;
    final progress = _progress[ref.id];
    final error =
        _errors[ref.id] ??
        destination?.lastError ??
        (ref.kind == BackupDestinationKind.baidu ? _config.lastError : null);
    final lastSyncAt = destination?.lastSyncAt ?? target?.lastSyncAt;

    final configured = ref.configured;
    final connected = ref.connected;

    final BackupPhase phase;
    if (!configured) {
      phase = BackupPhase.unconfigured;
    } else if (ref.enabled && _syncing && _activeDestinationId == ref.id) {
      phase = BackupPhase.syncing;
    } else if (error != null && error.isNotEmpty) {
      phase = BackupPhase.error;
    } else if (!connected) {
      phase = BackupPhase.disconnected;
    } else if (lastSyncAt != null) {
      phase = BackupPhase.success;
    } else {
      phase = BackupPhase.idle;
    }

    return BackupDestinationSnapshot(
      id: ref.id,
      kind: ref.kind,
      name: ref.name,
      enabled: ref.enabled,
      configured: configured,
      connected: connected,
      phase: phase,
      path: ref.kind.isLocal ? (destination?.path ?? target?.path) : null,
      lastSyncAt: lastSyncAt,
      error: error,
      userName: ref.kind == BackupDestinationKind.baidu
          ? _config.userName
          : null,
      pending: ref.enabled ? _pendingByDestination[ref.id] ?? 0 : 0,
      uploaded: progress?.uploaded ?? 0,
      pendingUploads: progress?.pending ?? 0,
      message: progress?.message,
    );
  }

  Future<void> initialize() async {
    try {
      await _store.load(database: _database);
      final builtIn = _builtInConfig;
      if (builtIn != null) {
        final credentialsChanged =
            builtIn.appKey != _config.appKey ||
            builtIn.appSecret != _config.appSecret ||
            builtIn.appName != _config.appName;
        _config = _config.copyWith(
          appKey: builtIn.appKey,
          appSecret: builtIn.appSecret,
          appName: builtIn.appName,
          lastError: null,
        );
        if (credentialsChanged) {
          _config = _config.copyWith(
            accessToken: null,
            refreshToken: null,
            expiresAt: null,
            userName: null,
            lastSyncAt: null,
          );
          await _resetDestinationState(baiduDestinationId);
        }
        await _store.saveConfig();
      }
    } catch (error) {
      _error = '读取备份配置失败：$error';
    }
    _initialized = true;
    _notify();
    unawaited(refreshPending());
    if (_enabledRefs.any((ref) => ref.ready)) {
      unawaited(refreshTrash());
    }
  }

  Future<void> saveSettings({
    required String appKey,
    required String appSecret,
    required String appName,
  }) async {
    if (_builtInConfig != null) {
      throw const BackupException('当前使用本地配置文件中的云盘信息，不能手动修改');
    }

    final normalizedKey = normalizeCredential(appKey);
    final normalizedSecret = normalizeCredential(appSecret);
    final normalizedName = appName.trim();

    if (normalizedKey.isEmpty ||
        normalizedSecret.isEmpty ||
        normalizedName.isEmpty) {
      throw const BackupException('请完整填写 AppKey、SecretKey 和应用名');
    }
    if (normalizedName.contains('/') ||
        normalizedName.contains(r'\') ||
        normalizedName == '.' ||
        normalizedName == '..' ||
        RegExp(r'[\x00-\x1f]').hasMatch(normalizedName)) {
      throw const BackupException('应用名包含不支持的字符');
    }

    final appNameChanged = normalizedName != _config.appName;
    final credentialsChanged =
        normalizedKey != _config.appKey ||
        normalizedSecret != _config.appSecret ||
        appNameChanged;

    var next = _config.copyWith(
      appKey: normalizedKey,
      appSecret: normalizedSecret,
      appName: normalizedName,
      lastError: null,
      lastSyncAt: appNameChanged ? null : _config.lastSyncAt,
    );

    if (credentialsChanged) {
      next = next.copyWith(
        accessToken: null,
        refreshToken: null,
        expiresAt: null,
        userName: null,
      );
      await _resetDestinationState(baiduDestinationId);
      _transport.forgetFolders(baiduDestinationId);
    }

    _config = next;
    await _store.saveConfig();
    _error = null;
    _message = null;
    _errors.remove(baiduDestinationId);
    _notify();
    unawaited(refreshPending());
  }

  Future<void> setBaiduEnabled(bool enabled) async {
    if (enabled && !_config.hasBaiduCredentials) {
      throw const BackupException('请先填写百度网盘应用信息');
    }
    if (_config.baiduEnabled == enabled) {
      return;
    }
    await setDestinationEnabled(baiduDestinationId, enabled);
  }

  /// 通用新增备份位置：任何已注册供应商都可通过它接入。
  ///
  /// [enabled] 默认 true 保持旧调用方行为；界面新增流程传 false，等用户
  /// 填写完必要信息后再手动启用/连接。
  Future<BackupDestinationConfig> addDestination({
    required String kind,
    Map<String, Object?> config = const <String, Object?>{},
    Map<String, Object?> secrets = const <String, Object?>{},
    String name = '',
    bool enabled = true,
  }) async {
    final driver = _transport.registry.driverFor(kind);
    if (driver == null) {
      throw BackupException('不支持的备份位置类型：$kind');
    }
    final id = driver.descriptor.multipleInstances
        ? _newDestinationId(kind)
        : kind;
    if (!driver.descriptor.multipleInstances &&
        _config.destinationById(id) != null) {
      throw BackupException('${driver.descriptor.displayName}备份仓已添加');
    }
    final normalizedConfig = Map<String, Object?>.of(config);
    if (kind == BackupDestinationKind.local.id) {
      final path = await _validateLocalPath(
        normalizedConfig['path'] is String
            ? normalizedConfig['path']! as String
            : '',
      );
      if (_config.localTargets.any(
        (target) => p.equals(p.normalize(target.path), path),
      )) {
        throw const BackupException('该目录已经作为备份位置');
      }
      normalizedConfig['path'] = path;
    }
    final destination = BackupDestinationConfig(
      id: id,
      kind: BackupDestinationKind(kind),
      name: name,
      enabled: enabled,
      config: normalizedConfig,
      secrets: secrets,
    );
    if (!driver.isConfigured(destination)) {
      throw BackupException('请先完善${driver.descriptor.displayName}配置');
    }
    _config = _config.withDestination(destination);
    await _store.saveConfig();
    _notify();
    unawaited(refreshPending());
    unawaited(refreshTrash());
    unawaited(refreshCapacities());
    return destination;
  }

  /// 启用/停用任意备份位置。
  Future<void> setDestinationEnabled(String id, bool enabled) async {
    final destination = _config.destinationById(id);
    if (destination == null) {
      return;
    }
    if (enabled) {
      final driver = _transport.registry.driverForDestination(destination);
      if (driver == null || !driver.isConfigured(destination)) {
        throw BackupException(
          '请先完善${driver?.descriptor.displayName ?? destination.kind.id}配置',
        );
      }
    }
    _config = _config.updateDestination(id, enabled: enabled, lastError: null);
    _errors.remove(id);
    await _store.saveConfig();
    _error = null;
    _message = null;
    _notify();
    unawaited(refreshPending());
    unawaited(refreshTrash());
    unawaited(refreshCapacities());
  }

  /// 移除某个备份位置（不删除已存在的备份文件）。
  Future<void> removeDestination(String id) async {
    if (_config.destinationById(id) == null) {
      return;
    }
    _config = _config.removeDestination(id);
    _state.destinations.remove(id);
    _pendingByDestination.remove(id);
    _errors.remove(id);
    _quotas.remove(id);
    _quotaErrors.remove(id);
    _capacityBytes.remove(id);
    _transport.forgetFolders(id);
    await _store.saveConfig();
    await _store.saveState();
    _notify();
    unawaited(refreshPending());
    unawaited(refreshTrash());
  }

  /// 添加一个本地目录备份位置。
  Future<LocalBackupTarget> addLocalTarget(String directoryPath) async {
    final destination = await addDestination(
      kind: BackupDestinationKind.local.id,
      config: {'path': directoryPath},
    );
    return _config.localTargets.firstWhere(
      (target) => target.id == destination.id,
    );
  }

  /// 更新本地备份仓的手动容量上限；传 null 表示恢复使用磁盘总容量。
  Future<void> updateLocalCapacityLimit(String id, int? bytes) async {
    final current = _config.destinationById(id);
    if (current == null || !current.kind.isLocal) {
      throw const BackupException('备份位置不存在');
    }
    final config = Map<String, Object?>.of(current.config);
    if (bytes == null) {
      config.remove('capacityLimitBytes');
    } else {
      if (bytes <= 0) {
        throw const BackupException('容量上限必须大于 0');
      }
      config['capacityLimitBytes'] = bytes;
    }
    _config = _config.updateDestination(id, config: config);
    await _store.saveConfig();
    _errors.remove(id);
    _notify();
    unawaited(refreshCapacities());
  }

  /// 更换某个本地备份位置的目录。旧目录中的备份文件不会被删除。
  Future<void> updateLocalTargetPath(String id, String directoryPath) async {
    final current = _config.destinationById(id);
    if (current == null || !current.kind.isLocal) {
      throw const BackupException('备份位置不存在');
    }
    final normalized = await _validateLocalPath(directoryPath);
    if (_config.localTargets.any(
      (target) =>
          target.id != id && p.equals(p.normalize(target.path), normalized),
    )) {
      throw const BackupException('该目录已经作为备份位置');
    }

    final nextConfig = Map<String, Object?>.of(current.config)
      ..['path'] = normalized;
    _config = _config.updateDestination(
      id,
      config: nextConfig,
      lastSyncAt: null,
      lastError: null,
    );
    await _store.saveConfig();
    await _resetDestinationState(id);
    _errors.remove(id);
    _transport.forgetFolders(id);
    _notify();
    unawaited(refreshPending());
    unawaited(refreshTrash());
    unawaited(refreshCapacities());
  }

  Future<void> setLocalTargetEnabled(String id, bool enabled) =>
      setDestinationEnabled(id, enabled);

  /// 停止管理某个本地目录。目录中的备份文件不会被删除。
  Future<void> removeLocalTarget(String id) => removeDestination(id);

  Future<bool> connect({required AuthorizationCodePrompt requestCode}) {
    return connectDestination(baiduDestinationId, requestCode: requestCode);
  }

  /// 授权/连接任意需要连接的备份位置。
  Future<bool> connectDestination(
    String id, {
    required BackupAuthorizationPrompt requestCode,
  }) async {
    if (_connecting || _syncing) {
      return false;
    }
    final destination = _config.destinationById(id);
    final driver = destination == null
        ? null
        : _transport.registry.driverForDestination(destination);
    if (destination == null || driver == null) {
      _errors[id] = '备份位置不存在或不支持该类型';
      _notify();
      return false;
    }
    if (!driver.isConfigured(destination)) {
      _errors[id] = '请先保存${driver.descriptor.displayName}应用信息';
      _notify();
      return false;
    }

    _connecting = true;
    _error = null;
    _errors.remove(id);
    _message = '请在浏览器中完成授权，然后粘贴授权码';
    _notify();

    try {
      await driver.connect(
        BackupProviderContext(
          destination: destination,
          config: _config,
          onConfigChanged: _handleProviderConfigChanged,
          requestCode: requestCode,
        ),
      );
      final updated = _config.destinationById(id);
      if (updated == null || !driver.isConnected(updated)) {
        _message = '已取消授权';
        _error = null;
        _notify();
        return false;
      }
      _transport.forgetFolders(id);
      _message = '已连接${driver.descriptor.displayName}';
      _notify();
      unawaited(refreshTrash());
      unawaited(refreshCapacities());
      return true;
    } catch (error) {
      _errors[id] = _describe(error);
      return false;
    } finally {
      _connecting = false;
      _notify();
    }
  }

  Future<void> disconnect() => disconnectDestination(baiduDestinationId);

  /// 断开任意备份位置连接，并清理只属于该位置的缓存状态。
  Future<void> disconnectDestination(String id) async {
    final destination = _config.destinationById(id);
    if (destination == null) {
      return;
    }
    final driver = _transport.registry.driverForDestination(destination);
    if (driver != null) {
      _config = driver.disconnect(_config, destination);
      await _store.saveConfig();
    }
    _transport.forgetFolders(id);
    _errors.remove(id);
    _error = null;
    _message = '已断开${driver?.descriptor.displayName ?? destination.kind.id}';
    _trashEntries = [
      for (final entry in _trashEntries)
        if (entry.destinationId != id) entry,
    ];
    _trashCount = _trashEntries.length;
    _dirtyTimer?.cancel();
    // 断开后作废在途查询，避免它把旧账号的容量写回来。
    _quotaGeneration++;
    _quotas.remove(id);
    _quotaErrors.remove(id);
    _capacityBytes.remove(id);
    _notify();
  }

  BackupDestinationRef? _defaultQuotaRef() {
    final baidu = _refById(baiduDestinationId);
    if (baidu != null) {
      final driver = _transport.registry.driverFor(baidu.kind.id);
      if (driver != null && driver.descriptor.supportsQuota) {
        return baidu;
      }
    }
    for (final ref in _allRefs) {
      final driver = _transport.registry.driverFor(ref.kind.id);
      if (driver != null && driver.descriptor.supportsQuota) {
        return ref;
      }
    }
    return baidu;
  }

  /// 查询当前备份位置的容量。并发调用共享同一次请求。
  Future<BackupQuota?> refreshQuota() {
    final pending = _quotaFuture;
    if (pending != null) {
      return pending;
    }
    final ref = _defaultQuotaRef();
    final driver = ref == null
        ? null
        : _transport.registry.driverFor(ref.kind.id);
    if (ref == null || !ref.configured || !ref.connected) {
      if (ref != null) {
        _quotas.remove(ref.id);
      }
      final label = driver?.descriptor.displayName ?? '备份位置';
      if (ref != null) {
        _quotaErrors[ref.id] = '请先连接$label';
        _capacityBytes.remove(ref.id);
      }
      _notify();
      return Future<BackupQuota?>.value(null);
    }
    return _quotaFuture = _refreshQuota(ref);
  }

  Future<BackupQuota?> _refreshQuota(BackupDestinationRef ref) async {
    final generation = _quotaGeneration;
    _quotaLoading = true;
    _quotaErrors.remove(ref.id);
    _notify();
    try {
      final quota = await _transport
          .providerFor(
            ref,
            _config,
            onConfigChanged: _handleProviderConfigChanged,
          )
          .fetchQuota();
      if (generation != _quotaGeneration) {
        return null;
      }
      if (quota == null) {
        throw const BackupException('当前备份位置不支持容量查询');
      }
      _quotas[ref.id] = quota;
      _quotaErrors.remove(ref.id);
      if (quota.total > 0) {
        _capacityBytes[ref.id] = quota.total;
      }
      return quota;
    } catch (error) {
      if (generation == _quotaGeneration) {
        _quotas.remove(ref.id);
        _capacityBytes.remove(ref.id);
        _quotaErrors[ref.id] = _describe(error);
      }
      return null;
    } finally {
      _quotaFuture = null;
      _quotaLoading = false;
      _notify();
    }
  }

  /// 刷新所有已启用且可上报容量的备份仓容量，用于计算全局备份空间上限。
  Future<void> refreshCapacities() async {
    if (_disposed) {
      return;
    }
    final generation = _quotaGeneration;
    final refs = _enabledRefs.where((ref) => ref.configured).toList();
    final keepIds = <String>{};
    var changed = false;
    for (final ref in refs) {
      final descriptor = _transport.descriptorFor(ref.kind.id);
      final capable = ref.kind.isLocal || descriptor?.supportsQuota == true;
      if (!capable) {
        continue;
      }
      keepIds.add(ref.id);
      if (!ref.kind.isLocal && !ref.connected) {
        if (_capacityBytes.remove(ref.id) != null) {
          changed = true;
        }
        if (_quotas.remove(ref.id) != null) {
          changed = true;
        }
        continue;
      }
      try {
        final quota = await _transport
            .providerFor(
              ref,
              _config,
              onConfigChanged: _handleProviderConfigChanged,
            )
            .fetchQuota();
        if (generation != _quotaGeneration) {
          return;
        }
        if (quota == null || quota.total <= 0) {
          if (_capacityBytes.remove(ref.id) != null) {
            changed = true;
          }
          if (_quotas.remove(ref.id) != null) {
            changed = true;
          }
          continue;
        }
        if (_capacityBytes[ref.id] != quota.total ||
            !identical(_quotas[ref.id], quota)) {
          _quotas[ref.id] = quota;
          _capacityBytes[ref.id] = quota.total;
          changed = true;
        }
        if (_quotaErrors.remove(ref.id) != null) {
          changed = true;
        }
      } catch (error) {
        if (generation != _quotaGeneration) {
          return;
        }
        if (_capacityBytes.remove(ref.id) != null) {
          changed = true;
        }
        _quotas.remove(ref.id);
        _quotaErrors[ref.id] = _describe(error);
        changed = true;
      }
    }
    final staleIds = _capacityBytes.keys
        .where((id) => !keepIds.contains(id))
        .toList();
    for (final id in staleIds) {
      _capacityBytes.remove(id);
      _quotas.remove(id);
      _quotaErrors.remove(id);
      changed = true;
    }
    if (changed) {
      _notify();
    }
  }

  /// 本地数据变化后调用，只刷新待同步数量，不会自动上传。
  void markDirty({Duration delay = const Duration(milliseconds: 600)}) {
    if (!_initialized || _disposed) {
      return;
    }
    _dirtyTimer?.cancel();
    if (delay == Duration.zero) {
      unawaited(refreshPending());
      return;
    }
    _dirtyTimer = Timer(delay, () {
      unawaited(refreshPending());
    });
  }

  /// 取消尚未触发的待同步刷新，界面销毁时调用。
  void cancelPendingRefresh() {
    _dirtyTimer?.cancel();
    _dirtyTimer = null;
  }

  Future<void> refreshPending() async {
    final active = _pendingRefresh;
    if (active != null) {
      return active;
    }
    final future = _refreshPending();
    _pendingRefresh = future;
    try {
      await future;
    } finally {
      if (identical(_pendingRefresh, future)) {
        _pendingRefresh = null;
      }
    }
  }

  Future<void> _refreshPending() async {
    if (!_initialized || _disposed || _syncing) {
      return;
    }
    try {
      final generation = _pendingGeneration;
      final scan = await scanBackupItems(dataDirectory: _dataDirectory);
      // 扫描期间又开始了新的同步时，这次结果已经过时，交给同步结束后的刷新。
      if (_syncing || generation != _pendingGeneration) {
        return;
      }
      final pendingKeys = <String>{};
      _pendingByDestination.clear();

      for (final ref in _allRefs) {
        if (!ref.enabled || !ref.configured) {
          _pendingByDestination[ref.id] = 0;
          continue;
        }
        final files = _state.filesFor(ref.id);
        var pending = 0;
        for (final item in scan.items) {
          final entry = files[item.key];
          if (entry == null ||
              entry.size != item.size ||
              entry.modifiedMs != item.modifiedMs) {
            pending++;
            pendingKeys.add(item.key);
          }
        }
        final missing = <String>[
          for (final key in files.keys)
            if (!scan.byKey.containsKey(key)) key,
        ];
        // 目录布局调整只是换了路径，不应在待同步数里报出假的「删除」。
        // 这里只做无磁盘 IO 的身份匹配，内容哈希匹配留给实际同步。
        final relocated = relocatedKeys(
          files: files,
          missingKeys: missing,
          newItems: scan.items,
        );
        for (final key in missing) {
          if (relocated.contains(key)) {
            continue;
          }
          pending++;
          pendingKeys.add('deleted:$key');
        }
        _pendingByDestination[ref.id] = pending;
      }

      _summary = scan.summary;
      _items = scan.items;
      _pendingChanges = pendingKeys.length;
      _notify();
    } catch (error) {
      _error = '扫描本地数据失败：$error';
      _notify();
    }
  }

  Future<bool> syncNow() {
    if (_activeSync != null) {
      return _activeSync!;
    }
    final refs = _enabledRefs.where((ref) => ref.configured).toList();
    if (refs.isEmpty) {
      _setError(_config.hasEnabledDestination ? '请先完成备份位置配置' : '请先启用至少一个备份位置');
      return Future.value(false);
    }

    final future = _startSync(refs);
    _activeSync = future;
    return future.whenComplete(() {
      _activeSync = null;
    });
  }

  Future<bool> _startSync(List<BackupDestinationRef> refs) async {
    final limit = backupSpaceLimit;
    if (limit != null) {
      try {
        final scan = await scanBackupItems(dataDirectory: _dataDirectory);
        _summary = scan.summary;
        _items = scan.items;
        _notify();
        if (scan.summary.totalBytes > limit.totalBytes) {
          _setError(
            '备份内容 ${formatBytes(scan.summary.totalBytes)} 超过备份空间上限 '
            '${formatBytes(limit.totalBytes)}（受「${limit.destinationName}」限制），已停止同步',
          );
          return false;
        }
      } catch (_) {
        // 扫描失败交给后续同步流程统一报错。
      }
    }
    return _runSync(refs);
  }

  Future<bool> _runSync(List<BackupDestinationRef> refs) async {
    // 先让托管文件夹把未提交的明文改动落成密文，再取锁扫描：备份读的是密文，
    // 少了这一步，刚写入的文件会漏出一版。
    await _flushBeforeSync();
    return VaultFolderCoordinator.instance.run(() => _runSyncLocked(refs));
  }

  /// 刷盘失败不阻断备份：最差情况是备份到上一次已提交的状态。
  Future<void> _flushBeforeSync() async {
    final flush = _beforeSync;
    if (flush == null || _disposed) {
      return;
    }
    try {
      await flush();
    } catch (error, stackTrace) {
      AppLogger.instance.warn(
        'Backup',
        '备份前同步托管文件夹失败',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }

  Future<bool> _runSyncLocked(List<BackupDestinationRef> refs) async {
    _syncing = true;
    // 首刷/首同步可能和任务中心加载并发，先等它读完再写入，避免记录被清掉。
    await _taskCenter.load();
    _activeSyncRefs = refs;
    _activeSyncTask = _taskCenter.begin(
      source: TaskRecordSource.backup,
      label: '备份同步',
      detail: '扫描本地数据',
    );
    _pendingGeneration++;
    _activeDestinationId = null;
    _message = null;
    _error = null;
    _progress.clear();
    for (final ref in refs) {
      _progress[ref.id] = BackupSyncProgress();
      _errors.remove(ref.id);
    }
    _notify();

    var allSuccess = true;
    try {
      final scan = await scanBackupItems(dataDirectory: _dataDirectory);
      _summary = scan.summary;
      _items = scan.items;
      final salt = await _ensureInstallSalt();

      for (final ref in refs) {
        final progress = _progress[ref.id]!;

        if (!ref.ready) {
          allSuccess = false;
          final driver = _transport.registry.driverFor(ref.kind.id);
          progress.message = ref.kind.isLocal
              ? '备份目录尚未配置'
              : '${driver?.descriptor.displayName ?? ref.kind.id}尚未连接';
          _reportSyncProgress();
          _notify();
          continue;
        }

        _activeDestinationId = ref.id;
        _notify();
        try {
          await _syncDestination(
            ref,
            scan: scan,
            salt: salt,
            progress: progress,
          );
          _setDestinationLastSync(ref, DateTime.now());
          await _store.saveState();
          await _store.saveConfig();
        } catch (error) {
          allSuccess = false;
          final message = _describe(error);
          progress.message = message;
          _errors[ref.id] = message;
          _setDestinationError(ref, message);
          _reportSyncProgress();
          try {
            await _store.saveState();
            await _store.saveConfig();
          } catch (_) {
            // 落盘失败时保留内存状态，界面仍能看到错误信息。
          }
        } finally {
          progress.active = false;
          _activeDestinationId = null;
          _notify();
        }
      }

      if (allSuccess) {
        final uploaded = _progress.values.fold(
          0,
          (sum, progress) => sum + progress.uploaded,
        );
        _message = uploaded == 0
            ? '所有数据都已是最新状态'
            : '已备份 $uploaded 个文件到 ${refs.length} 个位置';
        _error = null;
        _finishSyncTask(
          allSuccess ? TaskStatus.succeeded : TaskStatus.failed,
          detail: _message,
        );
      } else {
        _message = '部分备份位置没有完成，请查看各自的错误信息';
        _finishSyncTask(TaskStatus.failed, detail: _message);
      }
      return allSuccess;
    } catch (error) {
      _error = _describe(error);
      _message = null;
      _finishSyncTask(TaskStatus.failed, detail: _error);
      return false;
    } finally {
      // 兜底：任何未预期的提前退出都不能留下永远转圈的任务记录。
      _finishSyncTask(TaskStatus.failed, detail: '备份同步中断');
      _activeSyncRefs = const [];
      _syncing = false;
      _pendingGeneration++;
      _activeDestinationId = null;
      _notify();
      _pendingRefresh = null;
      await refreshPending();
      unawaited(refreshTrash());
    }
  }

  /// 把各备份位置当前的完成数/总数汇总成任务进度。
  void _reportSyncProgress() {
    final task = _activeSyncTask;
    if (task == null) {
      return;
    }
    var completed = 0;
    var total = 0;
    final parts = <String>[];
    for (final ref in _activeSyncRefs) {
      final progress = _progress[ref.id];
      if (progress == null) {
        continue;
      }
      completed += progress.completed;
      total += progress.total;
      final count = progress.total > 0
          ? '${progress.completed}/${progress.total}'
          : '';
      final message = _errors[ref.id] ?? progress.message ?? '';
      parts.add(
        [ref.name, count, message].where((part) => part.isNotEmpty).join(' '),
      );
    }
    var detail = parts.join(' · ');
    if (detail.length > 200) {
      detail = '${detail.substring(0, 199)}…';
    }
    _taskCenter.updateProgress(
      task,
      completed: completed,
      total: total,
      detail: detail,
    );
  }

  void _finishSyncTask(TaskStatus status, {String? detail}) {
    final task = _activeSyncTask;
    if (task == null) {
      return;
    }
    _activeSyncTask = null;
    switch (status) {
      case TaskStatus.succeeded:
        _taskCenter.completeSuccess(task, detail: detail);
      case TaskStatus.failed:
        _taskCenter.completeFailed(task, detail: detail);
      case TaskStatus.pending:
      case TaskStatus.starting:
      case TaskStatus.running:
      case TaskStatus.stopping:
      case TaskStatus.cancelled:
      case TaskStatus.skipped:
        break;
    }
  }

  Future<void> _syncDestination(
    BackupDestinationRef ref, {
    required BackupScanResult scan,
    required Uint8List salt,
    required BackupSyncProgress progress,
  }) async {
    final client = _transport.providerFor(
      ref,
      _config,
      onConfigChanged: _handleProviderConfigChanged,
    );
    await _transport.ensureFolders(ref, client);
    final trash = _trashManager(client, ref);

    final files = _state.filesFor(ref.id);
    final uploads = <BackupItem>[];
    for (final item in scan.items) {
      final entry = files[item.key];
      final remotePath = '${client.remoteRoot}/${item.remoteRelative}';
      if (entry != null &&
          entry.size == item.size &&
          entry.modifiedMs == item.modifiedMs &&
          entry.remotePath == remotePath) {
        continue;
      }
      uploads.add(item);
    }

    final deletions = <String>[
      for (final key in files.keys)
        if (!scan.byKey.containsKey(key) && key != databaseKey) key,
    ];

    // 同步状态用相对路径当文件身份，路径一变就会被当成「用户删除」。日记布局
    // 迁移（平铺文件搬进日期目录、附件换目录、内联 Segment 拆文件）会一次性
    // 让所有 key 失效，旧实现会把整批旧备份搬进回收站。先认出这些搬迁。
    final Set<String> relocated;
    if (deletions.isEmpty) {
      relocated = <String>{};
    } else {
      final newItems = <BackupItem>[
        for (final item in scan.items)
          if (!files.containsKey(item.key)) item,
      ];
      final relevantSizes = <int>{
        for (final key in deletions)
          if (files[key] != null) files[key]!.size,
      };
      relocated = relocatedKeys(
        files: files,
        missingKeys: deletions,
        newItems: newItems,
        contentHashes: await contentHashes(newItems, relevantSizes),
      );
    }

    uploads.sort((a, b) {
      if (a.isDatabase == b.isDatabase) {
        return a.key.compareTo(b.key);
      }
      return a.isDatabase ? 1 : -1;
    });

    progress.total = uploads.length + deletions.length;
    progress.pending = progress.total;
    _reportSyncProgress();
    _notify();

    if (uploads.isEmpty && deletions.isEmpty) {
      progress.pending = 0;
      progress.message = '备份位置已是最新状态';
      _reportSyncProgress();
      _notify();
      // 即便本次没有变化，也要整理历史遗留的回收站，否则失败的整理永远没机会重跑。
      await _trimTrash(client, ref);
      return;
    }

    final now = DateTime.now();
    final batch = backupStamp(now);
    final ensuredDirectories = <String>{};

    if (deletions.isNotEmpty) {
      for (final key in deletions) {
        final entry = files[key];
        if (entry == null) {
          continue;
        }
        if (relocated.contains(key)) {
          // 只是换了路径：旧位置的备份清掉即可，新路径随后会重新上传。
          // 它不是用户删除，不占回收站名额，也不该出现在「回收站」页面。
          await trash.deleteRemote(entry.remotePath, tolerateMissing: true);
        } else {
          final relative = relativeTo(entry.remotePath, client.remoteRoot);
          if (relative != null) {
            await trash.moveToTrash(
              source: entry.remotePath,
              relative: relative,
              batch: batch,
            );
          }
        }
        files.remove(key);
        _tickProgress(progress);
      }
    }

    for (final item in uploads) {
      final previous = files[item.key];
      final bytes = item.isDatabase
          ? await readDatabaseBytes(
              dataDirectory: _dataDirectory,
              database: _database,
              masterPassword: _masterPassword,
            )
          : item.needsSqliteSnapshot
          ? await readSqliteSnapshot(item.localPath)
          : await File(item.localPath).readAsBytes();
      final modifiedMs = item.isDatabase
          ? (await File(item.localPath).stat()).modified.millisecondsSinceEpoch
          : item.modifiedMs;
      final hash = sha256Hex(bytes);

      if (previous != null && previous.hash == hash) {
        files[item.key] = previous.copyWith(
          // 待备份判定用的是本地文件的 size + mtime，状态里也记本地值。
          // 内部数据库上传的是 VACUUM 快照，字节数通常小于主文件；若写快照
          // 长度，这条记录会永远和扫描结果不一致，一直显示「1 个文件待备份」。
          size: item.size,
          modifiedMs: modifiedMs,
        );
        _tickProgress(progress);
        continue;
      }

      final payload = item.isDatabase || item.isPreEncrypted
          ? bytes
          : await _cipherFor().encryptForDate(
              bytes,
              dateKey: item.dateKey ?? '',
              installSalt: salt,
            );

      final remotePath = '${client.remoteRoot}/${item.remoteRelative}';
      final parent = posixDirname(remotePath);
      if (ensuredDirectories.add(parent)) {
        await client.ensureDirectory(parent);
      }

      final trashRelative = item.isDatabase
          ? databaseRemotePath
          : item.remoteRelative;
      String? previousPath = previous?.remotePath;
      // 本地状态没有这条记录，但云端已存在同名文件：首次连接一个此前
      // 已备份过的网盘、换设备，或上次备份在「上传成功→写状态」之间中断
      // 留下的孤儿。不移走它，precreate 的 rtype=0 会报「云端已存在同名
      // 文件」，而这条状态又永远补不回来，之后每次备份都卡在同一文件上。
      if (previousPath == null && await trash.remoteExists(remotePath)) {
        previousPath = remotePath;
      }

      String? trashedPath;
      if (previousPath != null) {
        // 旧版一律进回收站而不是硬删：上传失败时还有东西可以移回来。
        await trash.moveToTrash(
          source: previousPath,
          relative: trashRelative,
          batch: batch,
        );
        trashedPath = trash.pathFor(batch: batch, relative: trashRelative);
      }

      // 有旧版时先上传到临时路径，成功后再原子替换；失败则把旧版从回收站
      // 移回原位。这样远端不会出现「旧版已删、新版未到」的永久缺口。
      if (trashedPath == null) {
        await client.uploadBytes(bytes: payload, remotePath: remotePath);
      } else {
        final tempPath = '$remotePath.uploading-$batch';
        try {
          await client.uploadBytes(bytes: payload, remotePath: tempPath);
          await client.movePath(from: tempPath, to: remotePath);
        } catch (error, stackTrace) {
          try {
            await client.movePath(from: trashedPath, to: remotePath);
          } catch (restoreError, restoreStackTrace) {
            AppLogger.instance.error(
              'Backup',
              '替换失败后恢复旧备份失败：$remotePath',
              error: restoreError,
              stackTrace: restoreStackTrace,
            );
          }
          try {
            await client.deletePaths([tempPath]);
          } catch (_) {
            // 临时文件清不掉不影响本次失败上报。
          }
          AppLogger.instance.error(
            'Backup',
            '替换备份文件失败，已尝试恢复旧版：$remotePath',
            error: error,
            stackTrace: stackTrace,
          );
          rethrow;
        }
      }

      files[item.key] = BackupFileEntry(
        key: item.key,
        hash: hash,
        remotePath: remotePath,
        size: item.size,
        modifiedMs: modifiedMs,
        uploadedAt: now,
      );
      progress.uploaded++;
      _tickProgress(progress);
    }

    await _store.saveState();
    await _trimTrash(client, ref);

    progress.pending = 0;
    progress.message = progress.uploaded == 0
        ? '备份位置已是最新状态'
        : '已备份 ${progress.uploaded} 个文件';
    _reportSyncProgress();
    _notify();
  }

  Future<void> refreshTrash() async {
    if (_disposed) {
      return;
    }
    final refs = _enabledRefs.where((ref) => ref.ready).toList();
    if (refs.isEmpty) {
      _trashEntries = const [];
      _trashCount = 0;
      _notify();
      return;
    }

    final entries = <BackupTrashEntry>[];
    for (final ref in refs) {
      try {
        entries.addAll(await _trashManagerFor(ref).collect());
      } catch (error) {
        _errors[ref.id] = _describe(error);
      }
    }
    entries.sort((a, b) {
      final byTime = b.deletedAt.compareTo(a.deletedAt);
      return byTime != 0 ? byTime : a.relativePath.compareTo(b.relativePath);
    });
    _trashEntries = entries;
    _trashCount = entries.length;
    _notify();
  }

  Future<List<BackupTrashEntry>> loadTrash() async {
    final refs = _enabledRefs.where((ref) => ref.ready).toList();
    if (refs.isEmpty) {
      throw BackupException(_disabledDestinationMessage);
    }

    final entries = <BackupTrashEntry>[];
    String? firstError;
    for (final ref in refs) {
      try {
        entries.addAll(await _trashManagerFor(ref).collect());
      } catch (error) {
        firstError ??= _describe(error);
      }
    }
    if (entries.isEmpty && firstError != null) {
      throw BackupException(firstError);
    }
    entries.sort((a, b) {
      final byTime = b.deletedAt.compareTo(a.deletedAt);
      return byTime != 0 ? byTime : a.relativePath.compareTo(b.relativePath);
    });
    _trashEntries = entries;
    _trashCount = entries.length;
    _notify();
    return entries;
  }

  /// 恢复一条回收站记录。
  ///
  /// 日记与附件会同时恢复到备份位置的原路径和本地数据目录；
  /// 密码库只下载一份副本，避免覆盖正在使用的数据库。
  Future<String> restoreTrashEntry(BackupTrashEntry entry) async {
    final ref = _refById(entry.destinationId);
    if (ref == null || !ref.ready) {
      throw BackupException(_disabledDestinationMessage);
    }
    final client = _providerFor(ref);
    final trashPrefix = '${client.trashRoot}/';
    if (!entry.remotePath.startsWith(trashPrefix)) {
      throw const BackupException('回收站记录路径非法');
    }

    final parent = posixDirname(entry.remotePath);
    final remoteFiles = await client.listFiles(parent);
    RemoteBackupFile? remote;
    for (final file in remoteFiles) {
      if (file.path == entry.remotePath) {
        remote = file;
        break;
      }
    }
    if (remote == null) {
      throw const BackupException('备份文件已不存在，请刷新回收站');
    }
    final encrypted = await client.downloadBackup(remote);

    if (entry.isDatabase) {
      final directory = Directory(p.join(_dataDirectory.path, 'restored'));
      await directory.create(recursive: true);
      final file = File(
        p.join(directory.path, 'do_builder-${backupStamp(DateTime.now())}.db'),
      );
      await file.writeAsBytes(encrypted, flush: true);
      await refreshTrash();
      return '密码库副本已保存到 restored 目录，关闭应用后可手动替换 do_builder.db';
    }

    final clear = BackupCipher.isEncryptedFile(encrypted)
        ? await _cipherFor().decryptFile(encrypted)
        : encrypted;

    final relative = entry.relativePath.endsWith('.dbb')
        ? entry.relativePath.substring(0, entry.relativePath.length - 4)
        : entry.relativePath;
    final localFile = safeLocalBackupFile(_dataDirectory, relative);
    final target = safeRemoteBackupPath(client.remoteRoot, '$relative.dbb');
    if (localFile == null || target == null) {
      throw const BackupException('回收站记录包含非法文件路径');
    }
    await writeBytesAtomically(localFile, clear);
    await client.movePath(from: entry.remotePath, to: target);

    final stat = await localFile.stat();
    _state.filesFor(ref.id)[relative] = BackupFileEntry(
      key: relative,
      hash: sha256Hex(clear),
      remotePath: target,
      size: clear.length,
      modifiedMs: stat.modified.millisecondsSinceEpoch,
      uploadedAt: DateTime.now(),
    );
    await _store.saveState();
    await refreshTrash();
    await refreshPending();
    return '已恢复 ${displayName(relative)}';
  }

  Future<void> deleteTrashEntry(BackupTrashEntry entry) async {
    final ref = _refById(entry.destinationId);
    if (ref == null || !ref.ready) {
      throw BackupException(_disabledDestinationMessage);
    }
    await _providerFor(ref).deletePaths([entry.remotePath]);
    _trashEntries = [
      for (final item in _trashEntries)
        if (item.remotePath != entry.remotePath ||
            item.destinationId != entry.destinationId)
          item,
    ];
    _trashCount = _trashEntries.length;
    _notify();
  }

  Future<void> emptyTrash() async {
    final refs = _enabledRefs.where((ref) => ref.ready).toList();
    if (refs.isEmpty) {
      throw BackupException(_disabledDestinationMessage);
    }
    for (final ref in refs) {
      final client = _providerFor(ref);
      final entries = await _trashManager(client, ref).collect();
      if (entries.isEmpty) {
        continue;
      }
      await client.deletePaths([for (final entry in entries) entry.remotePath]);
    }
    _trashEntries = const [];
    _trashCount = 0;
    _notify();
  }

  /// 整理回收站失败不能让整次备份失败，但也不能静默吞掉：否则回收站会
  /// 无声膨胀，用户只会看到「备份成功」和一堆莫名其妙的文件。
  Future<void> _trimTrash(
    BackupProvider client,
    BackupDestinationRef ref,
  ) async {
    try {
      await _trashManager(client, ref).enforceRetention(
        fileLimit: trashFileLimit,
        databaseLimit: trashDatabaseLimit,
      );
    } catch (error, stackTrace) {
      AppLogger.instance.warn(
        'Backup',
        '回收站整理失败：${ref.name}',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }

  BackupTrashManager _trashManagerFor(BackupDestinationRef ref) {
    return _trashManager(_providerFor(ref), ref);
  }

  BackupTrashManager _trashManager(
    BackupProvider client,
    BackupDestinationRef ref,
  ) {
    return BackupTrashManager(
      client: client,
      destinationId: ref.id,
      destinationName: ref.name,
      databaseRemotePath: databaseRemotePath,
    );
  }

  Future<Uint8List> _ensureInstallSalt() async {
    final existing = _state.salt;
    if (existing != null && existing.isNotEmpty) {
      try {
        final salt = base64Decode(existing);
        if (salt.length >= 8) {
          return Uint8List.fromList(salt);
        }
      } catch (_) {
        // 盐值损坏时重新生成。
      }
    }
    final salt = BackupCipher.generateSalt();
    _state.salt = base64Encode(salt);
    await _store.saveState();
    return salt;
  }

  Future<void> _resetDestinationState(String id) async {
    _state.destinations.remove(id);
    await _store.saveState();
    _summary = const BackupSummary();
    _items = const [];
    _pendingByDestination.remove(id);
    _pendingChanges = 0;
  }

  Future<String> _validateLocalPath(String rawPath) async {
    final value = rawPath.trim();
    if (value.isEmpty) {
      throw const BackupException('请选择本地备份目录');
    }
    final normalized = p.normalize(p.absolute(value));
    final dataDirectory = p.normalize(p.absolute(_dataDirectory.path));
    if (p.equals(normalized, dataDirectory) ||
        p.isWithin(dataDirectory, normalized) ||
        p.isWithin(normalized, dataDirectory)) {
      throw const BackupException('备份目录不能放在数据目录内，也不能包含数据目录');
    }

    final directory = Directory(normalized);
    try {
      await directory.create(recursive: true);
    } catch (error) {
      throw BackupException('无法创建备份目录：$error');
    }

    final probe = File(
      p.join(
        normalized,
        '.dbb-write-test-${DateTime.now().microsecondsSinceEpoch}',
      ),
    );
    try {
      await probe.writeAsString('ok', flush: true);
    } catch (error) {
      throw BackupException('备份目录不可写：$error');
    } finally {
      try {
        if (await probe.exists()) {
          await probe.delete();
        }
      } catch (_) {
        // 忽略清理失败。
      }
    }
    return normalized;
  }

  String _newDestinationId(String kind) {
    return '$kind-${DateTime.now().microsecondsSinceEpoch}-${_config.destinations.length}';
  }

  void _setDestinationLastSync(BackupDestinationRef ref, DateTime time) {
    _config = _config.updateDestination(
      ref.id,
      lastSyncAt: time,
      lastError: null,
    );
    _errors.remove(ref.id);
  }

  void _setDestinationError(BackupDestinationRef ref, String error) {
    _config = _config.updateDestination(ref.id, lastError: error);
  }

  String get _disabledDestinationMessage {
    if (!_config.hasEnabledDestination) {
      return '请先在「备份」中启用至少一个备份位置';
    }
    return '请先在「备份」中连接或启用可用的备份位置';
  }

  BackupCipher _cipherFor() {
    return _cipher ??= BackupCipher(_masterPassword);
  }

  BackupProvider _providerFor(BackupDestinationRef ref) {
    return _transport.providerFor(
      ref,
      _config,
      onConfigChanged: _handleProviderConfigChanged,
    );
  }

  Future<void> _handleProviderConfigChanged(BackupConfig updated) async {
    _config = updated;
    await _store.saveConfig();
    _notify();
  }

  void _setError(String message) {
    _error = message;
    _notify();
  }

  void _tickProgress(BackupSyncProgress progress) {
    if (progress.pending > 0) {
      progress.pending--;
    }
    progress.completed++;
    _reportSyncProgress();
    _notify();
  }

  void _notify() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  String _describe(Object error) {
    if (error is BackupException) {
      return error.message;
    }
    return '$error';
  }

  @override
  void dispose() {
    _disposed = true;
    _dirtyTimer?.cancel();
    _cipher?.clearCache();
    _transport.dispose();
    super.dispose();
  }
}
