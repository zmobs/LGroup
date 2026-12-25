import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'endpoint.dart';
import 'protocol.dart';

/// `GET /v1/health` 的结果。
class SiteAppHealth {
  const SiteAppHealth({required this.protocol, required this.unlocked});

  final int protocol;
  final bool unlocked;
}

/// `POST /v1/sign` 的结果。
class SiteAppSignature {
  const SiteAppSignature({
    required this.site,
    required this.algorithm,
    required this.signature,
    required this.publicKey,
    required this.fingerprint,
    this.signedAt,
  });

  final String site;
  final String algorithm;
  final String signature;
  final String publicKey;
  final String fingerprint;
  final DateTime? signedAt;
}

/// `POST /v1/sites/register` 的结果：应用需要保存 [siteId] 与 [publicKey]。
class SiteAppRegistration {
  const SiteAppRegistration({
    required this.siteId,
    required this.publicKey,
    required this.fingerprint,
    required this.algorithm,
  });

  final String siteId;
  final String publicKey;
  final String fingerprint;
  final String algorithm;
}

/// 站点身份本机应用通道客户端。
///
/// 每次都重新读端点文件：LGroup 重启后会换端口与令牌，客户端不需要重启。
class SiteIdentityAppClient {
  SiteIdentityAppClient({
    required this.endpointFile,
    this.timeout = const Duration(seconds: 10),
  });

  final File endpointFile;
  final Duration timeout;

  Future<SiteAppHealth> health() async {
    final endpoint = await SiteIdentityAppEndpoint.read(endpointFile);
    final data = await _send(
      endpoint,
      method: 'GET',
      path: siteIdentityAppHealthPath,
      authenticated: false,
    );
    final protocol = data['protocol'];
    return SiteAppHealth(
      protocol: protocol is int ? protocol : siteIdentityAppProtocolVersion,
      unlocked: data['unlocked'] == true,
    );
  }

  Future<SiteAppSignature> sign({
    required String siteId,
    required String challenge,
  }) async {
    final endpoint = await SiteIdentityAppEndpoint.read(endpointFile);
    final data = await _send(
      endpoint,
      method: 'POST',
      path: siteIdentityAppSignPath,
      body: <String, Object?>{'site': siteId, 'challenge': challenge},
    );
    final signedAt = data['signedAt'];
    return SiteAppSignature(
      site: _string(data['site']) ?? siteId,
      algorithm: _string(data['algorithm']) ?? 'Ed25519',
      signature: _string(data['signature']) ?? '',
      publicKey: _string(data['publicKey']) ?? '',
      fingerprint: _string(data['fingerprint']) ?? '',
      signedAt: signedAt is String ? DateTime.tryParse(signedAt) : null,
    );
  }

  Future<SiteAppRegistration> register({
    required String name,
    String? clientLabel,
  }) async {
    final endpoint = await SiteIdentityAppEndpoint.read(endpointFile);
    final data = await _send(
      endpoint,
      method: 'POST',
      path: siteIdentityAppRegisterPath,
      body: <String, Object?>{
        'name': name,
        if (clientLabel != null && clientLabel.trim().isNotEmpty)
          'clientLabel': clientLabel.trim(),
      },
    );
    return SiteAppRegistration(
      siteId: _string(data['site']) ?? '',
      publicKey: _string(data['publicKey']) ?? '',
      fingerprint: _string(data['fingerprint']) ?? '',
      algorithm: _string(data['algorithm']) ?? 'Ed25519',
    );
  }

  Future<Map<String, Object?>> _send(
    SiteIdentityAppEndpoint endpoint, {
    required String method,
    required String path,
    Map<String, Object?>? body,
    bool authenticated = true,
  }) async {
    final client = HttpClient()..connectionTimeout = timeout;
    try {
      final uri = Uri(
        scheme: 'http',
        host: InternetAddress.loopbackIPv4.address,
        port: endpoint.port,
        path: path,
      );
      final request = await client.openUrl(method, uri).timeout(timeout);
      request.headers.set(
        siteIdentityAppProtocolHeader,
        '$siteIdentityAppProtocolVersion',
      );
      if (authenticated) {
        request.headers.set(
          siteIdentityAppAuthorizationHeader,
          'Bearer ${endpoint.token}',
        );
      }
      if (body != null) {
        request.headers.contentType = ContentType.json;
        request.write(jsonEncode(body));
      }
      final response = await request.close().timeout(timeout);
      final text = await response
          .transform(utf8.decoder)
          .join()
          .timeout(timeout);
      final Object? decoded;
      try {
        decoded = text.trim().isEmpty ? null : jsonDecode(text);
      } on FormatException {
        throw const SiteIdentityException('bad_response', '本机应用通道返回的不是 JSON');
      }
      if (decoded is! Map) {
        throw const SiteIdentityException('bad_response', '本机应用通道响应格式错误');
      }
      final map = decoded.cast<String, Object?>();
      if (response.statusCode != HttpStatus.ok || map['ok'] != true) {
        final error = map['error'];
        if (error is Map) {
          throw SiteIdentityException(
            _string(error['code']) ?? 'request_failed',
            _string(error['message']) ?? '本机应用通道请求失败（${response.statusCode}）',
          );
        }
        throw SiteIdentityException(
          'request_failed',
          '本机应用通道请求失败（${response.statusCode}）',
        );
      }
      final data = map['data'];
      return data is Map ? data.cast<String, Object?>() : <String, Object?>{};
    } on SiteIdentityException {
      rethrow;
    } on TimeoutException {
      throw const SiteIdentityException('app_timeout', '本机应用通道响应超时');
    } on SocketException catch (error) {
      throw SiteIdentityException(
        'app_unavailable',
        '连接本机应用通道失败：${error.message}',
      );
    } on HttpException catch (error) {
      throw SiteIdentityException(
        'app_unavailable',
        '本机应用通道异常：${error.message}',
      );
    } finally {
      client.close(force: true);
    }
  }

  static String? _string(Object? value) => value is String ? value : null;
}
