import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

import '../../core/app_logger.dart';
import '../../core/atomic_file.dart';
import '../../models/chat_models.dart';
import 'chat_credentials_store.dart';

/// 账号里的一条工程（来自 Worker 的 `/api/me/inventory`）。
///
/// 与 `RemoteProject` 的区别：这是**账号级目录**，包含「本机没下载」的工程；
/// [presentTerminals] 是哪些设备已经下载了它（presence）。
class CloudProject {
  const CloudProject({
    required this.id,
    required this.name,
    this.remoteUrl = '',
    this.alias = '',
    this.group = '',
    this.groupId = '',
    this.cloneable = false,
    this.presentTerminals = const <String>{},
    this.sort = 0,
    this.updatedAt,
  });

  final String id;
  final String name;
  final String remoteUrl;
  final String alias;
  final String group;
  final String groupId;
  final int sort;
  final DateTime? updatedAt;

  /// 是否有远程地址；没有的工程无法在另一台设备上获取。
  final bool cloneable;

  /// 已下载该工程的终端 id 集合。
  final Set<String> presentTerminals;

  String get displayName => alias.trim().isNotEmpty ? alias.trim() : name;

  bool isPresentOn(String terminalId) =>
      terminalId.isNotEmpty && presentTerminals.contains(terminalId);

  static CloudProject? tryParse(Object? value) {
    if (value is! Map) {
      return null;
    }
    final map = Map<String, dynamic>.from(value);
    final id = map['id'];
    final name = map['name'];
    if (id is! String || id.isEmpty || name is! String || name.isEmpty) {
      return null;
    }
    final presence = <String>{};
    final rawPresence = map['presence'];
    if (rawPresence is List) {
      for (final item in rawPresence) {
        if (item is Map && item['present'] == true) {
          final terminalId = item['terminalId'];
          if (terminalId is String && terminalId.isNotEmpty) {
            presence.add(terminalId);
          }
        }
      }
    }
    final updated = map['updatedAt'];
    return CloudProject(
      id: id,
      name: name,
      remoteUrl: map['remoteUrl'] is String ? map['remoteUrl'] as String : '',
      alias: map['alias'] is String ? map['alias'] as String : '',
      group: map['grp'] is String ? map['grp'] as String : '',
      groupId: map['groupId'] is String ? map['groupId'] as String : '',
      cloneable: map['cloneable'] == true,
      presentTerminals: presence,
      sort: map['sort'] is num ? (map['sort'] as num).toInt() : 0,
      updatedAt: updated is num
          ? DateTime.fromMillisecondsSinceEpoch(updated.toInt())
          : null,
    );
  }
}

/// 账号里的一个工程分组（名字 + 顺序，允许空分组）。
class CloudProjectGroup {
  const CloudProjectGroup({
    required this.name,
    this.id = '',
    this.sort = 0,
    this.projectIds = const <String>[],
  });

  final String name;
  final String id;
  final int sort;
  final List<String> projectIds;

  static CloudProjectGroup? tryParse(Object? value) {
    if (value is! Map) {
      return null;
    }
    final rawName = value['name'];
    if (rawName is! String || rawName.trim().isEmpty) {
      return null;
    }
    final rawSort = value['sort'];
    final projectIds = <String>[];
    final rawProjects = value['projects'];
    if (rawProjects is List) {
      for (final item in rawProjects) {
        final id = item is Map ? item['id'] : null;
        if (id is String && id.isNotEmpty && !projectIds.contains(id)) {
          projectIds.add(id);
        }
      }
    }
    return CloudProjectGroup(
      name: rawName.trim(),
      id: value['id'] is String ? value['id'] as String : '',
      sort: rawSort is num ? rawSort.toInt() : 0,
      projectIds: projectIds,
    );
  }

  Map<String, Object?> toJson() => <String, Object?>{
    if (id.isNotEmpty) 'id': id,
    'name': name,
    'sort': sort,
    if (projectIds.isNotEmpty) 'projectIds': projectIds,
  };
}

/// 账号里允许调用的一个应用（来自 `/api/me/inventory` 的 `apps`）。
///
/// 账号层只表达「允许哪些应用」；是否安装、哪个平台支持由执行端自己探测。
class CloudApp {
  const CloudApp({required this.id, required this.enabled, this.updatedAt});

  final String id;
  final bool enabled;
  final DateTime? updatedAt;

  static CloudApp? tryParse(Object? value) {
    if (value is! Map) {
      return null;
    }
    final rawId = value['id'];
    if (rawId is! String || rawId.trim().isEmpty) {
      return null;
    }
    final updated = value['updatedAt'];
    return CloudApp(
      id: rawId.trim(),
      enabled: value['enabled'] == true,
      updatedAt: updated is num
          ? DateTime.fromMillisecondsSinceEpoch(updated.toInt())
          : null,
    );
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'enabled': enabled,
    if (updatedAt != null) 'updatedAt': updatedAt!.millisecondsSinceEpoch,
  };
}

/// 账号里登记的一个插件；当前只用于展示与后续同步。
class CloudPlugin {
  const CloudPlugin({
    required this.id,
    required this.enabled,
    this.installedVersion = '',
    this.source = '',
  });

  final String id;
  final bool enabled;
  final String installedVersion;
  final String source;

  static CloudPlugin? tryParse(Object? value) {
    if (value is! Map) {
      return null;
    }
    final rawId = value['id'];
    if (rawId is! String || rawId.trim().isEmpty) {
      return null;
    }
    return CloudPlugin(
      id: rawId.trim(),
      enabled: value['enabled'] == true,
      installedVersion: value['installedVersion'] is String
          ? value['installedVersion'] as String
          : '',
      source: value['source'] is String ? value['source'] as String : '',
    );
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'enabled': enabled,
    'installedVersion': installedVersion,
    'source': source,
  };
}

/// 一次清单快照。
class CloudInventory {
  const CloudInventory({
    required this.rev,
    required this.projects,
    this.projectGroups = const <CloudProjectGroup>[],
    this.apps = const <CloudApp>[],
    this.plugins = const <CloudPlugin>[],
    this.fetchedAt,
  });

  final int rev;
  final List<CloudProject> projects;

  /// 账号级分组（含空分组）；服务端旧版本没有该字段时为空。
  final List<CloudProjectGroup> projectGroups;

  /// 账号允许调用的应用；服务端旧版本没有该字段时为空。
  final List<CloudApp> apps;

  /// 账号登记的插件；当前只做透传，执行端暂不消费。
  final List<CloudPlugin> plugins;
  final DateTime? fetchedAt;

  /// 已启用的应用 id。
  Set<String> get enabledAppIds => <String>{
    for (final app in apps)
      if (app.enabled) app.id,
  };

  /// 显式停用的应用 id；缺省（清单里没有该行）= 启用。
  Set<String> get disabledAppIds => <String>{
    for (final app in apps)
      if (!app.enabled) app.id,
  };

  CloudApp? appById(String id) {
    for (final app in apps) {
      if (app.id == id) {
        return app;
      }
    }
    return null;
  }

  static CloudInventory? tryParse(Object? value) {
    if (value is! Map) {
      return null;
    }
    final map = Map<String, dynamic>.from(value);
    final projects = <CloudProject>[];
    final rawProjects = map['projects'];
    if (rawProjects is List) {
      for (final item in rawProjects) {
        final project = CloudProject.tryParse(item);
        if (project != null) {
          projects.add(project);
        }
      }
    }
    final groups = <CloudProjectGroup>[];
    final rawGroups = map['projectGroups'];
    if (rawGroups is List) {
      for (final item in rawGroups) {
        final group = CloudProjectGroup.tryParse(item);
        if (group != null) {
          groups.add(group);
        }
      }
    }
    for (var index = 0; index < groups.length; index++) {
      final group = groups[index];
      if (group.projectIds.isNotEmpty) {
        continue;
      }
      final members = <String>[
        for (final project in projects)
          if (project.groupId.isNotEmpty
              ? project.groupId == group.id
              : project.group == group.name)
            project.id,
      ];
      groups[index] = CloudProjectGroup(
        id: group.id,
        name: group.name,
        sort: group.sort,
        projectIds: members,
      );
    }
    final apps = <CloudApp>[];
    final rawApps = map['apps'];
    if (rawApps is List) {
      for (final item in rawApps) {
        final app = CloudApp.tryParse(item);
        if (app != null) {
          apps.add(app);
        }
      }
    }
    final plugins = <CloudPlugin>[];
    final rawPlugins = map['plugins'];
    if (rawPlugins is List) {
      for (final item in rawPlugins) {
        final plugin = CloudPlugin.tryParse(item);
        if (plugin != null) {
          plugins.add(plugin);
        }
      }
    }
    return CloudInventory(
      rev: map['rev'] is num ? (map['rev'] as num).toInt() : 0,
      projects: projects,
      projectGroups: groups,
      apps: apps,
      plugins: plugins,
      fetchedAt: map['fetchedAt'] is num
          ? DateTime.fromMillisecondsSinceEpoch(
              (map['fetchedAt'] as num).toInt(),
            )
          : null,
    );
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'rev': rev,
    'fetchedAt': (fetchedAt ?? DateTime.now()).millisecondsSinceEpoch,
    'projects': <Map<String, Object?>>[
      for (final project in projects)
        <String, Object?>{
          'id': project.id,
          'name': project.name,
          'remoteUrl': project.remoteUrl,
          'alias': project.alias,
          'grp': project.group,
          if (project.groupId.isNotEmpty) 'groupId': project.groupId,
          'sort': project.sort,
          'cloneable': project.cloneable,
          if (project.updatedAt != null)
            'updatedAt': project.updatedAt!.millisecondsSinceEpoch,
          'presence': <Map<String, Object?>>[
            for (final terminalId in project.presentTerminals)
              <String, Object?>{'terminalId': terminalId, 'present': true},
          ],
        },
    ],
    'projectGroups': <Map<String, Object?>>[
      for (final group in projectGroups) group.toJson(),
    ],
    'apps': <Map<String, Object?>>[for (final app in apps) app.toJson()],
    'plugins': <Map<String, Object?>>[
      for (final plugin in plugins) plugin.toJson(),
    ],
  };
}

/// 账号级清单的读取与缓存。
///
/// - 认证用**终端凭据**（`x-terminal-id` / `x-terminal-token`）：分身不需要登录；
/// - 结果缓存到 `<数据目录>/cloud_inventory.json`，断网时继续可用；
/// - 服务端还不支持账号（404）时返回 null，调用方退回旧的按终端注册表逻辑。
class InventoryService {
  InventoryService({
    required this.dataDirectory,
    http.Client? client,
    this.timeout = const Duration(seconds: 10),
  }) : _client = client ?? http.Client();

  final Directory dataDirectory;
  final http.Client _client;
  final Duration timeout;

  File get cacheFile =>
      File(p.join(dataDirectory.path, 'cloud_inventory.json'));

  CloudInventory? _cached;
  Future<CloudInventory?>? _inflight;

  /// 上次成功刷新的时刻：用来判断缓存还新不新。
  DateTime? _refreshedAt;

  CloudInventory? get cached => _cached;

  /// 读缓存；[refresh] 为 true 时再拉一次远端，失败仍返回缓存。
  ///
  /// [maxAge] 是「缓存保鲜期」：距上次刷新不到这个时长就直接用缓存，不再打网络。
  /// 反复打开新建对话框时用它兜住重复请求（每次开窗都拉一次清单太浪费）。
  Future<CloudInventory?> load({
    bool refresh = false,
    ChatCredentials? credentials,
    Duration maxAge = Duration.zero,
  }) async {
    _cached ??= await _readCache();
    if (!refresh) {
      return _cached;
    }
    final refreshedAt = _refreshedAt;
    if (maxAge > Duration.zero &&
        refreshedAt != null &&
        DateTime.now().difference(refreshedAt) < maxAge) {
      return _cached;
    }
    final existing = _inflight;
    if (existing != null) {
      return existing;
    }
    final future = _refresh(credentials);
    _inflight = future;
    try {
      return await future;
    } finally {
      _inflight = null;
    }
  }

  Future<CloudInventory?> _refresh(ChatCredentials? credentials) async {
    final creds =
        credentials ?? await ChatCredentialsStore(dataDirectory).read();
    if (creds == null) {
      return _cached;
    }
    final fetched = await fetch(creds);
    if (fetched == null) {
      return _cached;
    }
    _cached = fetched;
    _refreshedAt = DateTime.now();
    await _writeCache(fetched);
    return fetched;
  }

  /// 拉取一次清单；旧服务端（404）或凭据失效时返回 null。
  Future<CloudInventory?> fetch(ChatCredentials credentials) async {
    final base = credentials.httpBase;
    if (base.isEmpty) {
      return null;
    }
    try {
      final response = await _client
          .get(
            Uri.parse('$base/api/me/inventory'),
            headers: <String, String>{
              'x-terminal-id': credentials.terminalId,
              'x-terminal-token': credentials.token,
              'accept': 'application/json',
              'user-agent': 'LGroup/1.0',
            },
          )
          .timeout(timeout);
      if (response.statusCode == 404) {
        // 旧服务端还没有清单接口：静默退回旧逻辑。
        return null;
      }
      if (response.statusCode == 401) {
        AppLogger.instance.warn('Inventory', '清单接口凭据无效或已吊销');
        return null;
      }
      if (response.statusCode < 200 || response.statusCode >= 300) {
        AppLogger.instance.warn(
          'Inventory',
          '清单接口返回 HTTP ${response.statusCode}',
        );
        return null;
      }
      final decoded = jsonDecode(utf8.decode(response.bodyBytes));
      final inventory = CloudInventory.tryParse(decoded);
      if (inventory == null) {
        AppLogger.instance.warn('Inventory', '清单响应格式不正确');
      }
      return inventory;
    } on TimeoutException {
      AppLogger.instance.warn('Inventory', '清单接口超时');
      return null;
    } on SocketException catch (error) {
      AppLogger.instance.warn('Inventory', '清单接口网络错误：${error.message}');
      return null;
    } on http.ClientException catch (error) {
      AppLogger.instance.warn('Inventory', '清单接口请求失败：${error.message}');
      return null;
    } catch (error, stackTrace) {
      AppLogger.instance.warn(
        'Inventory',
        '读取账号清单失败',
        error: error,
        stackTrace: stackTrace,
      );
      return null;
    }
  }

  Future<CloudInventory?> _readCache() async {
    try {
      if (!await cacheFile.exists()) {
        return null;
      }
      final raw = await cacheFile.readAsString();
      if (raw.trim().isEmpty) {
        return null;
      }
      return CloudInventory.tryParse(jsonDecode(raw));
    } catch (error, stackTrace) {
      AppLogger.instance.warn(
        'Inventory',
        '读取清单缓存失败',
        error: error,
        stackTrace: stackTrace,
      );
      return null;
    }
  }

  Future<void> _writeCache(CloudInventory inventory) async {
    try {
      await dataDirectory.create(recursive: true);
      await writeStringAtomically(cacheFile, jsonEncode(inventory.toJson()));
    } catch (error, stackTrace) {
      AppLogger.instance.warn(
        'Inventory',
        '写清单缓存失败',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }

  void close() => _client.close();
}
