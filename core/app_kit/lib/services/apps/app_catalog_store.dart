import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:lgroup_app_core/app_core.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

import '../../core/app_logger.dart';
import '../chat/account_controller.dart';
import '../chat/account_service.dart';

/// 清单写入冲突时由 UI 决定保留哪些本机条目；返回 null 表示放弃本地改动。
typedef AppManifestConflictResolver = Future<Set<String>?> Function(
  AppManifestConflictException conflict,
);

/// 应用中心数据的运行时唯一入口：离线快照 + 服务端定义 + 账号清单。
///
/// - 离线快照来自 `assets/apps/snapshot.json`，随客户端分发；
/// - 登录后拉取服务端签名定义与账号清单，同 key 服务端覆盖快照；
/// - 「应用」页只展示 [subscribedApps]，应用中心展示 [library]；
/// - 所有写操作（订阅 / 取消）都走 [AppCenterController]，成功后通知界面。
class AppCatalogStore extends ChangeNotifier {
  AppCatalogStore({
    required this.dataDirectory,
    this.account,
    http.Client? httpClient,
    Future<String> Function()? loadSnapshot,
  }) : _httpClient = httpClient ?? http.Client(),
       _loadSnapshot = loadSnapshot ?? _loadBundledSnapshot {
    _accountKey = _accountKeyOf(account?.session);
    account?.addListener(_handleAccountChanged);
  }

  final Directory dataDirectory;
  final AccountController? account;
  final http.Client _httpClient;
  final Future<String> Function() _loadSnapshot;

  static const String _tag = 'AppCatalog';

  final Map<String, AppDefinition> _definitions = <String, AppDefinition>{};
  UserManifest _manifest = const UserManifest();
  AppCenterController? _controller;

  /// 便携包安装器：与 [AppCenterController] 共用同一份 store / cache 根目录。
  late final PortableAppInstaller _portableInstaller = PortableAppInstaller(
    storeRoot: p.join(dataDirectory.path, 'apps', 'store'),
    cacheRoot: p.join(dataDirectory.path, 'apps', 'cache'),
  );

  bool _loading = false;
  Future<void>? _inflight;
  String? _error;
  bool _disposed = false;
  String _accountKey = '';

  /// 当前可用的全部定义（含个人定义），`appId@version` → 定义。
  List<AppDefinition> get definitions =>
      List<AppDefinition>.unmodifiable(_definitions.values);

  /// 公共应用库可展示的公共库：离线快照 + 服务端公共定义，不含个人定义。
  List<AppDefinition> get library {
    final merged = <String, AppDefinition>{};
    for (final definition in _definitions.values) {
      if (definition.source != AppSource.personal) {
        merged[definition.key] = definition;
      }
    }
    final result = merged.values.toList();
    result.sort((a, b) {
      final byId = a.id.compareTo(b.id);
      return byId != 0 ? byId : AppVersion.compare(a.version, b.version);
    });
    return List<AppDefinition>.unmodifiable(result);
  }

  /// 图标网格用的公共库：按 appId 去重取最新版本，按名称排序。
  List<AppDefinition> get libraryLatest {
    final latest = <String, AppDefinition>{};
    for (final definition in library) {
      final current = latest[definition.id];
      if (current == null ||
          AppVersion.compare(definition.version, current.version) > 0) {
        latest[definition.id] = definition;
      }
    }
    final result = latest.values.toList();
    result.sort((a, b) {
      final byName = a.name.toLowerCase().compareTo(b.name.toLowerCase());
      return byName != 0 ? byName : a.id.compareTo(b.id);
    });
    return List<AppDefinition>.unmodifiable(result);
  }

  /// 内置 + 管理员公共 + 个人定义合并后的注册表（便携执行器注入环境用）。
  AppRegistry get registry => AppRegistry(
    builtin: <AppDefinition>[
      for (final definition in _definitions.values)
        if (definition.source == AppSource.builtin) definition,
    ],
    adminPublic: <AppDefinition>[
      for (final definition in _definitions.values)
        if (definition.source == AppSource.adminPublic) definition,
    ],
    personal: _manifest.personalDefinitions,
  );

  /// 当前主机的便携包安装器；安装态判定以它为准。
  PortableAppInstaller get portableInstaller => _portableInstaller;

  /// 当前主机是否有该应用的便携产物。
  AppArtifact? hostArtifactOf(AppDefinition definition) =>
      definition.artifactFor(hostPlatform, hostArch);

  /// 便携包是否已安装到数据目录的 store 下。
  bool isPortableInstalled(AppDefinition definition) =>
      _portableInstaller.readState(definition.id, definition.version) != null;

  /// 构造便携应用执行器：环境注入只认定义里声明的依赖。
  PortableAppExecutor buildPortableExecutor({PortableOpenRunner? openRunner}) {
    return PortableAppExecutor(
      environmentResolver: AppEnvironmentResolver(
        registry,
        _portableInstaller.storeRoot,
      ),
      installer: _portableInstaller,
      openRunner: openRunner,
    );
  }

  AppCenterController? get controller => _controller;

  /// 供应用中心页面按当前账号装配控制器；未登录返回 null。
  AppCenterController? buildController() => _buildController();

  /// 随客户端分发的离线快照定义，应用中心未登录时也能展示。
  List<AppDefinition> get offlineDefinitions => _snapshotDefinitions();

  UserManifest get manifest => _manifest;
  bool get loading => _loading;
  String? get error => _error;
  bool get canSubscribe => _controller != null;
  bool get signedIn => account?.signedIn == true;

  /// 当前账号已订阅的定义（按清单顺序，找不到定义的条目跳过）。
  List<AppDefinition> get subscribedDefinitions {
    final result = <AppDefinition>[];
    final seen = <String>{};
    for (final entry in _manifest.entries) {
      final definition = _resolve(entry.appId, entry.version);
      if (definition == null) {
        continue;
      }
      if (seen.add(definition.key)) {
        result.add(definition);
      }
    }
    return List<AppDefinition>.unmodifiable(result);
  }

  /// 当前账号已订阅应用的运行时视图，供安装检测、调用与页面使用。
  List<ManagedApp> get subscribedApps => <ManagedApp>[
    for (final definition in subscribedDefinitions) managedAppView(definition),
  ];

  bool isSubscribed(String appId) =>
      _manifest.entries.any((entry) => entry.appId == appId.trim());

  ManagedApp? appById(String appId) {
    final id = appId.trim();
    if (id.isEmpty) {
      return null;
    }
    for (final app in subscribedApps) {
      if (app.id == id) {
        return app;
      }
    }
    return null;
  }

  String instructionsFor(String appId) {
    final id = appId.trim();
    for (final definition in _definitions.values) {
      if (definition.id == id) {
        return definition.instructions;
      }
    }
    return '';
  }

  AppDefinition? definitionOf(String appId) {
    final id = appId.trim();
    final subscribed = _resolve(id, '');
    if (subscribed != null) {
      return subscribed;
    }
    AppDefinition? latest;
    for (final definition in _definitions.values) {
      if (definition.id != id) {
        continue;
      }
      if (latest == null ||
          AppVersion.compare(definition.version, latest.version) > 0) {
        latest = definition;
      }
    }
    return latest;
  }

  /// 加载快照、缓存与远端数据；并发调用复用同一次加载。
  Future<void> load({bool refresh = false}) {
    final existing = _inflight;
    if (existing != null) {
      return existing;
    }
    final future = _load(refresh: refresh);
    _inflight = future;
    return future.whenComplete(() => _inflight = null);
  }

  Future<void> _load({required bool refresh}) async {
    _loading = true;
    _error = null;
    _notify();
    try {
      await _loadOffline();
      _manifest = await _readManifestCache() ?? const UserManifest();
      _rebuildDefinitions();
      _notify();
      await _loadRemote(refresh: refresh);
    } catch (error, stackTrace) {
      _error = '$error';
      AppLogger.instance.warn(
        _tag,
        '加载应用目录失败',
        error: error,
        stackTrace: stackTrace,
      );
    } finally {
      _loading = false;
      _notify();
    }
  }

  Future<void> _loadOffline() async {
    _definitions.clear();
    final raw = await _loadSnapshot();
    final snapshot = _parseDefinitions(raw, '离线快照');
    for (final definition in snapshot) {
      _definitions[definition.key] = definition;
    }
    for (final definition in await _readCatalogCache()) {
      _definitions.putIfAbsent(definition.key, () => definition);
    }
  }

  Future<void> _loadRemote({required bool refresh}) async {
    final controller = _buildController();
    _controller = controller;
    if (controller == null) {
      return;
    }
    await controller.load();
    if (_controller != controller) {
      return;
    }
    _manifest = controller.manifest;
    _rebuildDefinitions();
    for (final definition in controller.registry.definitions) {
      _definitions[definition.key] = definition;
    }
    await _writeCatalogCache();
    await _writeManifestCache(_manifest);
    _error = controller.catalogError ?? controller.manifestError;
    _notify();
  }

  void _rebuildDefinitions() {
    // 快照和缓存已经放进 _definitions；这里只保证账号个人定义也可见。
    for (final definition in _manifest.personalDefinitions) {
      _definitions[definition.key] = definition;
    }
  }

  AppCenterController? _buildController() {
    final current = account;
    final session = current?.session;
    final serverUrl = session?.serverUrl ?? current?.serverUrl ?? '';
    final token = session?.access ?? '';
    if (serverUrl.isEmpty || token.isEmpty) {
      return null;
    }
    return AppCenterController(
      catalogClient: AppCatalogClient(
        baseUrl: serverUrl,
        httpClient: _httpClient,
        bearerToken: token,
      ),
      manifestService: AppManifestService(
        baseUrl: serverUrl,
        httpClient: _httpClient,
        bearerToken: token,
        cacheFilePath: _manifestCachePath,
      ),
      installer: _portableInstaller,
      offlineDefinitions: _snapshotDefinitions(),
      platform: hostPlatform,
      arch: hostArch,
    );
  }

  List<AppDefinition> _snapshotDefinitions() => <AppDefinition>[
    for (final definition in _definitions.values)
      if (definition.source == AppSource.builtin) definition,
  ];

  /// 订阅一个应用并立即写回账号清单。
  ///
  /// 服务端 revision 前进时抛 [AppManifestConflictException]；调用方可用
  /// [resolveConflict] 决定保留哪些本机条目，返回 null 视为放弃本地改动。
  Future<bool> subscribeAndSave(
    AppDefinition definition, {
    UpdatePolicy policy = UpdatePolicy.pinned,
    AppManifestConflictResolver? resolveConflict,
  }) {
    return _saveMutation(
      (controller) => controller.subscribe(
        definition.id,
        definition.version,
        policy: policy,
      ),
      notSignedIn: '请先登录账号，再订阅应用',
      resolveConflict: resolveConflict,
    );
  }

  /// 取消订阅并立即写回账号清单；冲突处理与 [subscribeAndSave] 一致。
  Future<bool> unsubscribeAndSave(
    String appId, {
    AppManifestConflictResolver? resolveConflict,
  }) {
    return _saveMutation(
      (controller) => controller.unsubscribe(appId),
      notSignedIn: '请先登录账号，再修改订阅',
      resolveConflict: resolveConflict,
    );
  }

  Future<bool> _saveMutation(
    UserManifest Function(AppCenterController controller) mutate, {
    required String notSignedIn,
    AppManifestConflictResolver? resolveConflict,
  }) async {
    final controller = _controller;
    if (controller == null) {
      throw AppCatalogStoreException(notSignedIn);
    }
    mutate(controller);
    try {
      _manifest = await controller.save();
    } on AppManifestConflictException catch (conflict) {
      if (resolveConflict == null) {
        rethrow;
      }
      final keepLocal = await resolveConflict(conflict);
      if (keepLocal == null) {
        // 用户取消：丢掉本地改动，重新拉服务端清单。
        await controller.load();
        _manifest = controller.manifest;
        _rebuildDefinitions();
        _notify();
        return false;
      }
      final resolved = mergeManifestConflict(
        local: conflict.local,
        remote: conflict.remote,
        keepLocalApps: keepLocal,
      );
      _manifest = await controller.saveResolved(resolved);
    }
    _rebuildDefinitions();
    _notify();
    return true;
  }

  AppDefinition? _resolve(String appId, String version) {
    final id = appId.trim();
    final exactVersion = version.trim();
    if (exactVersion.isNotEmpty) {
      final exact = _definitions['$id@$exactVersion'];
      if (exact != null) {
        return exact;
      }
    }
    AppDefinition? latest;
    for (final definition in _definitions.values) {
      if (definition.id != id) {
        continue;
      }
      if (latest == null ||
          AppVersion.compare(definition.version, latest.version) > 0) {
        latest = definition;
      }
    }
    return latest;
  }

  String get _manifestCachePath =>
      p.join(dataDirectory.path, 'apps', 'manifest.json');

  String get _catalogCachePath =>
      p.join(dataDirectory.path, 'apps', 'catalog_cache.json');

  Future<List<AppDefinition>> _readCatalogCache() async {
    try {
      final file = File(_catalogCachePath);
      if (!await file.exists()) {
        return const <AppDefinition>[];
      }
      return _parseDefinitions(await file.readAsString(), '目录缓存');
    } catch (error, stackTrace) {
      AppLogger.instance.warn(
        _tag,
        '读取目录缓存失败',
        error: error,
        stackTrace: stackTrace,
      );
      return const <AppDefinition>[];
    }
  }

  Future<void> _writeCatalogCache() async {
    try {
      final file = File(_catalogCachePath);
      await file.parent.create(recursive: true);
      await file.writeAsString(
        jsonEncode(<String, dynamic>{
          'revision': 1,
          'apps': <Map<String, dynamic>>[
            for (final definition in _definitions.values)
              if (definition.source != AppSource.personal) definition.toJson(),
          ],
        }),
        flush: true,
      );
    } catch (error, stackTrace) {
      AppLogger.instance.warn(
        _tag,
        '写入目录缓存失败',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }

  Future<UserManifest?> _readManifestCache() async {
    try {
      final service = AppManifestService(
        baseUrl: '',
        httpClient: _httpClient,
        cacheFilePath: _manifestCachePath,
      );
      return await service.readCache();
    } catch (_) {
      return null;
    }
  }

  Future<void> _writeManifestCache(UserManifest manifest) async {
    try {
      final service = AppManifestService(
        baseUrl: '',
        httpClient: _httpClient,
        cacheFilePath: _manifestCachePath,
      );
      await service.writeCache(manifest);
    } catch (error, stackTrace) {
      AppLogger.instance.warn(
        _tag,
        '写入清单缓存失败',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }

  List<AppDefinition> _parseDefinitions(String raw, String source) {
    try {
      final decoded = jsonDecode(raw);
      final apps = decoded is Map ? decoded['apps'] : decoded;
      if (apps is! List) {
        return const <AppDefinition>[];
      }
      final result = <AppDefinition>[];
      for (final item in apps) {
        final definition = AppDefinition.tryParse(item);
        if (definition != null) {
          result.add(definition);
        }
      }
      return result;
    } catch (error, stackTrace) {
      AppLogger.instance.warn(
        _tag,
        '解析$source失败',
        error: error,
        stackTrace: stackTrace,
      );
      return const <AppDefinition>[];
    }
  }

  static String _accountKeyOf(AccountSession? session) {
    if (session == null) {
      return '';
    }
    return '${session.serverUrl}|${session.user.id}';
  }

  void _handleAccountChanged() {
    if (_disposed) {
      return;
    }
    // AccountController 会把聊天室设备/主题/控制权变化等账号级数据通知一并
    // 往上冒；应用目录只随「登录身份（serverUrl + userId）」变化重载，避免
    // 聊天噪声触发目录重载并级联到设备档案重报/断线重连。
    final nextKey = _accountKeyOf(account?.session);
    if (nextKey == _accountKey) {
      return;
    }
    _accountKey = nextKey;
    unawaited(load(refresh: true));
  }

  void _notify() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  /// 当前主机的产物平台 id（`windows` / `macos` / `linux`）。
  String get hostPlatform {
    if (Platform.isMacOS) {
      return AppArtifactTargets.macos;
    }
    if (Platform.isLinux) {
      return AppArtifactTargets.linux;
    }
    return AppArtifactTargets.windows;
  }

  /// 当前主机架构 id（`x64` / `arm64`）。
  String get hostArch =>
      Abi.current().toString().toLowerCase().contains('arm64')
      ? AppArtifactTargets.arm64
      : AppArtifactTargets.x64;

  @override
  void dispose() {
    _disposed = true;
    if (identical(AppCatalogRegistry.current, this)) {
      AppCatalogRegistry.current = null;
    }
    account?.removeListener(_handleAccountChanged);
    _httpClient.close();
    super.dispose();
  }

  static Future<String> _loadBundledSnapshot() =>
      rootBundle.loadString('assets/apps/snapshot.json');
}

/// 当前进程生效的应用目录实例。
///
/// `main.dart` 里构造的机器人能力、调用服务与常驻代理比 Flutter 组件树更早，
/// 通过这个入口惰性读取组合根创建的唯一 [AppCatalogStore]，避免再建第二份目录。
abstract final class AppCatalogRegistry {
  static AppCatalogStore? current;
}

/// 应用目录服务的可读失败原因，供 UI 直接展示。
class AppCatalogStoreException implements Exception {
  const AppCatalogStoreException(this.reason);

  final String reason;

  @override
  String toString() => reason;
}
