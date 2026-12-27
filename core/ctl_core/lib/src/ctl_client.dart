import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'ctl_protocol.dart';

/// 本机控制客户端：只走 loopback，不直接读写主程序数据。
class CtlClient {
  CtlClient({
    required this.endpointFile,
    this.timeout = ctlDefaultRequestTimeout,
  });

  final File endpointFile;
  final Duration timeout;

  Future<Map<String, Object?>> health() async {
    return _request(
      'GET',
      ctlHealthPath,
      authenticated: false,
      timeout: timeout,
    );
  }

  Future<Map<String, Object?>> catalog() async {
    return _request(
      'GET',
      ctlCatalogPath,
      authenticated: true,
      timeout: timeout,
    );
  }

  Future<Map<String, Object?>> invoke({
    required String command,
    Map<String, Object?> args = const <String, Object?>{},
    bool confirmed = false,
    bool force = false,
    bool dryRun = false,
    String? grantToken,
    Duration? timeoutOverride,
  }) async {
    return _request(
      'POST',
      ctlInvokePath,
      authenticated: true,
      body: <String, Object?>{
        'command': command,
        'args': args,
        'confirmed': confirmed,
        'force': force,
        'dryRun': dryRun,
        if (grantToken != null && grantToken.trim().isNotEmpty)
          'grant': grantToken.trim(),
      },
      timeout: timeoutOverride ?? timeout,
    );
  }

  Future<Map<String, Object?>> _request(
    String method,
    String path, {
    required bool authenticated,
    Map<String, Object?>? body,
    Duration? timeout,
  }) async {
    final effectiveTimeout = timeout ?? this.timeout;
    final endpoint = await CtlEndpoint.read(endpointFile);
    final client = HttpClient()
      ..connectionTimeout = ctlConnectTimeout
      ..findProxy = ((_) => 'DIRECT');
    try {
      final request = await client
          .openUrl(method, Uri.parse('http://127.0.0.1:${endpoint.port}$path'))
          .timeout(effectiveTimeout);
      request.headers.set(ctlProtocolHeader, '$ctlProtocolVersion');
      request.headers.set(HttpHeaders.acceptHeader, 'application/json');
      if (authenticated) {
        request.headers.set(ctlAuthorizationHeader, 'Bearer ${endpoint.token}');
      }
      if (body != null) {
        final encoded = jsonEncode(body);
        if (utf8.encode(encoded).length > ctlMaxRequestBytes) {
          throw const CtlException(CtlErrorCodes.tooLarge, '请求体超过上限');
        }
        request.headers.contentType = ContentType.json;
        request.write(encoded);
      }
      final response = await request.close().timeout(effectiveTimeout);
      final text = await utf8.decoder
          .bind(response)
          .join()
          .timeout(effectiveTimeout);
      final Object? decoded;
      try {
        decoded = text.trim().isEmpty ? null : jsonDecode(text);
      } on FormatException {
        throw const CtlException(CtlErrorCodes.badResponse, '主程序返回的不是有效 JSON');
      }
      if (decoded is! Map) {
        throw CtlException(
          CtlErrorCodes.badResponse,
          '主程序返回 HTTP ${response.statusCode}，但内容不是 JSON 对象',
        );
      }
      final map = decoded.cast<String, Object?>();
      if (map['ok'] != true) {
        final error = map['error'];
        if (error is Map) {
          final errorMap = error.cast<String, Object?>();
          final code = errorMap['code'];
          final message = errorMap['message'];
          final hint = errorMap['hint'];
          throw CtlException(
            code is String && code.trim().isNotEmpty
                ? code
                : CtlErrorCodes.badResponse,
            message is String && message.trim().isNotEmpty
                ? message
                : '主程序拒绝了请求（HTTP ${response.statusCode}）',
            hint: hint is String && hint.trim().isNotEmpty ? hint : null,
          );
        }
        throw CtlException(
          CtlErrorCodes.badResponse,
          '主程序拒绝了请求（HTTP ${response.statusCode}）',
        );
      }
      final data = map['data'];
      if (data is Map) {
        return data.cast<String, Object?>();
      }
      return <String, Object?>{'value': data};
    } on CtlException {
      rethrow;
    } on SocketException {
      throw const CtlException(
        CtlErrorCodes.appNotRunning,
        '无法连接 LGroup 主程序：端点不存在或应用未运行',
        hint: '启动 LGroup 主程序后重试；离线命令可用：lgctl logs / lgctl audit',
      );
    } on TimeoutException {
      throw const CtlException(
        CtlErrorCodes.appNotRunning,
        '连接 LGroup 主程序超时：应用未响应',
      );
    } on HttpException catch (error) {
      throw CtlException(CtlErrorCodes.appNotRunning, '连接 LGroup 主程序失败：$error');
    } finally {
      client.close(force: true);
    }
  }
}
