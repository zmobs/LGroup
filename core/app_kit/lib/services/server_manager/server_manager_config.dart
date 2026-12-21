import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../../core/app_logger.dart';
import '../../core/atomic_file.dart';

/// DoBuilder 侧保存的 server-manager 连接配置。
///
/// 这里只存非敏感信息：SSH 私钥只存路径，不存密钥内容；制品库 token 在
/// Debian 服务器上，不进入 DoBuilder。
class ServerManagerConfig {
  const ServerManagerConfig({
    this.host = '',
    this.port = 22,
    this.user = '',
    this.identityFile = '',
    this.remoteBinary = '/usr/local/bin/server-manager',
    this.knownHostsFile = '',
  });

  final String host;
  final int port;
  final String user;
  final String identityFile;
  final String remoteBinary;
  final String knownHostsFile;

  bool get isConfigured =>
      host.trim().isNotEmpty &&
      user.trim().isNotEmpty &&
      remoteBinary.trim().isNotEmpty;

  ServerManagerConfig copyWith({
    String? host,
    int? port,
    String? user,
    String? identityFile,
    String? remoteBinary,
    String? knownHostsFile,
  }) {
    return ServerManagerConfig(
      host: host ?? this.host,
      port: port ?? this.port,
      user: user ?? this.user,
      identityFile: identityFile ?? this.identityFile,
      remoteBinary: remoteBinary ?? this.remoteBinary,
      knownHostsFile: knownHostsFile ?? this.knownHostsFile,
    );
  }

  factory ServerManagerConfig.fromJson(Map<String, dynamic> json) {
    return ServerManagerConfig(
      host: '${json['host'] ?? ''}'.trim(),
      port: _intOr(json['port'], 22),
      user: '${json['user'] ?? ''}'.trim(),
      identityFile: '${json['identityFile'] ?? ''}'.trim(),
      remoteBinary: '${json['remoteBinary'] ?? ''}'.trim().isEmpty
          ? '/usr/local/bin/server-manager'
          : '${json['remoteBinary']}'.trim(),
      knownHostsFile: '${json['knownHostsFile'] ?? ''}'.trim(),
    );
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'host': host,
    'port': port,
    'user': user,
    'identityFile': identityFile,
    'remoteBinary': remoteBinary,
    'knownHostsFile': knownHostsFile,
  };

  static int _intOr(Object? value, int fallback) {
    if (value is int) {
      return value;
    }
    return int.tryParse('${value ?? ''}') ?? fallback;
  }
}

/// 配置读写：`<数据目录>/server_manager/config.json`。
class ServerManagerConfigStore {
  ServerManagerConfigStore(this.dataDirectory);

  final Directory dataDirectory;

  File get file =>
      File(p.join(dataDirectory.path, 'server_manager', 'config.json'));

  Future<ServerManagerConfig> load() async {
    try {
      if (!await file.exists()) {
        return const ServerManagerConfig();
      }
      final raw = await file.readAsString();
      if (raw.trim().isEmpty) {
        return const ServerManagerConfig();
      }
      final decoded = jsonDecode(raw);
      if (decoded is! Map) {
        return const ServerManagerConfig();
      }
      return ServerManagerConfig.fromJson(<String, dynamic>{
        for (final entry in decoded.entries) '${entry.key}': entry.value,
      });
    } catch (error, stackTrace) {
      AppLogger.instance.warn(
        'ServerManager',
        '读取 server-manager 配置失败，按未配置处理',
        error: error,
        stackTrace: stackTrace,
      );
      return const ServerManagerConfig();
    }
  }

  Future<void> save(ServerManagerConfig config) async {
    final target = file;
    await target.parent.create(recursive: true);
    await writeStringAtomically(
      target,
      const JsonEncoder.withIndent('  ').convert(config.toJson()),
    );
    AppLogger.instance.info(
      'ServerManager',
      '已保存连接配置：${config.user}@${config.host}:${config.port}',
    );
  }
}
