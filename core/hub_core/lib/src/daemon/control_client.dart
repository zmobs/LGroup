import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../hub_paths.dart';
import 'control_endpoint.dart';

/// Hub daemon 未运行（端点文件缺失或连接被拒）时抛出。
class HubNotRunningException implements Exception {
  const HubNotRunningException(this.message, {this.endpointFile});

  final String message;
  final String? endpointFile;

  @override
  String toString() => 'HubNotRunningException: $message';
}

/// 桌面 UI / CLI 访问 Hub daemon 回环控制端点的客户端。
class HubControlClient {
  HubControlClient(
    this.paths, {
    HttpClient? httpClient,
    this.timeout = const Duration(seconds: 5),
  }) : _client = httpClient ?? HttpClient();

  final HubPaths paths;
  final Duration timeout;
  final HttpClient _client;

  void close() {
    _client.close(force: true);
  }

  Future<HubControlEndpoint> readEndpoint() async {
    final endpoint = await HubControlEndpoint.read(paths.endpointFile);
    if (endpoint == null) {
      throw HubNotRunningException(
        '主终端服务未运行（缺少端点文件 ${paths.endpointFile.path}）',
        endpointFile: paths.endpointFile.path,
      );
    }
    return endpoint;
  }

  Future<Map<String, dynamic>> health() => _request('GET', '/v1/health');

  Future<Map<String, dynamic>> status() => _request('GET', '/v1/status');

  Future<Map<String, dynamic>> invoke(
    String command, {
    Map<String, dynamic> args = const <String, dynamic>{},
    String principalId = 'local',
    String? reqId,
  }) {
    return _request('POST', '/v1/invoke', <String, dynamic>{
      'command': command,
      'args': args,
      'principalId': principalId,
      if (reqId != null && reqId.isNotEmpty) 'reqId': reqId,
    });
  }

  Future<Map<String, dynamic>> shutdown() => invoke('hub.shutdown');

  Future<Map<String, dynamic>> _request(
    String method,
    String path, [
    Map<String, dynamic>? body,
  ]) async {
    final endpoint = await readEndpoint();
    final HttpClientRequest request;
    try {
      request = await _client
          .openUrl(method, endpoint.uri(path))
          .timeout(timeout);
    } on SocketException catch (error) {
      throw HubNotRunningException(
        '主终端服务未运行（连接 127.0.0.1:${endpoint.port} 失败：${error.message}）',
        endpointFile: paths.endpointFile.path,
      );
    } on HttpException catch (error) {
      throw HubNotRunningException(
        '主终端服务未运行（${error.message}）',
        endpointFile: paths.endpointFile.path,
      );
    } on TimeoutException {
      throw const HubControlException('timeout', '连接主终端服务超时');
    }
    request.headers.set(
      HttpHeaders.authorizationHeader,
      'Bearer ${endpoint.token}',
    );
    request.headers.set(HttpHeaders.acceptHeader, 'application/json');
    if (body != null) {
      request.headers.contentType = ContentType.json;
      request.write(jsonEncode(body));
    }
    final HttpClientResponse response;
    final String text;
    try {
      response = await request.close().timeout(timeout);
      text = await utf8.decodeStream(response).timeout(timeout);
    } on SocketException catch (error) {
      throw HubNotRunningException(
        '主终端服务连接中断：${error.message}',
        endpointFile: paths.endpointFile.path,
      );
    } on HttpException catch (error) {
      throw HubNotRunningException(
        '主终端服务连接失败：${error.message}',
        endpointFile: paths.endpointFile.path,
      );
    } on TimeoutException {
      throw const HubControlException('timeout', '等待主终端服务响应超时');
    }
    final Object? decoded;
    try {
      decoded = text.trim().isEmpty ? <String, dynamic>{} : jsonDecode(text);
    } on FormatException {
      throw HubControlException(
        'bad_response',
        '控制端点返回了非 JSON 响应（HTTP ${response.statusCode}）',
        statusCode: response.statusCode,
      );
    }
    if (decoded is! Map) {
      throw HubControlException(
        'bad_response',
        '控制端点响应不是 JSON 对象',
        statusCode: response.statusCode,
      );
    }
    final map = Map<String, dynamic>.from(decoded);
    if (response.statusCode == HttpStatus.ok && map['ok'] == true) {
      final result = map['result'];
      if (result is Map) {
        return Map<String, dynamic>.from(result);
      }
      return <String, dynamic>{};
    }
    final error = map['error'];
    if (error is Map) {
      throw HubControlException(
        '${error['code'] ?? 'error'}',
        '${error['message'] ?? '主终端服务返回错误'}',
        statusCode: response.statusCode,
      );
    }
    throw HubControlException(
      'http_${response.statusCode}',
      '主终端服务返回 HTTP ${response.statusCode}',
      statusCode: response.statusCode,
    );
  }
}
