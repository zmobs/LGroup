import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../../core/app_logger.dart';
import '../../core/atomic_file.dart';
import 'server_manager_config.dart';

/// 一台远端服务器的 SSH 连接信息。
///
/// 只存非敏感信息：SSH 私钥只保存路径，不保存密钥内容；口令不落盘。
/// 服务器侧通过已有的 `server-manager` CLI 管理部署，不开放公网管理 API。
class ServiceServer {
  const ServiceServer({
    required this.id,
    required this.name,
    required this.host,
    this.port = 22,
    required this.user,
    this.identityFile = '',
    this.remoteBinary = '/usr/local/bin/server-manager',
    this.knownHostsFile = '',
  });

  /// 稳定标识；列表、选中态与操作都按它关联，不看下标。
  final String id;

  /// 展示名（默认 `user@host`）。
  final String name;

  final String host;
  final int port;
  final String user;

  /// SSH 私钥路径；留空时走 ssh-agent。
  final String identityFile;

  /// 远端 `server-manager` 可执行文件绝对路径。
  final String remoteBinary;

  /// known_hosts 文件路径；留空时用 ssh 默认位置。
  final String knownHostsFile;

  bool get isValid =>
      host.trim().isNotEmpty &&
      user.trim().isNotEmpty &&
      port >= 1 &&
      port <= 65535 &&
      remoteBinary.trim().startsWith('/');

  String get endpoint => '$user@$host:$port';

  /// 转成单机客户端配置，复用已有的 [ServerManagerClient]。
  ServerManagerConfig toClientConfig() => ServerManagerConfig(
    host: host,
    port: port,
    user: user,
    identityFile: identityFile,
    remoteBinary: remoteBinary,
    knownHostsFile: knownHostsFile,
  );

  ServiceServer copyWith({
    String? name,
    String? host,
    int? port,
    String? user,
    String? identityFile,
    String? remoteBinary,
    String? knownHostsFile,
  }) {
    return ServiceServer(
      id: id,
      name: name ?? this.name,
      host: host ?? this.host,
      port: port ?? this.port,
      user: user ?? this.user,
      identityFile: identityFile ?? this.identityFile,
      remoteBinary: remoteBinary ?? this.remoteBinary,
      knownHostsFile: knownHostsFile ?? this.knownHostsFile,
    );
  }

  factory ServiceServer.fromJson(Map<String, dynamic> json) {
    final host = '${json['host'] ?? ''}'.trim();
    final user = '${json['user'] ?? ''}'.trim();
    final rawName = '${json['name'] ?? ''}'.trim();
    return ServiceServer(
      id: '${json['id'] ?? ''}'.trim(),
      name: rawName.isEmpty ? '$user@$host' : rawName,
      host: host,
      port: _intOr(json['port'], 22),
      user: user,
      identityFile: '${json['identityFile'] ?? ''}'.trim(),
      remoteBinary: '${json['remoteBinary'] ?? ''}'.trim().isEmpty
          ? '/usr/local/bin/server-manager'
          : '${json['remoteBinary']}'.trim(),
      knownHostsFile: '${json['knownHostsFile'] ?? ''}'.trim(),
    );
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'name': name,
    'host': host,
    'port': port,
    'user': user,
    'identityFile': identityFile,
    'remoteBinary': remoteBinary,
    'knownHostsFile': knownHostsFile,
  };

  /// 新建服务器：生成一个基于时间的稳定 id。
  factory ServiceServer.create({
    required String host,
    required String user,
    int port = 22,
    String name = '',
    String identityFile = '',
    String remoteBinary = '/usr/local/bin/server-manager',
    String knownHostsFile = '',
  }) {
    final trimmedHost = host.trim();
    final trimmedUser = user.trim();
    final trimmedName = name.trim();
    return ServiceServer(
      id: 'srv_${DateTime.now().microsecondsSinceEpoch}',
      name: trimmedName.isEmpty ? '$trimmedUser@$trimmedHost' : trimmedName,
      host: trimmedHost,
      port: port,
      user: trimmedUser,
      identityFile: identityFile.trim(),
      remoteBinary: remoteBinary.trim().isEmpty
          ? '/usr/local/bin/server-manager'
          : remoteBinary.trim(),
      knownHostsFile: knownHostsFile.trim(),
    );
  }

  static int _intOr(Object? value, int fallback) {
    if (value is int) {
      return value;
    }
    return int.tryParse('${value ?? ''}') ?? fallback;
  }
}

/// 「服务」能力的全部配置：当前账号/本机绑定的一组远端服务器。
///
/// `enabled` 由「至少配置了一台可用服务器」派生，不单独存储，避免出现
/// 「开关开着但没有任何服务器」的空转状态。
class ServicesConfig {
  const ServicesConfig({this.servers = const <ServiceServer>[]});

  final List<ServiceServer> servers;

  bool get enabled => servers.isNotEmpty;

  ServicesConfig copyWith({List<ServiceServer>? servers}) =>
      ServicesConfig(servers: servers ?? this.servers);

  factory ServicesConfig.fromJson(Map<String, dynamic> json) {
    final raw = json['servers'];
    final servers = <ServiceServer>[];
    if (raw is List) {
      for (final item in raw) {
        if (item is Map) {
          final server = ServiceServer.fromJson(<String, dynamic>{
            for (final entry in item.entries) '${entry.key}': entry.value,
          });
          if (server.isValid) {
            servers.add(server);
          }
        }
      }
    }
    return ServicesConfig(servers: List<ServiceServer>.unmodifiable(servers));
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'servers': <Object?>[for (final server in servers) server.toJson()],
  };
}

/// 配置读写：`<数据目录>/services/config.json`。
class ServicesConfigStore {
  ServicesConfigStore(this.dataDirectory);

  final Directory dataDirectory;

  File get file => File(p.join(dataDirectory.path, 'services', 'config.json'));

  Future<ServicesConfig> load() async {
    try {
      if (!await file.exists()) {
        return const ServicesConfig();
      }
      final raw = await file.readAsString();
      if (raw.trim().isEmpty) {
        return const ServicesConfig();
      }
      final decoded = jsonDecode(raw);
      if (decoded is! Map) {
        return const ServicesConfig();
      }
      return ServicesConfig.fromJson(<String, dynamic>{
        for (final entry in decoded.entries) '${entry.key}': entry.value,
      });
    } catch (error, stackTrace) {
      AppLogger.instance.warn(
        'Services',
        '读取服务配置失败，按未启用处理',
        error: error,
        stackTrace: stackTrace,
      );
      return const ServicesConfig();
    }
  }

  Future<void> save(ServicesConfig config) async {
    final target = file;
    await target.parent.create(recursive: true);
    await writeStringAtomically(
      target,
      const JsonEncoder.withIndent('  ').convert(config.toJson()),
    );
    AppLogger.instance.info(
      'Services',
      '已保存服务配置：${config.servers.length} 台服务器',
    );
  }
}
