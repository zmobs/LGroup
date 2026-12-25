import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

/// 管理台本机代理的发现信息（插件发布与管理命令共用）。
///
/// 管理台（lg-admin）登录 owner 后会在本机 loopback 上起一个管理代理，
/// 端点文件只写端口/pid，不含凭据；CLI 需要先在管理台的「CLI」分区生成一个
/// 短期口令（默认 15 分钟，写进 `keypass.txt`，0600）。这样：
/// - 磁盘上没有可长期复用的 refresh token；
/// - 执行命令时管理台必须登录着，等于要求有人在场的完整登录；
/// - 代理只放行登记过的路径，敏感写入还要管理台人工确认；GitHub Actions
///   构建由 CLI 直连 GitHub，不经过本代理。
///
/// 端点目录沿用 `plugin_publish` 历史名称，避免既有 `pluginctl` 失效。
final class PublishBrokerEndpoint {
  const PublishBrokerEndpoint({
    required this.port,
    required this.protocol,
    required this.keypass,
  });

  /// 代理协议版本；客户端与服务端不一致时直接判不可用，避免字段漂移。
  static const int protocolVersion = 1;

  final int port;
  final int protocol;
  final String keypass;

  /// 交给 [MarketClient] 的 serverUrl：客户端在它后面拼 `/api/market/...`，
  /// 代理按 `/v1/proxy/api/market/...` 收到后原样转发给市场。
  String get proxyUrl => 'http://127.0.0.1:$port/v1/proxy';

  static Directory _directory(Directory dataDirectory) =>
      Directory(p.join(dataDirectory.path, 'plugin_publish'));

  static File endpointFile(Directory dataDirectory) =>
      File(p.join(_directory(dataDirectory).path, 'broker.json'));

  static File keypassFile(Directory dataDirectory) =>
      File(p.join(_directory(dataDirectory).path, 'keypass.txt'));

  /// 发现可用的本机代理；没启动、端口挂了、协议不符或没有口令都返回 null。
  static Future<PublishBrokerEndpoint?> discover(
    Directory dataDirectory, {
    http.Client? client,
    Duration timeout = const Duration(milliseconds: 800),
  }) async {
    final endpoint = endpointFile(dataDirectory);
    final keypass = keypassFile(dataDirectory);
    if (!await endpoint.exists() || !await keypass.exists()) {
      return null;
    }
    int port;
    int protocol;
    try {
      final decoded = jsonDecode(await endpoint.readAsString());
      if (decoded is! Map) {
        return null;
      }
      final rawPort = decoded['port'];
      final rawProtocol = decoded['protocol'];
      if (rawPort is! num || rawProtocol is! num) {
        return null;
      }
      port = rawPort.toInt();
      protocol = rawProtocol.toInt();
    } on Object {
      return null;
    }
    if (port <= 0 || port > 65535 || protocol != protocolVersion) {
      return null;
    }
    final secret = (await keypass.readAsString()).trim();
    if (secret.isEmpty) {
      return null;
    }
    final owned = client == null;
    final httpClient = client ?? http.Client();
    try {
      final health = await httpClient
          .get(Uri.parse('http://127.0.0.1:$port/v1/health'))
          .timeout(timeout);
      if (health.statusCode != 200) {
        return null;
      }
      final map = jsonDecode(health.body);
      if (map is! Map || map['ok'] != true || map['protocol'] != protocol) {
        return null;
      }
    } on Object {
      return null;
    } finally {
      if (owned) {
        httpClient.close();
      }
    }
    return PublishBrokerEndpoint(
      port: port,
      protocol: protocol,
      keypass: secret,
    );
  }
}
