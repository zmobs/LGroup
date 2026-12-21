import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

import 'gsm_config.dart';

/// go-server-manager 返回的业务错误。
class GsmException implements Exception {
  const GsmException(this.code, this.message);

  final String code;
  final String message;

  @override
  String toString() => message;
}

/// 通过 HTTPS + AES-256-GCM 信封调用远端 go-server-manager。
class GsmClient {
  GsmClient({required this.config});

  final GsmConfig config;

  static const int _nonceBytes = 12;
  static const int _macBytes = 16;

  AesGcm get _algorithm => AesGcm.with256bits();

  Uint8List _decodeKey() {
    final raw = base64Decode(config.key.trim());
    if (raw.length != 32) {
      throw const GsmException('invalid_key', '密钥必须是 32 字节的 base64');
    }
    return Uint8List.fromList(raw);
  }

  String _baseUrl() {
    final raw = config.serverUrl.trim();
    if (raw.isEmpty) {
      throw const GsmException('not_configured', '还没有配置服务器 URL');
    }
    final uri = Uri.tryParse(raw);
    if (uri == null ||
        (uri.scheme != 'https' && uri.scheme != 'http') ||
        uri.host.isEmpty) {
      throw const GsmException('invalid_url', '服务器 URL 必须是 http(s) 地址');
    }
    return raw.endsWith('/') ? raw.substring(0, raw.length - 1) : raw;
  }

  Uri _uri(String path) => Uri.parse('${_baseUrl()}$path');

  Future<Map<String, dynamic>> info() async {
    final response = await _send(
      'GET',
      _uri('/v1/info'),
      const <String, String>{},
      null,
    );
    final decoded = _decodeJson(response.bytes);
    if (response.statusCode >= 400) {
      throw GsmException(
        'http_${response.statusCode}',
        '服务器返回 HTTP ${response.statusCode}',
      );
    }
    return decoded;
  }

  /// 调用一个加密接口；`payload` 会先序列化再加密。
  Future<Map<String, dynamic>> call(
    String path, [
    Map<String, Object?> payload = const <String, Object?>{},
  ]) async {
    if (!config.isConfigured) {
      throw const GsmException('not_configured', '还没有配置 go-server-manager 连接');
    }
    final key = _decodeKey();
    final timestamp = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final aad = '${config.appId}|${config.keyVersion}|$timestamp|req';
    final plaintext = utf8.encode(jsonEncode(payload));
    final sealed = await _seal(key, aad, plaintext);
    final response = await _send(
      'POST',
      _uri(path),
      <String, String>{
        'X-GSM-App-Id': config.appId,
        'X-GSM-Key-Version': '${config.keyVersion}',
        'X-GSM-Timestamp': '$timestamp',
        'Content-Type': 'text/plain; charset=utf-8',
      },
      utf8.encode(base64Encode(sealed)),
    );
    if (_looksLikeJson(response.bytes)) {
      final decoded = _decodeJson(response.bytes);
      if (decoded['ok'] == false) {
        throw GsmException(
          '${decoded['code'] ?? 'failed'}',
          '${decoded['message'] ?? '请求失败'}',
        );
      }
      if (response.statusCode >= 400) {
        throw GsmException(
          'http_${response.statusCode}',
          '服务器返回 HTTP ${response.statusCode}',
        );
      }
      return decoded;
    }
    final respAad = '${config.appId}|${config.keyVersion}|$timestamp|resp';
    final opened = await _open(key, respAad, base64Decode(
      utf8.decode(response.bytes).trim(),
    ));
    final decoded = _decodeJson(opened);
    if (decoded['ok'] == false) {
      throw GsmException(
        '${decoded['code'] ?? 'failed'}',
        '${decoded['message'] ?? '请求失败'}',
      );
    }
    return decoded;
  }

  Future<Map<String, dynamic>> ping() async {
    final result = await call('/v1/status');
    return <String, dynamic>{
      'ok': true,
      'version': result['data'] is Map
          ? (result['data'] as Map)['version']
          : null,
    };
  }

  Future<Uint8List> _seal(
    Uint8List key,
    String aad,
    List<int> plaintext,
  ) async {
    final algorithm = _algorithm;
    final nonce = algorithm.newNonce();
    final box = await algorithm.encrypt(
      plaintext,
      secretKey: SecretKey(key),
      nonce: nonce,
      aad: utf8.encode(aad),
    );
    final builder = BytesBuilder(copy: false)
      ..add(nonce)
      ..add(box.cipherText)
      ..add(box.mac.bytes);
    return builder.takeBytes();
  }

  Future<Uint8List> _open(
    Uint8List key,
    String aad,
    List<int> raw,
  ) async {
    if (raw.length < _nonceBytes + _macBytes) {
      throw const GsmException('decrypt_failed', '响应密文过短');
    }
    final nonce = raw.sublist(0, _nonceBytes);
    final mac = raw.sublist(raw.length - _macBytes);
    final cipherText = raw.sublist(_nonceBytes, raw.length - _macBytes);
    try {
      final clear = await _algorithm.decrypt(
        SecretBox(cipherText, nonce: nonce, mac: Mac(mac)),
        secretKey: SecretKey(key),
        aad: utf8.encode(aad),
      );
      return Uint8List.fromList(clear);
    } catch (_) {
      throw const GsmException('decrypt_failed', '响应解密失败，密钥或版本可能不匹配');
    }
  }

  bool _looksLikeJson(List<int> bytes) {
    for (final byte in bytes) {
      if (byte == 0x20 || byte == 0x0A || byte == 0x0D || byte == 0x09) {
        continue;
      }
      return byte == 0x7B;
    }
    return false;
  }

  Map<String, dynamic> _decodeJson(List<int> bytes) {
    final decoded = jsonDecode(utf8.decode(bytes));
    if (decoded is! Map) {
      throw const GsmException('invalid_response', '服务端返回的不是 JSON 对象');
    }
    return <String, dynamic>{
      for (final entry in decoded.entries) '${entry.key}': entry.value,
    };
  }

  Future<_GsmResponse> _send(
    String method,
    Uri uri,
    Map<String, String> headers,
    List<int>? body,
  ) async {
    final client = HttpClient()
      ..connectionTimeout = Duration(seconds: config.timeoutSeconds);
    if (config.insecureTls) {
      client.badCertificateCallback =
          (X509Certificate cert, String host, int port) => true;
    }
    try {
      final request = await client.openUrl(method, uri);
      headers.forEach(request.headers.set);
      if (body != null) {
        request.add(body);
      }
      final response = await request.close().timeout(
        Duration(seconds: config.timeoutSeconds),
      );
      final bytes = await response.fold<List<int>>(
        <int>[],
        (previous, chunk) => previous..addAll(chunk),
      );
      return _GsmResponse(response.statusCode, bytes);
    } on SocketException catch (error) {
      throw GsmException('network_failed', '无法连接服务器：${error.message}');
    } on HandshakeException catch (error) {
      throw GsmException('tls_failed', 'TLS 握手失败：${error.message}');
    } on TimeoutException {
      throw const GsmException('timeout', '请求服务器超时');
    } finally {
      client.close(force: true);
    }
  }
}

class _GsmResponse {
  const _GsmResponse(this.statusCode, this.bytes);

  final int statusCode;
  final List<int> bytes;
}
