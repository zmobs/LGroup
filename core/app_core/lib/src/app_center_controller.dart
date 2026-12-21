/// 应用中心的编排层（P4）：把 P0–P3 的零散能力串成界面可直接调用的接口。
///
/// 职责边界：
/// - 拉公共目录（验签）+ 拉账号清单，组装成动态 [AppRegistry]；
/// - 用 [DependencyResolver] 把账号清单解析成可预览的 [InstallPlan]；
/// - 订阅 / 取消订阅，只改内存中的 [manifest]，落盘由 [save] 显式触发；
/// - 逐项安装并隔离失败：单项出错不影响其它项，全部留痕在 [installLog]。
///
/// 这里不碰 Flutter、不发通知、不做二次确认——那些都在 UI 层。所有方法都能在
/// 临时目录 + MockClient 下离线单测。
library;

import 'app_catalog_client.dart';
import 'app_center_exception.dart';
import 'app_definition.dart';
import 'app_manifest_service.dart';
import 'app_manifest_sync.dart';
import 'app_registry.dart';
import 'dependency_resolver.dart';
import 'install_plan.dart';
import 'portable_app_installer.dart';
import 'user_manifest.dart';

/// 单项安装的结果；失败项保留 [reason]，不会中断同批其它项。
class AppInstallOutcome {
  const AppInstallOutcome._({
    required this.definition,
    required this.ok,
    required this.message,
    this.state,
  });

  final AppDefinition definition;
  final bool ok;
  final String message;
  final InstallState? state;

  String get key => definition.key;

  factory AppInstallOutcome.success(
    AppDefinition definition,
    InstallState state,
  ) {
    return AppInstallOutcome._(
      definition: definition,
      ok: true,
      message: '已安装 ${definition.key}',
      state: state,
    );
  }

  factory AppInstallOutcome.skipped(AppDefinition definition) {
    return AppInstallOutcome._(
      definition: definition,
      ok: true,
      message: '${definition.key} 已安装，跳过',
      state: null,
    );
  }

  factory AppInstallOutcome.failure(AppDefinition definition, Object error) {
    return AppInstallOutcome._(
      definition: definition,
      ok: false,
      message: '$error',
      state: null,
    );
  }
}

/// 公共应用库里的一条展示项：定义 + 是否已从目录下架。
class LibraryEntry {
  const LibraryEntry({required this.definition, this.revokedReason = ''});

  final AppDefinition definition;
  final String revokedReason;

  bool get revoked => revokedReason.isNotEmpty;
}

/// 应用中心编排器。
class AppCenterController {
  AppCenterController({
    required this.catalogClient,
    required this.manifestService,
    required this.installer,
    this.offlineDefinitions = const <AppDefinition>[],
    required this.platform,
    required this.arch,
  });

  final AppCatalogClient catalogClient;
  final AppManifestService manifestService;
  final PortableAppInstaller installer;

  /// 随客户端分发的离线快照定义；与服务端公共定义合并后进入注册表。
  final List<AppDefinition> offlineDefinitions;
  final String platform;
  final String arch;

  /// 已验签的公共定义，`appId@version` → 定义。
  final Map<String, AppDefinition> _publicDefinitions =
      <String, AppDefinition>{};

  /// 公共目录下架说明，`appId@version` → 原因。
  final Map<String, String> _revoked = <String, String>{};

  AppCatalogSnapshot _catalog = const AppCatalogSnapshot();
  UserManifest _manifest = const UserManifest();
  int _baseRevision = 0;

  /// 一次 load 的拉取状态；null 表示尚未拉取。
  String? catalogError;
  String? manifestError;
  bool manifestFromCache = false;

  final List<String> _installLog = <String>[];

  AppCatalogSnapshot get catalog => _catalog;
  UserManifest get manifest => _manifest;
  int get baseRevision => _baseRevision;
  List<String> get installLog => List<String>.unmodifiable(_installLog);

  /// 离线快照 + 管理员公共 + 个人定义合并后的动态注册表。
  AppRegistry get registry => AppRegistry(
    builtin: offlineDefinitions,
    adminPublic: _publicDefinitions.values,
    personal: _manifest.personalDefinitions,
  );

  /// 公共应用库的可展示条目：离线快照 + 已验签的公共定义，同 key 后者覆盖前者。
  List<LibraryEntry> get library {
    final merged = <String, AppDefinition>{};
    final reason = <String, String>{};
    for (final definition in offlineDefinitions) {
      merged[definition.key] = definition;
    }
    for (final definition in _publicDefinitions.values) {
      merged[definition.key] = definition;
    }
    reason.addAll(_revoked);
    final result = <LibraryEntry>[
      for (final definition in merged.values)
        LibraryEntry(
          definition: definition,
          revokedReason: reason[definition.key] ?? '',
        ),
    ];
    result.sort((a, b) {
      final byId = a.definition.id.compareTo(b.definition.id);
      return byId != 0
          ? byId
          : a.definition.version.compareTo(b.definition.version);
    });
    return List<LibraryEntry>.unmodifiable(result);
  }

  /// 一次性拉公共目录与账号清单；两者互不拖累，各自记录错误。
  Future<void> load() async {
    catalogError = null;
    manifestError = null;
    manifestFromCache = false;
    _publicDefinitions.clear();
    _revoked.clear();
    try {
      await _loadCatalog();
    } on AppCatalogException catch (error) {
      catalogError = error.reason;
    }
    try {
      await _loadManifest();
    } on AppManifestException catch (error) {
      manifestError = error.reason;
    }
  }

  Future<void> _loadCatalog() async {
    final snapshot = await catalogClient.fetchCatalog();
    _catalog = snapshot;
    for (final revocation in snapshot.revocations) {
      _revoked['${revocation.appId}@${revocation.version}'] = revocation.reason;
    }
    for (final entry in snapshot.apps) {
      for (final version in entry.versions) {
        final key = '${entry.id}@$version';
        if (_revoked.containsKey(key)) {
          continue;
        }
        try {
          final signed = await catalogClient.fetchDefinition(entry.id, version);
          if (signed.revoked) {
            _revoked[key] = signed.revokedReason.isNotEmpty
                ? signed.revokedReason
                : '已下架';
            continue;
          }
          _publicDefinitions[key] = signed.definition;
        } on AppCatalogException {
          // 单个定义损坏 / 验签失败不影响其它应用，目录页会标“不可用”。
          _revoked.putIfAbsent(key, () => '定义不可用（验签失败或已下架）');
        }
      }
    }
  }

  Future<void> _loadManifest() async {
    final result = await manifestService.fetch();
    _manifest = result.manifest;
    _baseRevision = result.revision;
    manifestFromCache = result.fromCache;
  }

  /// 当前账号清单解析出的安装计划。
  ///
  /// 已安装状态既看 lock 快照，也扫当前平台全部定义：新设备第一次重建时
  /// lock 为空，但本机可能已经装过，避免把已安装项误报成「待装」。
  InstallPlan buildPlan() {
    // 每次按最新来源合并注册表，避免构造时冻结导致公共/个人定义解析不到。
    final resolver = DependencyResolver(registry);
    return resolver.resolve(
      _manifest.entries,
      platform: platform,
      arch: arch,
      installed: _installedStates(),
    );
  }

  /// 只解析指定应用的安装计划（含依赖闭包），供图标网格的详情弹窗使用。
  ///
  /// 与 [buildPlan] 的区别是不读账号清单：未订阅的应用也能先算出「装它要带
  /// 哪些依赖」，订阅动作由 UI 在安装前单独确认。
  InstallPlan planForApps(Iterable<String> appIds) {
    final entries = <UserAppEntry>[];
    final seen = <String>{};
    final current = registry;
    for (final raw in appIds) {
      final id = raw.trim();
      if (id.isEmpty || !seen.add(id)) {
        continue;
      }
      final definition = current.latest(id);
      if (definition == null) {
        continue;
      }
      entries.add(
        UserAppEntry(appId: definition.id, version: definition.version),
      );
    }
    final resolver = DependencyResolver(current);
    return resolver.resolve(
      entries,
      platform: platform,
      arch: arch,
      installed: _installedStates(),
    );
  }

  /// 扫描本机已安装的便携应用（lock + 注册表里所有版本）。
  List<InstallState> _installedStates() {
    final installed = <InstallState>[];
    final seen = <String>{};
    void collect(String appId, String version) {
      final key = '$appId@$version';
      if (!seen.add(key)) {
        return;
      }
      final state = installer.readState(appId, version);
      if (state != null) {
        installed.add(state);
      }
    }

    for (final entry in _manifest.lock.entries) {
      for (final version in entry.value) {
        collect(entry.key, version);
      }
    }
    for (final definition in registry.definitions) {
      if (definition.artifactFor(platform, arch) != null) {
        collect(definition.id, definition.version);
      }
    }
    return installed;
  }

  /// 计算把某份计划落进账号 lock 后的新清单（不写库、不落盘）。
  UserManifest lockFrom(InstallPlan plan) {
    return UserManifest(
      revision: _manifest.revision,
      entries: _manifest.entries,
      personalDefinitions: _manifest.personalDefinitions,
      lock: mergeLocks(_manifest.lock, plan.lock),
    );
  }

  /// 订阅一个公共应用；重复订阅同 key 不产生重复条目。
  UserManifest subscribe(
    String appId,
    String version, {
    UpdatePolicy policy = UpdatePolicy.pinned,
  }) {
    final entry = UserAppEntry(appId: appId, version: version, policy: policy);
    if (_manifest.entries.any(
      (item) => item.appId == appId && item.version == version,
    )) {
      return _manifest;
    }
    return _withEntries(<UserAppEntry>[..._manifest.entries, entry]);
  }

  /// 取消订阅；同时移除该应用对应的个人定义（若有）。
  UserManifest unsubscribe(String appId) {
    return UserManifest(
      revision: _manifest.revision,
      entries: <UserAppEntry>[
        for (final entry in _manifest.entries)
          if (entry.appId != appId) entry,
      ],
      personalDefinitions: <AppDefinition>[
        for (final definition in _manifest.personalDefinitions)
          if (definition.id != appId) definition,
      ],
      lock: <String, List<String>>{
        for (final item in _manifest.lock.entries)
          if (item.key != appId) item.key: item.value,
      },
    );
  }

  UserManifest _withEntries(List<UserAppEntry> entries) {
    _manifest = UserManifest(
      revision: _manifest.revision,
      entries: List<UserAppEntry>.unmodifiable(entries),
      personalDefinitions: _manifest.personalDefinitions,
      lock: _manifest.lock,
    );
    return _manifest;
  }

  /// 把当前内存清单写回服务端；成功后同步 revision。
  ///
  /// 冲突时抛 [AppManifestConflictException]，由 UI 用 diff 让用户选保留项。
  Future<UserManifest> save() async {
    final saved = await manifestService.save(
      _manifest,
      baseRevision: _baseRevision,
    );
    _manifest = saved;
    _baseRevision = saved.revision;
    return saved;
  }

  /// 用冲突 diff 的结果覆盖本地清单后重试写入。
  Future<UserManifest> saveResolved(UserManifest resolved) async {
    _manifest = resolved;
    return save();
  }

  void _log(String message) {
    _installLog.add(message);
    if (_installLog.length > 200) {
      _installLog.removeAt(0);
    }
  }

  /// 安装单个应用；已装同 sha256 时跳过，失败只记录不抛出。
  Future<AppInstallOutcome> installOne(AppDefinition definition) async {
    final existing = installer.readState(definition.id, definition.version);
    if (existing != null) {
      _log('跳过 ${definition.key}：已安装');
      return AppInstallOutcome.skipped(definition);
    }
    _log('开始安装 ${definition.key}');
    try {
      final state = await installer.install(
        definition,
        platform: platform,
        arch: arch,
        onProgress: (phase, done, total) {
          if (phase == 'commit') {
            _log('${definition.key} 写入完成');
          }
        },
      );
      _log('完成安装 ${definition.key}');
      return AppInstallOutcome.success(definition, state);
    } catch (error) {
      _log('安装失败 ${definition.key}：$error');
      return AppInstallOutcome.failure(definition, error);
    }
  }

  /// 按计划拓扑顺序逐项安装；失败项隔离，成功项保留在返回值里。
  ///
  /// [shouldInstall] 让 UI 做逐项勾选 / 批量确认；返回 null 表示全装。
  /// [onEach] 在每项完成后回调，便于刷新进度。
  Future<List<AppInstallOutcome>> installPlan(
    InstallPlan plan, {
    bool Function(AppDefinition)? shouldInstall,
    void Function(AppInstallOutcome)? onEach,
  }) async {
    final outcomes = <AppInstallOutcome>[];
    for (final definition in plan.ordered) {
      if (shouldInstall != null && !shouldInstall(definition)) {
        continue;
      }
      final outcome = await installOne(definition);
      outcomes.add(outcome);
      onEach?.call(outcome);
    }
    return List<AppInstallOutcome>.unmodifiable(outcomes);
  }

  /// 安装后把计划 lock 并入账号清单并写回服务端。
  Future<UserManifest> commitPlanLock(InstallPlan plan) async {
    _manifest = lockFrom(plan);
    return save();
  }

  /// 只把成功的单项安装并入 lock 并写回服务端。
  ///
  /// 弹窗按单个应用安装时用这个：失败项不进 lock，避免下次重建误以为装过。
  Future<UserManifest> commitOutcomes(
    Iterable<AppInstallOutcome> outcomes,
  ) async {
    final lock = <String, List<String>>{
      for (final outcome in outcomes)
        if (outcome.ok)
          outcome.definition.id: <String>[outcome.definition.version],
    };
    if (lock.isEmpty) {
      return _manifest;
    }
    _manifest = UserManifest(
      revision: _manifest.revision,
      entries: _manifest.entries,
      personalDefinitions: _manifest.personalDefinitions,
      lock: mergeLocks(_manifest.lock, lock),
    );
    return save();
  }
}
