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

/// 云端签发的一次性 Hub 安装短链（`/j/<code>`，仅 macOS / Linux）。
class HubInstallLink {
  const HubInstallLink({
    required this.code,
    required this.url,
    required this.expiresAt,
    this.platform = '',
    this.installPageUrl = '',
  });

  final String code;
  final String url;
  final DateTime expiresAt;
  final String platform;

  /// 安装页地址（`/i/<code>`）：浏览器打开可复制命令、粘贴输出上报失败信息。
  final String installPageUrl;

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

/// `POST <serverUrl>/api/artifacts/install-code` 与
/// `POST <serverUrl>/api/artifacts/hub-install-link` 客户端。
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
    final decoded = await _postJson(
      serverUrl: serverUrl,
      terminalId: terminalId,
      token: token,
      path: '/api/artifacts/install-code',
      body: const <String, dynamic>{},
      actionLabel: '申请安装码',
    );
    final rawCode = decoded['code'] ?? decoded['installCode'];
    final code = rawCode is String ? rawCode.trim() : '';
    if (code.isEmpty) {
      throw const HubInstallCodeException('服务端没有返回安装码');
    }
    final expiresAt = _parseExpiresAt(decoded['expiresAt']);
    return HubInstallCode(code: code, expiresAt: expiresAt);
  }

  /// 申请一条 Hub 分身安装短链：服务端同时签发一次性安装码并把 Hub pin 参数、
  /// join code 与可选 relay/backup/blob 参数存到该短链下，目标机执行
  /// `curl ... /j/<code> | sh` 即可。
  Future<HubInstallLink> createHubInstallLink({
    required String serverUrl,
    required String terminalId,
    required String token,
    required String platform,
    required String hubId,
    required String hubKey,
    required String hubJoinCode,
    String arch = '',
    String hubKeyId = '',
    String relayUrl = '',
    String relayToken = '',
    bool backupEnabled = false,
    String backupUrl = '',
    String backupToken = '',
    String backupInterval = '',
    String blobStageUrl = '',
    String blobStageToken = '',
    String blobStageThreshold = '',
  }) async {
    final normalizedPlatform = platform.trim();
    if (normalizedPlatform != 'macos' && normalizedPlatform != 'linux') {
      throw const HubInstallCodeException(
        'Hub 短链安装暂只支持 macOS 与 Linux；Windows 请继续使用一键安装命令',
      );
    }
    final decoded = await _postJson(
      serverUrl: serverUrl,
      terminalId: terminalId,
      token: token,
      path: '/api/artifacts/hub-install-link',
      body: <String, dynamic>{
        'platform': normalizedPlatform,
        if (arch.trim().isNotEmpty) 'arch': arch.trim(),
        'hubId': hubId,
        'hubKey': hubKey,
        if (hubKeyId.trim().isNotEmpty) 'hubKeyId': hubKeyId.trim(),
        'hubJoinCode': hubJoinCode.trim(),
        if (relayUrl.trim().isNotEmpty) 'relayUrl': relayUrl,
        if (relayToken.trim().isNotEmpty) 'relayToken': relayToken,
        'backupEnabled': backupEnabled,
        if (backupUrl.trim().isNotEmpty) 'backupUrl': backupUrl,
        if (backupToken.trim().isNotEmpty) 'backupToken': backupToken,
        if (backupInterval.trim().isNotEmpty) 'backupInterval': backupInterval,
        if (blobStageUrl.trim().isNotEmpty) 'blobStageUrl': blobStageUrl,
        if (blobStageToken.trim().isNotEmpty) 'blobStageToken': blobStageToken,
        if (blobStageThreshold.trim().isNotEmpty)
          'blobStageThreshold': blobStageThreshold,
      },
      actionLabel: '生成安装短链',
    );
    final rawCode = decoded['code'];
    final code = rawCode is String ? rawCode.trim() : '';
    if (code.isEmpty) {
      throw const HubInstallCodeException('服务端没有返回安装短链');
    }
    final rawUrl = decoded['url'];
    final url = rawUrl is String ? rawUrl.trim() : '';
    final rawPageUrl = decoded['installPageUrl'];
    final fallbackPageUrl = url.isNotEmpty && code.isNotEmpty
        ? url.replaceFirst(RegExp(r'/j/[a-z0-9]+$'), '/i/$code')
        : '';
    final pageUrl = rawPageUrl is String && rawPageUrl.trim().isNotEmpty
        ? rawPageUrl.trim()
        : fallbackPageUrl;
    final expiresAt = _parseExpiresAt(decoded['expiresAt']);
    final rawPlatform = decoded['platform'];
    return HubInstallLink(
      code: code,
      url: url,
      expiresAt: expiresAt,
      platform: rawPlatform is String ? rawPlatform.trim() : normalizedPlatform,
      installPageUrl: pageUrl,
    );
  }

  Future<Map<String, dynamic>> _postJson({
    required String serverUrl,
    required String terminalId,
    required String token,
    required String path,
    required Map<String, dynamic> body,
    required String actionLabel,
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
    final uri = Uri.tryParse('$base$path');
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
            body: jsonEncode(body),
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
          : '$actionLabel失败';
      throw HubInstallCodeException('$message（HTTP ${response.statusCode}）');
    }
    if (decoded == null) {
      throw HubInstallCodeException('$actionLabel返回格式无法识别');
    }
    return decoded;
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
