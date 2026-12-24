import 'dart:io';

import 'package:flutter/foundation.dart';

import 'server_manager_client.dart';
import 'services_config.dart';

/// 一个受 `server-manager` 托管的部署（Go + SQLite 应用）。
///
/// 字段来自 CLI `apps list --json` 的 `data[]`，未识别的字段忽略。
class ServiceApp {
  const ServiceApp({
    required this.id,
    required this.name,
    required this.currentVersion,
    required this.manifestVersion,
    required this.unit,
  });

  final String id;
  final String name;
  final String currentVersion;
  final String manifestVersion;
  final String unit;

  factory ServiceApp.fromRow(Map<String, Object?> row) => ServiceApp(
    id: '${row['id'] ?? ''}'.trim(),
    name: '${row['name'] ?? ''}'.trim(),
    currentVersion: '${row['currentVersion'] ?? ''}'.trim(),
    manifestVersion: '${row['manifestVersion'] ?? ''}'.trim(),
    unit: '${row['unit'] ?? ''}'.trim(),
  );
}

/// 「服务」功能的状态与 SSH 操作。
///
/// 只做桌面主终端可用的远端生命周期操作（部署/启停/回滚/日志/健康）；
/// 移动端不接 SSH，只读视图是后续阶段的事。所有命令都走固定 CLI，
/// 由 [ServerManagerClient] 拼装，不接受任意命令。
class ServicesController extends ChangeNotifier {
  ServicesController({required this.dataDirectory, this.runner});

  final Directory dataDirectory;
  final ServerManagerProcessRunner? runner;

  ServicesConfigStore get _store => ServicesConfigStore(dataDirectory);

  ServicesConfig _config = const ServicesConfig();
  bool _loaded = false;

  ServicesConfig get config => _config;
  List<ServiceServer> get servers => _config.servers;
  bool get enabled => _config.enabled;
  bool get loaded => _loaded;

  ServiceServer? serverById(String id) {
    for (final server in _config.servers) {
      if (server.id == id) {
        return server;
      }
    }
    return null;
  }

  Future<void> load() async {
    _config = await _store.load();
    _loaded = true;
    notifyListeners();
  }

  ServerManagerClient _client(ServiceServer server) =>
      ServerManagerClient(config: server.toClientConfig(), runner: runner);

  Future<void> _persist(ServicesConfig next) async {
    _config = next;
    await _store.save(_config);
    notifyListeners();
  }

  Future<void> addServer(ServiceServer server) {
    final next = <ServiceServer>[..._config.servers, server];
    return _persist(_config.copyWith(servers: List.unmodifiable(next)));
  }

  Future<void> updateServer(ServiceServer server) {
    final next = <ServiceServer>[
      for (final item in _config.servers)
        if (item.id == server.id) server else item,
    ];
    return _persist(_config.copyWith(servers: List.unmodifiable(next)));
  }

  Future<void> removeServer(String id) {
    final next = <ServiceServer>[
      for (final item in _config.servers)
        if (item.id != id) item,
    ];
    return _persist(_config.copyWith(servers: List.unmodifiable(next)));
  }

  /// 探测远端 CLI 是否可用，返回远端版本号。
  Future<String> testConnection(ServiceServer server) async {
    final result = await _client(server).version();
    return '${result['version'] ?? ''}'.trim();
  }

  Future<Map<String, Object?>> env(ServiceServer server) async {
    final result = await _client(server).env();
    final data = result['data'];
    if (data is Map) {
      return <String, Object?>{
        for (final entry in data.entries) '${entry.key}': entry.value,
      };
    }
    return const <String, Object?>{};
  }

  Future<List<ServiceApp>> listApps(ServiceServer server) async {
    final result = await _client(server).listApps();
    final data = result['data'];
    final apps = <ServiceApp>[];
    if (data is List) {
      for (final item in data) {
        if (item is Map) {
          apps.add(
            ServiceApp.fromRow(<String, Object?>{
              for (final entry in item.entries) '${entry.key}': entry.value,
            }),
          );
        }
      }
    }
    return List<ServiceApp>.unmodifiable(apps);
  }

  /// 部署或升级：`apps deploy <id> [--version x] --json`。
  Future<Map<String, dynamic>> deploy(
    ServiceServer server,
    String appId, {
    String version = '',
  }) => _client(server).deploy(appId, version: version);

  Future<Map<String, dynamic>> start(ServiceServer server, String appId) =>
      _client(server).start(appId);

  Future<Map<String, dynamic>> stop(ServiceServer server, String appId) =>
      _client(server).stop(appId);

  Future<Map<String, dynamic>> restart(ServiceServer server, String appId) =>
      _client(server).restart(appId);

  Future<Map<String, dynamic>> rollback(ServiceServer server, String appId) =>
      _client(server).rollback(appId);

  Future<Map<String, dynamic>> health(ServiceServer server, String appId) =>
      _client(server).health(appId);

  Future<Map<String, dynamic>> logs(
    ServiceServer server,
    String appId, {
    int lines = 200,
  }) => _client(server).logs(appId, lines: lines);
}
