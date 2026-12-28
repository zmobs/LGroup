import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:lgroup_chat_core/lgroup_chat_core.dart';

import '../hub_paths.dart';
import '../hub_version.dart';
import 'control_endpoint.dart';

/// 控制端点 `/v1/invoke` 的请求体（解析并校验后）。
class HubControlInvoke {
  const HubControlInvoke({
    required this.command,
    required this.args,
    required this.principalId,
    this.reqId,
  });

  final String command;
  final Map<String, dynamic> args;
  final String principalId;
  final String? reqId;
}

typedef HubControlInvokeHandler = FutureOr<Map<String, dynamic>> Function(
  HubControlInvoke invoke,
);

/// Hub daemon 回环控制端点（仅 127.0.0.1 + 每进程 token，0600 端点文件）。
///
/// 路由：
/// - `GET /healthz` 未鉴权存活探针（只返回服务名/协议，不含敏感信息）
/// - `GET /v1/health` 鉴权健康信息
/// - `GET /v1/status` 鉴权运行快照（供 `lgctl hub status` / 桌面 UI）
/// - `GET /v1/events` 鉴权 SSE 事件流（每条事件 `event: <type>` + JSON `data:`）
/// - `POST /v1/invoke` 鉴权命令入口 `{command, args, principalId?, reqId?}`
class HubControlServer {
  HubControlServer({
    required this.paths,
    required this.hubId,
    required this.schemaVersion,
    required this.onInvoke,
    this.events,
    this.onStatus,
    this.onShutdownRequested,
    this.version = kHubCoreVersion,
    this.clock,
    this.log,
    this.maxBodyBytes = 1024 * 1024,
  });

  final HubPaths paths;
  final String hubId;
  final int schemaVersion;
  final HubControlInvokeHandler onInvoke;

  /// 广播事件流（`hub.event` 等）；为 null 时 `/v1/events` 返回 404。
  final Stream<Map<String, dynamic>>? events;
  final FutureOr<Map<String, dynamic>> Function()? onStatus;
  final FutureOr<void> Function()? onShutdownRequested;
  final String version;
  final DateTime Function()? clock;
  final void Function(String level, String tag, String message)? log;
  final int maxBodyBytes;

  HttpServer? _server;
  HubControlEndpoint? _endpoint;
  DateTime? _startedAt;
  final Set<_SseConnection> _sseConnections = <_SseConnection>{};

  bool get isRunning => _server != null;

  HubControlEndpoint? get endpoint => _endpoint;

  Future<HubControlEndpoint> start() async {
    if (_server != null) {
      throw StateError('HubControlServer 已启动');
    }
    final startedAt = (clock ?? DateTime.now)();
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.autoCompress = false;
    final endpoint = HubControlEndpoint(
      service: kHubControlService,
      version: version,
      protocol: kHubProtocolMajor,
      pid: pid,
      host: '127.0.0.1',
      port: server.port,
      token: generateControlToken(),
      dataDirectory: paths.dataDirectory.path,
      startedAt: startedAt,
      hubId: hubId,
      schemaVersion: schemaVersion,
    );
    _server = server;
    _endpoint = endpoint;
    _startedAt = startedAt;
    try {
      await HubControlEndpoint.write(paths.endpointFile, endpoint);
      await paths.portFile.writeAsString('${endpoint.port}\n', flush: true);
    } catch (_) {
      _server = null;
      _endpoint = null;
      await server.close(force: true);
      rethrow;
    }
    server.listen(
      (HttpRequest request) {
        unawaited(_handleRequest(request, endpoint));
      },
      onError: (Object error, StackTrace stackTrace) {
        log?.call('WARN', 'Hub', '控制端点监听错误：$error');
      },
      cancelOnError: false,
    );
    log?.call('INFO', 'Hub', '控制端点已监听 127.0.0.1:${endpoint.port}');
    return endpoint;
  }

  Future<void> stop() async {
    final server = _server;
    final endpoint = _endpoint;
    final startedAt = _startedAt;
    _server = null;
    _endpoint = null;
    _startedAt = null;
    final connections = List<_SseConnection>.of(_sseConnections);
    _sseConnections.clear();
    for (final connection in connections) {
      await connection.close();
    }
    if (server != null) {
      await server.close(force: true);
    }
    if (endpoint != null) {
      await HubControlEndpoint.deleteIfOwned(
        paths.endpointFile,
        pid: endpoint.pid,
        port: endpoint.port,
      );
      try {
        if (await paths.portFile.exists()) {
          final raw = (await paths.portFile.readAsString()).trim();
          if (raw == '${endpoint.port}') {
            await paths.portFile.delete();
          }
        }
      } on Object {
        // 端口提示文件清理失败不影响停止。
      }
    }
    if (startedAt != null) {
      log?.call('INFO', 'Hub', '控制端点已停止');
    }
  }

  Future<void> _handleRequest(
    HttpRequest request,
    HubControlEndpoint endpoint,
  ) async {
    try {
      final remoteAddress = request.connectionInfo?.remoteAddress;
      if (remoteAddress == null ||
          !remoteAddress.isLoopback ||
          !isLoopbackHostHeader(
            request.headers.value(HttpHeaders.hostHeader),
          )) {
        await _sendError(request, 403, 'forbidden_host', '控制端点只接受本机回环请求');
        return;
      }
      final path = request.uri.path;
      if (request.method == 'GET' && path == '/healthz') {
        await _sendJson(request, HttpStatus.ok, <String, dynamic>{
          'ok': true,
          'service': kHubControlService,
          'protocol': kHubProtocolMajor,
          'version': version,
        });
        return;
      }
      if (!_isAuthorized(request, endpoint.token)) {
        await _sendError(request, 401, 'unauthorized', '缺少或错误的访问令牌');
        return;
      }
      if (request.method == 'GET' && path == '/v1/health') {
        await _sendJson(request, HttpStatus.ok, <String, dynamic>{
          'ok': true,
          'result': _health(endpoint),
        });
        return;
      }
      if (request.method == 'GET' && path == '/v1/status') {
        final status = onStatus == null
            ? <String, dynamic>{}
            : await onStatus!();
        await _sendJson(request, HttpStatus.ok, <String, dynamic>{
          'ok': true,
          'result': <String, dynamic>{...status, ..._health(endpoint)},
        });
        return;
      }
      if (request.method == 'GET' && path == '/v1/events') {
        await _serveEvents(request);
        return;
      }
      if (request.method == 'POST' && path == '/v1/invoke') {
        final body = await _readJsonBody(request);
        if (body == null) {
          return;
        }
        final invoke = _parseInvoke(body);
        final result = await onInvoke(invoke);
        await _sendJson(request, HttpStatus.ok, <String, dynamic>{
          'ok': true,
          'result': result,
        });
        if (invoke.command == 'hub.shutdown') {
          scheduleMicrotask(() {
            try {
              final pending = onShutdownRequested?.call();
              if (pending is Future<void>) {
                unawaited(pending);
              }
            } on Object catch (error) {
              log?.call('WARN', 'Hub', '关闭回调失败：$error');
            }
          });
        }
        return;
      }
      await _sendError(request, 404, 'not_found', '未知的控制端点路径');
    } on HubControlException catch (error) {
      await _sendError(request, error.statusCode, error.code, error.message);
    } on Object catch (error, stackTrace) {
      log?.call('ERROR', 'Hub', '处理控制请求失败：$error\n$stackTrace');
      await _sendError(request, 500, 'internal_error', '主终端服务内部错误');
    }
  }

  Future<void> _serveEvents(HttpRequest request) async {
    final stream = events;
    if (stream == null) {
      await _sendError(request, 404, 'events_unavailable', '事件流不可用');
      return;
    }
    final response = request.response;
    response.statusCode = HttpStatus.ok;
    response.headers.contentType = ContentType(
      'text',
      'event-stream',
      charset: 'utf-8',
    );
    response.headers.set(HttpHeaders.cacheControlHeader, 'no-cache');
    response.headers.set(HttpHeaders.connectionHeader, 'keep-alive');
    response.bufferOutput = false;
    late final _SseConnection connection;
    connection = _SseConnection(response, () {
      unawaited(_closeSseConnection(connection));
    });
    _sseConnections.add(connection);
    try {
      response.write(': connected\n\n');
      await response.flush();
    } on Object {
      _sseConnections.remove(connection);
      await connection.close();
      return;
    }
    connection.subscription = stream.listen(
      (Map<String, dynamic> event) {
        connection.send(event);
      },
      onError: (Object _) {
        unawaited(_closeSseConnection(connection));
      },
      onDone: () {
        unawaited(_closeSseConnection(connection));
      },
      cancelOnError: false,
    );
    // 订阅挂好之后立即发一条就绪事件：客户端据此确认事件流已建立（并忽略未知事件）。
    connection.send(<String, dynamic>{'type': 'stream.ready'});
    unawaited(
      response.done.then<void>(
        (_) => _closeSseConnection(connection),
        onError: (Object _) => _closeSseConnection(connection),
      ),
    );
  }

  Future<void> _closeSseConnection(_SseConnection connection) async {
    if (!_sseConnections.remove(connection)) {
      return;
    }
    await connection.close();
  }

  Map<String, dynamic> _health(HubControlEndpoint endpoint) {
    final now = (clock ?? DateTime.now)();
    return <String, dynamic>{
      'service': kHubControlService,
      'protocol': kHubProtocolMajor,
      'version': version,
      'pid': endpoint.pid,
      'hubId': hubId,
      'schemaVersion': schemaVersion,
      'startedAt': endpoint.startedAt.toUtc().toIso8601String(),
      'uptimeMs': now.difference(endpoint.startedAt).inMilliseconds,
      'protocolVersion': kHubProtocolMajor,
    };
  }

  bool _isAuthorized(HttpRequest request, String expectedToken) {
    final header = request.headers.value(HttpHeaders.authorizationHeader);
    if (header == null || !header.startsWith('Bearer ')) {
      return false;
    }
    final provided = header.substring('Bearer '.length).trim();
    return hubConstantTimeEquals(provided, expectedToken);
  }

  Future<Map<String, dynamic>?> _readJsonBody(HttpRequest request) async {
    final chunks = <int>[];
    await for (final chunk in request) {
      chunks.addAll(chunk);
      if (chunks.length > maxBodyBytes) {
        await _sendError(
          request,
          413,
          'payload_too_large',
          '请求体超过上限 $maxBodyBytes 字节',
        );
        return null;
      }
    }
    final raw = utf8.decode(chunks, allowMalformed: false);
    if (raw.trim().isEmpty) {
      return <String, dynamic>{};
    }
    final Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } on FormatException {
      await _sendError(request, 400, 'bad_json', '请求体不是合法 JSON');
      return null;
    }
    if (decoded is! Map) {
      await _sendError(request, 400, 'bad_json', '请求体必须是 JSON 对象');
      return null;
    }
    return Map<String, dynamic>.from(decoded);
  }

  HubControlInvoke _parseInvoke(Map<String, dynamic> body) {
    final command = body['command'];
    if (command is! String || command.trim().isEmpty) {
      throw const HubControlException('bad_command', 'command 必须是非空字符串');
    }
    final rawArgs = body['args'];
    final Map<String, dynamic> args;
    if (rawArgs == null) {
      args = <String, dynamic>{};
    } else if (rawArgs is Map) {
      args = Map<String, dynamic>.from(rawArgs);
    } else {
      throw const HubControlException('bad_args', 'args 必须是 JSON 对象');
    }
    final rawPrincipal = body['principalId'];
    final principalId = rawPrincipal is String && rawPrincipal.trim().isNotEmpty
        ? rawPrincipal.trim()
        : 'local';
    final rawReqId = body['reqId'];
    final String? reqId;
    if (rawReqId == null) {
      reqId = null;
    } else if (rawReqId is String) {
      reqId = rawReqId.trim().isEmpty ? null : rawReqId.trim();
    } else {
      throw const HubControlException('bad_req_id', 'reqId 必须是字符串');
    }
    return HubControlInvoke(
      command: command.trim(),
      args: args,
      principalId: principalId,
      reqId: reqId,
    );
  }

  Future<void> _sendError(
    HttpRequest request,
    int statusCode,
    String code,
    String message,
  ) async {
    await _sendJson(request, statusCode, <String, dynamic>{
      'ok': false,
      'error': <String, dynamic>{'code': code, 'message': message},
    });
  }

  Future<void> _sendJson(
    HttpRequest request,
    int statusCode,
    Map<String, dynamic> body,
  ) async {
    try {
      final response = request.response;
      response.statusCode = statusCode;
      response.headers.contentType = ContentType.json;
      response.headers.set(HttpHeaders.cacheControlHeader, 'no-store');
      response.write(jsonEncode(body));
      await response.close();
    } on Object {
      // 客户端提前断开时忽略。
    }
  }
}

/// 单条 SSE 连接：串行写入，写失败/客户端断开时自动清理。
class _SseConnection {
  _SseConnection(this.response, this.onFailed);

  final HttpResponse response;
  final void Function() onFailed;
  StreamSubscription<Map<String, dynamic>>? subscription;
  bool _closed = false;
  bool _closing = false;
  Future<void> _writeChain = Future<void>.value();

  void send(Map<String, dynamic> event) {
    if (_closed || _closing) {
      return;
    }
    final type = '${event['type'] ?? 'message'}'.replaceAll('\n', ' ');
    final payload = jsonEncode(event);
    _writeChain = _writeChain
        .then((_) async {
          if (_closed || _closing) {
            return;
          }
          try {
            response.write('event: $type\ndata: $payload\n\n');
            await response.flush();
          } on Object {
            _closed = true;
            onFailed();
          }
        })
        .catchError((Object _) {
          _closed = true;
          onFailed();
        });
  }

  Future<void> close() async {
    if (_closing) {
      return;
    }
    _closing = true;
    _closed = true;
    final active = subscription;
    subscription = null;
    try {
      await active?.cancel();
    } on Object {
      // 忽略取消订阅失败。
    }
    try {
      await response.close();
    } on Object {
      // 客户端已断开时关闭会失败，忽略。
    }
  }
}
