import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:http/http.dart' as http;

import '../../core/app_info.dart';
import '../../models/llm_agent.dart';
import '../../models/llm_config.dart';
import '../../models/llm_usage.dart';
import 'llm_trace.dart';

class LlmException implements Exception {
  const LlmException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// 模型要求执行的一次函数调用。
class LlmToolCall {
  const LlmToolCall({required this.id, required this.name, required this.args});

  /// 回填工具结果时必须原样带回的调用 id。
  final String id;

  /// 函数名，对应 `tools` 里声明的 `function.name`。
  final String name;

  /// 已解析成对象的参数（`arguments` 原始值是 JSON 字符串）。
  final Map<String, dynamic> args;
}

/// 一轮对话的产出：要么是纯文本，要么是一批待执行的工具调用。
class LlmTurnResult {
  const LlmTurnResult({this.content, this.toolCalls = const <LlmToolCall>[]});

  final String? content;
  final List<LlmToolCall> toolCalls;

  bool get hasToolCalls => toolCalls.isNotEmpty;
}

class LlmService {
  LlmService({
    http.Client? client,
    this.timeout = const Duration(seconds: 40),
    String? sessionId,
  }) : _client = client ?? http.Client(),
       sessionId = sessionId ?? _generateSessionId();

  final http.Client _client;
  final Duration timeout;

  /// 同一个实例内复用的会话标识，随 OpenCode 请求通过 `x-opencode-session`
  /// 上报，用于服务端路由与 prompt 缓存。
  final String sessionId;

  /// 记录 id 的自增序号：同一微秒内的并发请求也不会撞 id。
  int _traceSeq = 0;

  void close() => _client.close();

  static String _generateSessionId() {
    final random = math.Random.secure();
    final bytes = List<int>.generate(16, (_) => random.nextInt(256));
    bytes[6] = (bytes[6] & 0x0F) | 0x40;
    bytes[8] = (bytes[8] & 0x3F) | 0x80;
    final hex = bytes
        .map((byte) => byte.toRadixString(16).padLeft(2, '0'))
        .join();
    return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-'
        '${hex.substring(12, 16)}-${hex.substring(16, 20)}-${hex.substring(20)}';
  }

  /// OpenCode Go 要求带上会话头，否则直接返回 400；其他 OpenAI 兼容服务
  /// 不认识这个头，所以只对 `opencode.ai` 域名附加。
  static bool _isOpencodeHost(String host) {
    final normalized = host.toLowerCase();
    return normalized == 'opencode.ai' || normalized.endsWith('.opencode.ai');
  }

  Map<String, String> _buildHeaders(LlmConfig config, Uri endpoint) {
    final headers = <String, String>{
      'Content-Type': 'application/json; charset=utf-8',
      'Accept': 'application/json',
    };
    if (config.apiKey.isNotEmpty) {
      headers['Authorization'] = 'Bearer ${config.apiKey}';
    }
    if (_isOpencodeHost(endpoint.host)) {
      headers['User-Agent'] = 'DoBuilder/${AppInfo.version}';
      headers['x-opencode-session'] = sessionId;
    }
    return headers;
  }

  Future<void> unloadModel(LlmConfig config) async {
    if (!config.isConfigured) {
      return;
    }
    final endpoint = _resolveUnloadEndpoint(config.baseUrl);
    if (endpoint == null) {
      return;
    }
    try {
      await _client
          .post(
            endpoint,
            headers: const {'Content-Type': 'application/json; charset=utf-8'},
            body: jsonEncode({'model': config.model, 'keep_alive': 0}),
          )
          .timeout(timeout);
    } catch (_) {
      return;
    }
  }

  static Uri? _resolveUnloadEndpoint(String baseUrl) {
    final uri = Uri.tryParse(baseUrl.trim());
    if (uri == null || !uri.hasScheme || uri.host.isEmpty) {
      return null;
    }
    var path = uri.path;
    while (path.endsWith('/')) {
      path = path.substring(0, path.length - 1);
    }
    if (path.endsWith('/chat/completions')) {
      path = path.substring(0, path.length - '/chat/completions'.length);
    }
    if (path.endsWith('/v1')) {
      path = path.substring(0, path.length - 3);
    }
    return uri.replace(path: '$path/api/generate');
  }

  Future<String> complete({
    required LlmConfig config,
    required List<Map<String, String>> messages,
    int maxTokens = 700,
    double temperature = 0.2,
    String source = '',
    LlmAgentId? agent,
  }) async {
    if (!config.isConfigured) {
      throw const LlmException('尚未配置大模型 API 地址或模型名称');
    }

    final endpoint = _resolveEndpoint(config.baseUrl);
    final headers = _buildHeaders(config, endpoint);
    final traceMessages = _traceMessages(messages);
    final startedAt = DateTime.now();

    http.Response response;
    try {
      response = await _client
          .post(
            endpoint,
            headers: headers,
            body: jsonEncode({
              'model': config.model,
              'messages': messages,
              'temperature': temperature,
              'max_tokens': maxTokens,
              'stream': false,
            }),
          )
          .timeout(timeout);
    } on TimeoutException {
      throw _tracedFailure(
        startedAt: startedAt,
        source: source,
        agent: agent,
        config: config,
        endpoint: endpoint,
        messages: traceMessages,
        message: '请求大模型接口超时，请稍后重试',
      );
    } on SocketException catch (error) {
      throw _tracedFailure(
        startedAt: startedAt,
        source: source,
        agent: agent,
        config: config,
        endpoint: endpoint,
        messages: traceMessages,
        message: '无法连接大模型接口：${error.message}',
      );
    } on http.ClientException catch (error) {
      throw _tracedFailure(
        startedAt: startedAt,
        source: source,
        agent: agent,
        config: config,
        endpoint: endpoint,
        messages: traceMessages,
        message: '无法连接大模型接口：${error.message}',
      );
    }

    final body = utf8.decode(response.bodyBytes, allowMalformed: true);
    dynamic decoded;
    try {
      decoded = body.isEmpty ? null : jsonDecode(body);
    } catch (_) {
      decoded = null;
    }

    if (response.statusCode < 200 || response.statusCode >= 300) {
      final detail = _errorMessage(decoded);
      final message =
          '大模型接口返回 ${response.statusCode}${detail == null ? '' : '：$detail'}';
      throw _tracedFailure(
        startedAt: startedAt,
        source: source,
        agent: agent,
        config: config,
        endpoint: endpoint,
        messages: traceMessages,
        message: message,
        statusCode: response.statusCode,
        body: body,
      );
    }

    final content = _extractContent(decoded);
    if (content == null || content.trim().isEmpty) {
      throw _tracedFailure(
        startedAt: startedAt,
        source: source,
        agent: agent,
        config: config,
        endpoint: endpoint,
        messages: traceMessages,
        message: '大模型没有返回有效内容',
        statusCode: response.statusCode,
        body: body,
      );
    }
    _recordTrace(
      startedAt: startedAt,
      source: source,
      agent: agent,
      config: config,
      endpoint: endpoint,
      messages: traceMessages,
      content: content,
      statusCode: response.statusCode,
      usage: _usageFor(
        decoded: decoded,
        messages: traceMessages,
        content: content,
      ),
    );
    return content.trim();
  }

  /// 用一次最小请求验证地址、密钥与模型名是否可用。
  ///
  /// 不解析回答内容，只看 HTTP 状态：401/403 视为认证失败，404 视为地址或
  /// 模型不存在，其余非 2xx 直接带出服务端信息。
  Future<void> ping({
    required LlmConfig config,
    Duration? timeout,
    LlmAgentId? agent,
  }) async {
    if (!config.isConfigured) {
      throw const LlmException('请先填写 API 地址与模型名称');
    }

    final endpoint = _resolveEndpoint(config.baseUrl);
    final headers = _buildHeaders(config, endpoint);
    final traceMessages = _traceMessages(const <Map<String, String>>[
      {'role': 'user', 'content': 'ping'},
    ]);
    final startedAt = DateTime.now();

    http.Response response;
    try {
      response = await _client
          .post(
            endpoint,
            headers: headers,
            body: jsonEncode({
              'model': config.model,
              'messages': <Map<String, String>>[
                {'role': 'user', 'content': 'ping'},
              ],
              'max_tokens': 1,
              'stream': false,
            }),
          )
          .timeout(timeout ?? this.timeout);
    } on TimeoutException {
      throw _tracedFailure(
        startedAt: startedAt,
        source: '连接测试',
        agent: agent,
        config: config,
        endpoint: endpoint,
        messages: traceMessages,
        message: '连接大模型接口超时，请检查地址与网络',
      );
    } on SocketException catch (error) {
      throw _tracedFailure(
        startedAt: startedAt,
        source: '连接测试',
        agent: agent,
        config: config,
        endpoint: endpoint,
        messages: traceMessages,
        message: '无法连接大模型接口：${error.message}',
      );
    } on http.ClientException catch (error) {
      throw _tracedFailure(
        startedAt: startedAt,
        source: '连接测试',
        agent: agent,
        config: config,
        endpoint: endpoint,
        messages: traceMessages,
        message: '无法连接大模型接口：${error.message}',
      );
    }

    final body = utf8.decode(response.bodyBytes, allowMalformed: true);
    dynamic decoded;
    try {
      decoded = body.isEmpty ? null : jsonDecode(body);
    } catch (_) {
      decoded = null;
    }

    if (response.statusCode == 401 || response.statusCode == 403) {
      final detail = _errorMessage(decoded);
      throw _tracedFailure(
        startedAt: startedAt,
        source: '连接测试',
        agent: agent,
        config: config,
        endpoint: endpoint,
        messages: traceMessages,
        message: '认证失败，请检查 API Key${detail == null ? '' : '：$detail'}',
        statusCode: response.statusCode,
        body: body,
      );
    }
    if (response.statusCode == 404) {
      throw _tracedFailure(
        startedAt: startedAt,
        source: '连接测试',
        agent: agent,
        config: config,
        endpoint: endpoint,
        messages: traceMessages,
        message: '接口地址或模型名称不存在，请检查后重试',
        statusCode: response.statusCode,
        body: body,
      );
    }
    if (response.statusCode < 200 || response.statusCode >= 300) {
      final detail = _errorMessage(decoded);
      final message =
          '大模型接口返回 ${response.statusCode}${detail == null ? '' : '：$detail'}';
      throw _tracedFailure(
        startedAt: startedAt,
        source: '连接测试',
        agent: agent,
        config: config,
        endpoint: endpoint,
        messages: traceMessages,
        message: message,
        statusCode: response.statusCode,
        body: body,
      );
    }
    _recordTrace(
      startedAt: startedAt,
      source: '连接测试',
      agent: agent,
      config: config,
      endpoint: endpoint,
      messages: traceMessages,
      statusCode: response.statusCode,
      usage: _usageFor(decoded: decoded, messages: traceMessages),
    );
  }

  /// 带 function calling 的一轮对话请求。
  ///
  /// 与 [complete] 的区别：请求体多一个 `tools` 字段，响应里可能不是纯文本而是
  /// 一批 `tool_calls`。所以「空 content」在这里是**正常分支**，不能像 [complete]
  /// 那样直接当成失败抛出。
  Future<LlmTurnResult> completeWithTools({
    required LlmConfig config,
    required List<Map<String, dynamic>> messages,
    required List<Map<String, dynamic>> tools,
    int maxTokens = 700,
    double temperature = 0.2,
    Duration? timeout,
    String source = '',
    LlmAgentId? agent,
  }) async {
    if (!config.isConfigured) {
      throw const LlmException('尚未配置大模型 API 地址或模型名称');
    }

    final endpoint = _resolveEndpoint(config.baseUrl);
    final headers = _buildHeaders(config, endpoint);
    final traceMessages = _traceMessages(messages);
    final startedAt = DateTime.now();

    http.Response response;
    try {
      response = await _client
          .post(
            endpoint,
            headers: headers,
            body: jsonEncode({
              'model': config.model,
              'messages': messages,
              'tools': tools,
              'tool_choice': 'auto',
              'temperature': temperature,
              'max_tokens': maxTokens,
              'stream': false,
            }),
          )
          .timeout(timeout ?? this.timeout);
    } on TimeoutException {
      throw _tracedFailure(
        startedAt: startedAt,
        source: source,
        agent: agent,
        config: config,
        endpoint: endpoint,
        messages: traceMessages,
        tools: tools,
        message: '请求大模型接口超时，请稍后重试',
      );
    } on SocketException catch (error) {
      throw _tracedFailure(
        startedAt: startedAt,
        source: source,
        agent: agent,
        config: config,
        endpoint: endpoint,
        messages: traceMessages,
        tools: tools,
        message: '无法连接大模型接口：${error.message}',
      );
    } on http.ClientException catch (error) {
      throw _tracedFailure(
        startedAt: startedAt,
        source: source,
        agent: agent,
        config: config,
        endpoint: endpoint,
        messages: traceMessages,
        tools: tools,
        message: '无法连接大模型接口：${error.message}',
      );
    }

    final body = utf8.decode(response.bodyBytes, allowMalformed: true);
    dynamic decoded;
    try {
      decoded = body.isEmpty ? null : jsonDecode(body);
    } catch (_) {
      decoded = null;
    }

    if (response.statusCode < 200 || response.statusCode >= 300) {
      final detail = _errorMessage(decoded);
      final message =
          '大模型接口返回 ${response.statusCode}${detail == null ? '' : '：$detail'}';
      throw _tracedFailure(
        startedAt: startedAt,
        source: source,
        agent: agent,
        config: config,
        endpoint: endpoint,
        messages: traceMessages,
        tools: tools,
        message: message,
        statusCode: response.statusCode,
        body: body,
      );
    }

    final turn = _extractTurn(decoded);
    if (turn == null) {
      throw _tracedFailure(
        startedAt: startedAt,
        source: source,
        agent: agent,
        config: config,
        endpoint: endpoint,
        messages: traceMessages,
        tools: tools,
        message: '大模型没有返回有效内容',
        statusCode: response.statusCode,
        body: body,
      );
    }
    final traceToolCalls = <Map<String, dynamic>>[
      for (final call in turn.toolCalls)
        <String, dynamic>{
          'id': call.id,
          'name': call.name,
          'arguments': jsonEncode(call.args),
        },
    ];
    _recordTrace(
      startedAt: startedAt,
      source: source,
      agent: agent,
      config: config,
      endpoint: endpoint,
      messages: traceMessages,
      tools: tools,
      content: turn.content,
      toolCalls: traceToolCalls,
      statusCode: response.statusCode,
      usage: _usageFor(
        decoded: decoded,
        messages: traceMessages,
        tools: tools,
        content: turn.content,
        toolCalls: traceToolCalls,
      ),
    );
    return turn;
  }

  /// 记录一次请求；[source] 为空时用「未标注」，界面上仍能分清来源。
  void _recordTrace({
    required DateTime startedAt,
    required String source,
    LlmAgentId? agent,
    required LlmConfig config,
    required Uri endpoint,
    required List<Map<String, dynamic>> messages,
    List<Map<String, dynamic>> tools = const <Map<String, dynamic>>[],
    String? content,
    List<Map<String, dynamic>> toolCalls = const <Map<String, dynamic>>[],
    LlmUsage? usage,
    int? statusCode,
    String? error,
  }) {
    final finishedAt = DateTime.now();
    LlmTraceStore.instance.add(
      LlmTraceEntry(
        id: 'trace_${finishedAt.microsecondsSinceEpoch}_${_traceSeq++}',
        // 同一个 LlmService 实例代表同一条调用链路（一次机器人任务里可能有
        // 多轮工具调用），用它做分组，界面上能看出它们是一伙的。
        groupId: sessionId,
        startedAt: startedAt,
        durationMs: finishedAt.difference(startedAt).inMilliseconds,
        source: source.trim().isEmpty ? '未标注' : source.trim(),
        agent: agent,
        model: config.model,
        endpoint: endpoint.replace(query: '', fragment: '').toString(),
        messages: messages,
        tools: tools,
        content: content == null ? null : LlmTraceStore.limitText(content),
        toolCalls: toolCalls,
        usage: usage,
        statusCode: statusCode,
        error: error,
      ),
    );
  }

  /// 失败也要留痕：先写记录，再把异常交给调用方处理。
  LlmException _tracedFailure({
    required DateTime startedAt,
    required String source,
    LlmAgentId? agent,
    required LlmConfig config,
    required Uri endpoint,
    required List<Map<String, dynamic>> messages,
    required String message,
    List<Map<String, dynamic>> tools = const <Map<String, dynamic>>[],
    int? statusCode,
    String? body,
  }) {
    _recordTrace(
      startedAt: startedAt,
      source: source,
      agent: agent,
      config: config,
      endpoint: endpoint,
      messages: messages,
      tools: tools,
      content: body == null || body.isEmpty ? null : body,
      statusCode: statusCode,
      error: message,
    );
    return LlmException(message);
  }

  static List<Map<String, dynamic>> _traceMessages(List<dynamic> messages) {
    return <Map<String, dynamic>>[
      for (final message in messages)
        if (message is Map) <String, dynamic>{...message},
    ];
  }

  /// 优先用服务端返回的 usage；没有就按字符估算，保证每条记录都有量级。
  static LlmUsage _usageFor({
    required Object? decoded,
    required List<Map<String, dynamic>> messages,
    List<Map<String, dynamic>> tools = const <Map<String, dynamic>>[],
    String? content,
    List<Map<String, dynamic>> toolCalls = const <Map<String, dynamic>>[],
  }) {
    return LlmUsage.parseResponse(decoded) ??
        LlmUsage.estimate(
          messages: messages,
          tools: tools,
          content: content,
          toolCalls: toolCalls,
        );
  }

  /// 解析一轮响应：有 tool_calls 就返回工具调用，否则返回纯文本。
  static LlmTurnResult? _extractTurn(dynamic decoded) {
    if (decoded is! Map) {
      return null;
    }
    final choices = decoded['choices'];
    if (choices is! List || choices.isEmpty) {
      return null;
    }
    final choice = choices.first;
    if (choice is! Map) {
      return null;
    }
    final message = choice['message'];
    final calls = <LlmToolCall>[];
    if (message is Map) {
      final rawCalls = message['tool_calls'];
      if (rawCalls is List) {
        for (final item in rawCalls) {
          if (item is! Map) {
            continue;
          }
          final function = item['function'];
          if (function is! Map) {
            continue;
          }
          final name = function['name'];
          if (name is! String || name.isEmpty) {
            continue;
          }
          final rawId = item['id'];
          calls.add(
            LlmToolCall(
              id: rawId is String && rawId.isNotEmpty
                  ? rawId
                  : 'call_${calls.length}',
              name: name,
              args: _parseToolArguments(function['arguments']),
            ),
          );
        }
      }
    }
    final rawContent = message is Map ? message['content'] : null;
    final content = _contentText(rawContent) ?? _contentText(choice['text']);
    if (calls.isNotEmpty) {
      return LlmTurnResult(content: content?.trim(), toolCalls: calls);
    }
    if (content == null || content.trim().isEmpty) {
      return null;
    }
    return LlmTurnResult(content: content.trim());
  }

  /// `arguments` 正常是 JSON 字符串；小模型可能给出空串或坏 JSON，按空参数处理。
  static Map<String, dynamic> _parseToolArguments(Object? raw) {
    if (raw is Map) {
      return Map<String, dynamic>.from(raw);
    }
    if (raw is! String || raw.trim().isEmpty) {
      return <String, dynamic>{};
    }
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        return Map<String, dynamic>.from(decoded);
      }
    } catch (_) {
      // 坏 JSON 交给调用方按「参数为空」兜底。
    }
    return <String, dynamic>{};
  }

  static Uri _resolveEndpoint(String baseUrl) {
    final raw = baseUrl.trim();
    final uri = Uri.tryParse(raw);
    if (uri == null ||
        !uri.hasScheme ||
        (uri.scheme != 'http' && uri.scheme != 'https') ||
        uri.host.isEmpty) {
      throw const LlmException('API 地址无效，请填写 http 或 https 开头的完整地址');
    }

    var path = uri.path;
    while (path.endsWith('/')) {
      path = path.substring(0, path.length - 1);
    }
    if (!path.endsWith('/chat/completions')) {
      path = '$path/chat/completions';
    }
    return uri.replace(path: path);
  }

  static String? _extractContent(dynamic decoded) {
    if (decoded is! Map) {
      return null;
    }
    final choices = decoded['choices'];
    if (choices is List && choices.isNotEmpty) {
      final choice = choices.first;
      if (choice is Map) {
        final message = choice['message'];
        if (message is Map) {
          final content = _contentText(message['content']);
          if (content != null && content.trim().isNotEmpty) {
            return content;
          }
        }
        final text = choice['text'];
        if (text is String && text.trim().isNotEmpty) {
          return text;
        }
      }
    }
    return _contentText(decoded['content']);
  }

  static String? _contentText(dynamic content) {
    if (content is String) {
      return content;
    }
    if (content is List) {
      final parts = <String>[];
      for (final item in content) {
        if (item is String) {
          parts.add(item);
        } else if (item is Map && item['text'] is String) {
          parts.add(item['text'] as String);
        }
      }
      return parts.isEmpty ? null : parts.join();
    }
    if (content is Map && content['text'] is String) {
      return content['text'] as String;
    }
    return null;
  }

  static String? _errorMessage(dynamic decoded) {
    if (decoded is! Map) {
      return null;
    }
    final error = decoded['error'];
    if (error is Map && error['message'] != null) {
      return _truncate('${error['message']}');
    }
    if (error is String) {
      return _truncate(error);
    }
    final message = decoded['message'];
    if (message is String && message.trim().isNotEmpty) {
      return _truncate(message);
    }
    return null;
  }

  static String _truncate(String value) {
    final trimmed = value.trim();
    return trimmed.length <= 200 ? trimmed : '${trimmed.substring(0, 200)}…';
  }
}
