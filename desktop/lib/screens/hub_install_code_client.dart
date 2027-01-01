import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:lgroup_app_kit/models/chat_models.dart';

/// 云端签发的一次性安装码（只用于换产物下载票据，不绑房间 / 席位 / 终端）。
class HubInstallCode {
  const HubInstallCode({required this.code, required this.expiresAt});

  final String code;
  final DateTime expiresAt;

  /// 剩余有效时长；已过期返回 [Duration.zero]。
  Duration get remaining {
    final left = expiresAt.difference(DateTime.now());
    return left.isNegative ? Duration.zero : left;
  }
}

/// 申请安装码失败。[message] 直接面向用户，不含任何凭据值。
class HubInstallCodeException implements Exception {
  const HubInstallCodeException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// `POST <serverUrl>/api/artifacts/install-code` 客户端。
///
/// 走主终端账号/终端凭据鉴权（与 `/api/terminals/slots` 相同的
/// `x-terminal-id` / `x-terminal-token` 头）；允许注入 [http.Client] 便于测试。
class HubInstallCodeClient {
  HubInstallCodeClient({
    http.Client? client,
    this.timeout = const Duration(seconds: 15),
  }) : _client = client ?? http.Client();

  final http.Client _client;
  final Duration timeout;

  Future<HubInstallCode> createInstallCode({
    required String serverUrl,
    required String terminalId,
    required String token,
  }) async {
    final base = normalizeChatServerUrl(serverUrl);
    if (base.isEmpty) {
      throw const HubInstallCodeException('服务器地址无效');
    }
    final securityError = insecureChatServerError(base);
    if (securityError != null) {
      throw HubInstallCodeException(securityError);
    }
    final id = terminalId.trim();
    final secret = token.trim();
    if (id.isEmpty || secret.isEmpty) {
      throw const HubInstallCodeException('本机终端凭据未就绪，请先登录账号后重试');
    }
    final uri = Uri.tryParse('$base/api/artifacts/install-code');
    if (uri == null || uri.host.isEmpty) {
      throw const HubInstallCodeException('服务器地址无效');
    }
    final http.Response response;
    try {
      response = await _client
          .post(
            uri,
            headers: <String, String>{
              'content-type': 'application/json; charset=utf-8',
              'accept': 'application/json',
              'user-agent': 'LGroup/1.0',
              'x-terminal-id': id,
              'x-terminal-token': secret,
            },
            body: '{}',
          )
          .timeout(timeout);
    } on TimeoutException {
      throw const HubInstallCodeException('连接服务器超时，请检查网络');
    } on SocketException catch (error) {
      throw HubInstallCodeException('无法连接服务器：${error.message}');
    } on http.ClientException catch (error) {
      throw HubInstallCodeException('无法连接服务器：${error.message}');
    }
    final decoded = _decode(response);
    if (response.statusCode < 200 || response.statusCode >= 300) {
      final error = decoded?['error'] ?? decoded?['message'];
      final message = error is String && error.trim().isNotEmpty
          ? error.trim()
          : '申请安装码失败';
      throw HubInstallCodeException('$message（HTTP ${response.statusCode}）');
    }
    if (decoded == null) {
      throw const HubInstallCodeException('申请安装码返回格式无法识别');
    }
    final rawCode = decoded['code'] ?? decoded['installCode'];
    final code = rawCode is String ? rawCode.trim() : '';
    if (code.isEmpty) {
      throw const HubInstallCodeException('服务端没有返回安装码');
    }
    final expiresAt = _parseExpiresAt(decoded['expiresAt']);
    return HubInstallCode(code: code, expiresAt: expiresAt);
  }

  DateTime _parseExpiresAt(Object? raw) {
    if (raw is num) {
      final value = raw.toInt();
      final millis = value < 100000000000 ? value * 1000 : value;
      return DateTime.fromMillisecondsSinceEpoch(millis);
    }
    if (raw is String && raw.trim().isNotEmpty) {
      final text = raw.trim();
      final asInt = int.tryParse(text);
      if (asInt != null) {
        final millis = asInt < 100000000000 ? asInt * 1000 : asInt;
        return DateTime.fromMillisecondsSinceEpoch(millis);
      }
      final parsed = DateTime.tryParse(text);
      if (parsed != null) {
        return parsed;
      }
    }
    return DateTime.now().add(const Duration(minutes: 30));
  }

  Map<String, dynamic>? _decode(http.Response response) {
    try {
      final decoded = jsonDecode(
        utf8.decode(response.bodyBytes, allowMalformed: true),
      );
      return decoded is Map
          ? decoded.map((key, value) => MapEntry('$key', value))
          : null;
    } catch (_) {
      return null;
    }
  }
}
