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

  /// 订阅 `/v1/events` SSE 事件流（单次连接）。
  ///
  /// 事件是含 `type` 的 JSON Map；流在连接断开、服务停止或 HTTP 错误时结束/报错。
  /// 自动重连与重连后按 `localSeq` 补拉由上层客户端负责。
  ///
  /// 用控制器而非 `async*`：生成器阻塞在 `await for` 长连接上时，取消订阅会一直等到
  /// 下一条数据才完成；这里在 `onCancel` 里直接取消底层行订阅，立即断开连接。
  Stream<Map<String, dynamic>> events() {
    late final StreamController<Map<String, dynamic>> controller;
    StreamSubscription<String>? lineSubscription;
    var closed = false;

    void addEvent(Map<String, dynamic> event) {
      if (!closed && !controller.isClosed) {
        controller.add(event);
      }
    }

    Future<void> connect() async {
      try {
        final endpoint = await readEndpoint();
        if (closed) {
          return;
        }
        final HttpClientRequest request;
        try {
          request = await _client
              .getUrl(endpoint.uri('/v1/events'))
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
        request.headers.set(HttpHeaders.acceptHeader, 'text/event-stream');
        final HttpClientResponse response;
        try {
          response = await request.close().timeout(timeout);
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
        if (response.statusCode != HttpStatus.ok) {
          final text = await utf8.decodeStream(response);
          _throwHttpError(response.statusCode, text);
        }
        if (closed) {
          return;
        }
        var eventType = '';
        final dataLines = <String>[];
        Map<String, dynamic>? pending;
        void dispatch() {
          if (dataLines.isEmpty) {
            eventType = '';
            return;
          }
          final data = dataLines.join('\n');
          dataLines.clear();
          final type = eventType;
          eventType = '';
          final Object? decoded;
          try {
            decoded = jsonDecode(data);
          } on FormatException {
            return;
          }
          if (decoded is! Map) {
            return;
          }
          final map = Map<String, dynamic>.from(decoded);
          if (!map.containsKey('type') && type.isNotEmpty) {
            map['type'] = type;
          }
          pending = map;
        }

        lineSubscription = response
            .transform(utf8.decoder)
            .transform(const LineSplitter())
            .listen(
              (String line) {
                if (line.isEmpty) {
                  dispatch();
                  final event = pending;
                  pending = null;
                  if (event != null) {
                    addEvent(event);
                  }
                  return;
                }
                if (line.startsWith(':')) {
                  return;
                }
                if (line.startsWith('event:')) {
                  eventType = line.substring('event:'.length).trim();
                } else if (line.startsWith('data:')) {
                  final value = line.substring('data:'.length);
                  dataLines.add(
                    value.startsWith(' ') ? value.substring(1) : value,
                  );
                }
              },
              onError: (Object error, StackTrace stackTrace) {
                if (!closed && !controller.isClosed) {
                  controller.addError(error, stackTrace);
                }
                closed = true;
                if (!controller.isClosed) {
                  unawaited(controller.close());
                }
              },
              onDone: () {
                // 流正常结束前若最后一条事件没有空行，也尽量送达。
                dispatch();
                final last = pending;
                pending = null;
                if (last != null) {
                  addEvent(last);
                }
                closed = true;
                if (!controller.isClosed) {
                  unawaited(controller.close());
                }
              },
              cancelOnError: false,
            );
      } on Object catch (error, stackTrace) {
        if (!closed) {
          closed = true;
          if (!controller.isClosed) {
            controller.addError(error, stackTrace);
            await controller.close();
          }
        }
      }
    }

    controller = StreamController<Map<String, dynamic>>(
      onListen: () {
        unawaited(connect());
      },
      onCancel: () async {
        closed = true;
        final subscription = lineSubscription;
        lineSubscription = null;
        if (subscription != null) {
          try {
            await subscription.cancel();
          } on Object {
            // 底层连接已断开时忽略。
          }
        }
      },
    );
    return controller.stream;
  }

  Never _throwHttpError(int statusCode, String text) {
    String code = 'http_$statusCode';
    String message = '主终端服务返回 HTTP $statusCode';
    try {
      final decoded = text.trim().isEmpty ? null : jsonDecode(text);
      if (decoded is Map) {
        final error = decoded['error'];
        if (error is Map) {
          code = '${error['code'] ?? code}';
          message = '${error['message'] ?? message}';
        }
      }
    } on FormatException {
      // 使用默认 HTTP 错误。
    }
    throw HubControlException(code, message, statusCode: statusCode);
  }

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
