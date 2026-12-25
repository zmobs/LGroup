import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'protocol.dart';

/// 本机应用通道的数据目录：与 `defaultVaultDataDirectory` 同口径（镜像实现，
/// 不为了一个路径去依赖 `vault_access_core`）。
Directory defaultSiteIdentityDataDirectory({Map<String, String>? environment}) {
  final env = environment ?? Platform.environment;
  if (Platform.isMacOS) {
    final home = env['HOME'];
    if (home != null && home.trim().isNotEmpty) {
      return Directory(
        p.join(home, 'Library', 'Application Support', 'DoBuilder', 'data'),
      );
    }
  }
  final appData = env['APPDATA'];
  if (appData != null && appData.trim().isNotEmpty) {
    return Directory(p.join(appData, 'DoBuilder', 'data'));
  }
  final home = env['USERPROFILE'] ?? env['HOME'];
  if (home != null && home.trim().isNotEmpty) {
    return Directory(p.join(home, '.do_builder', 'data'));
  }
  return Directory(p.join(Directory.current.path, 'DoBuilder', 'data'));
}

/// 端点文件固定在数据目录的 `vault/` 下，应用与 LGroup 用同一份解析规则。
File siteIdentityAppEndpointFileForDataDirectory(Directory dataDirectory) {
  return File(p.join(dataDirectory.path, 'vault', 'site_identity_app.json'));
}

/// 本机应用通道的连接信息：端口 + 令牌 + 协议版本。
///
/// 文件由 LGroup 在保险箱解锁期间写入、锁箱时删除；同用户进程可读即可签名，
/// 安全边界与 `cli_endpoint.json` 一致。
class SiteIdentityAppEndpoint {
  const SiteIdentityAppEndpoint({
    required this.port,
    required this.protocol,
    required this.token,
    this.pid,
    this.startedAt,
  });

  final int port;
  final int protocol;
  final String token;
  final int? pid;
  final DateTime? startedAt;

  static Future<SiteIdentityAppEndpoint> read(File file) async {
    if (!await file.exists()) {
      throw const SiteIdentityException(
        'app_unavailable',
        '没有找到站点身份本机应用通道；请先启动并解锁 LGroup，并在设置里开启站点身份',
      );
    }
    final Object? decoded;
    try {
      decoded = jsonDecode(await file.readAsString());
    } on Object {
      throw const SiteIdentityException('protocol_mismatch', '本机应用通道端点文件损坏');
    }
    if (decoded is! Map) {
      throw const SiteIdentityException(
        'protocol_mismatch',
        '本机应用通道端点文件不是 JSON 对象',
      );
    }
    return SiteIdentityAppEndpoint.fromJson(decoded.cast<String, Object?>());
  }

  factory SiteIdentityAppEndpoint.fromJson(Map<String, Object?> json) {
    final protocol = json['protocol'];
    final port = json['port'];
    final token = json['token'];
    if (protocol is! int || protocol != siteIdentityAppProtocolVersion) {
      throw const SiteIdentityException(
        'protocol_mismatch',
        'LGroup 与本机应用通道客户端协议版本不一致，请升级到同一版本',
      );
    }
    if (port is! int || port < 1 || port > 65535) {
      throw const SiteIdentityException('protocol_mismatch', '本机应用通道端点端口无效');
    }
    if (token is! String || !isSiteIdentityAppTokenFormat(token)) {
      throw const SiteIdentityException('protocol_mismatch', '本机应用通道令牌无效');
    }
    final rawPid = json['pid'];
    final rawStartedAt = json['startedAt'];
    return SiteIdentityAppEndpoint(
      port: port,
      protocol: protocol,
      token: token,
      pid: rawPid is int ? rawPid : null,
      startedAt: rawStartedAt is String
          ? DateTime.tryParse(rawStartedAt)
          : null,
    );
  }

  Map<String, Object?> toJson() {
    return <String, Object?>{
      'protocol': protocol,
      'port': port,
      'token': token,
      if (pid != null) 'pid': pid,
      if (startedAt != null) 'startedAt': startedAt!.toIso8601String(),
    };
  }
}
