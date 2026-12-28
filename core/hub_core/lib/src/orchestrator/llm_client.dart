import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:http/http.dart' as http;

/// Hub 侧模型服务配置（对齐桌面 `LlmConfig` 字段；密钥仅在 Hub 本机 `llm.json` 保存）。
class HubLlmConfig {
  const HubLlmConfig({
    this.providerId = '',
    this.baseUrl = '',
    this.apiKey = '',
    this.model = '',
    this.keyLocked = false,
  });

  final String providerId;
  final String baseUrl;
  final String apiKey;
  final String model;

  /// `true` 表示桌面端保险箱未解锁，密钥暂时不可用。
  final bool keyLocked;

  bool get isConfigured =>
      baseUrl.trim().isNotEmpty && model.trim().isNotEmpty && !keyLocked;

  factory HubLlmConfig.fromJson(Map<String, dynamic> json) => HubLlmConfig(
    providerId: '${json['providerId'] ?? ''}'.trim(),
    baseUrl: '${json['baseUrl'] ?? ''}'.trim(),
    apiKey: '${json['apiKey'] ?? ''}'.trim(),
    model: '${json['model'] ?? ''}'.trim(),
    keyLocked: json['keyLocked'] == true,
  );

  /// [maskSecret] 为 true 时不输出 API Key（用于状态查询/日志）。
  Map<String, dynamic> toJson({bool maskSecret = false}) => <String, dynamic>{
    'providerId': providerId,
    'baseUrl': baseUrl,
    'apiKey': maskSecret ? '' : apiKey,
    'model': model,
    'keyLocked': keyLocked,
  };

  HubLlmConfig copyWith({
    String? providerId,
    String? baseUrl,
    String? apiKey,
    String? model,
    bool? keyLocked,
  }) => HubLlmConfig(
    providerId: providerId ?? this.providerId,
    baseUrl: baseUrl ?? this.baseUrl,
    apiKey: apiKey ?? this.apiKey,
    model: model ?? this.model,
    keyLocked: keyLocked ?? this.keyLocked,
  );
}

/// 模型调用失败：消息面向用户可读（不含密钥），由 Orchestrator 统一投影成
/// 「模型服务不可用：…」的提示，与云端服务器无关。
class HubLlmException implements Exception {
  const HubLlmException(this.message, {this.statusCode});

  final String message;
  final int? statusCode;

  @override
  String toString() => message;
}

/// 模型要求执行的一次工具调用。
class HubLlmToolCall {
  const HubLlmToolCall({
    required this.id,
    required this.name,
    required this.args,
  });

  final String id;
  final String name;
  final Map<String, dynamic> args;
}

/// 一轮模型返回：纯文本或一批工具调用。
class HubLlmTurn {
  const HubLlmTurn({this.content, this.toolCalls = const <HubLlmToolCall>[]});

  final String? content;
  final List<HubLlmToolCall> toolCalls;

  bool get hasToolCalls => toolCalls.isNotEmpty;
}

/// Hub 侧模型客户端抽象（测试可注入假实现，生产默认 [HttpHubLlmClient]）。
abstract interface class HubLlmClient {
  Future<HubLlmTurn> completeWithTools({
    required HubLlmConfig config,
    required List<Map<String, dynamic>> messages,
    required List<Map<String, dynamic>> tools,
    int maxTokens = 700,
    double temperature = 0.2,
    Duration? timeout,
  });

  void close();
}

/// OpenAI 兼容 `/chat/completions` 直连客户端（纯 Dart，不依赖 app_kit/Flutter）。
class HttpHubLlmClient implements HubLlmClient {
  HttpHubLlmClient({http.Client? client, Random? random})
    : _client = client ?? http.Client(),
      _ownsClient = client == null,
      _sessionId = _generateSessionId(random ?? Random.secure());

  final http.Client _client;
  final bool _ownsClient;
  final String _sessionId;

  static const Duration defaultTimeout = Duration(seconds: 90);

  @override
  void close() {
    if (_ownsClient) {
      _client.close();
    }
  }

  @override
  Future<HubLlmTurn> completeWithTools({
    required HubLlmConfig config,
    required List<Map<String, dynamic>> messages,
    required List<Map<String, dynamic>> tools,
    int maxTokens = 700,
    double temperature = 0.2,
    Duration? timeout,
  }) async {
    if (!config.isConfigured) {
      throw HubLlmException(
        config.keyLocked ? '模型密钥已锁定，请在桌面应用解锁保险箱后重试' : '模型服务未配置（缺少 API 地址或模型名）',
      );
    }
    final endpoint = resolveHubLlmEndpoint(config.baseUrl);
    final body = <String, dynamic>{
      'model': config.model,
      'messages': messages,
      if (tools.isNotEmpty) 'tools': tools,
      if (tools.isNotEmpty) 'tool_choice': 'auto',
      'temperature': temperature,
      'max_tokens': maxTokens,
      'stream': false,
    };
    http.Response response;
    try {
      response = await _client
          .post(
            endpoint,
            headers: _buildHeaders(config, endpoint),
            body: jsonEncode(body),
          )
          .timeout(timeout ?? defaultTimeout);
    } on TimeoutException {
      throw const HubLlmException('模型服务请求超时');
    } on HubLlmException {
      rethrow;
    } on Object catch (error) {
      throw HubLlmException('无法连接模型服务：$error');
    }
    if (response.statusCode < 200 || response.statusCode >= 300) {
      final snippet = _excerpt(response.body);
      throw HubLlmException(
        'HTTP ${response.statusCode}${snippet.isEmpty ? '' : '：$snippet'}',
        statusCode: response.statusCode,
      );
    }
    final Object? decoded;
    try {
      decoded = jsonDecode(utf8.decode(response.bodyBytes));
    } on FormatException {
      throw const HubLlmException('模型返回了非 JSON 响应');
    }
    final turn = parseHubLlmTurn(decoded);
    if (turn == null) {
      throw const HubLlmException('模型没有返回有效内容');
    }
    return turn;
  }

  /// 解析 OpenAI 兼容响应：`choices[0].message.{content, tool_calls}`。
  static HubLlmTurn? parseHubLlmTurn(Object? decoded) {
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
    final calls = <HubLlmToolCall>[];
    String? content;
    if (message is Map) {
      final rawContent = message['content'];
      if (rawContent is String) {
        content = rawContent;
      }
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
            HubLlmToolCall(
              id: rawId is String && rawId.isNotEmpty
                  ? rawId
                  : 'call_${calls.length}',
              name: name,
              args: parseHubToolArguments(function['arguments']),
            ),
          );
        }
      }
    }
    if (calls.isEmpty && (content == null || content.trim().isEmpty)) {
      return null;
    }
    return HubLlmTurn(content: content, toolCalls: calls);
  }

  /// 工具参数可能是 JSON 字符串或已解析 Map；非法/缺失一律按空参数处理。
  static Map<String, dynamic> parseHubToolArguments(Object? raw) {
    if (raw is Map) {
      return Map<String, dynamic>.from(raw);
    }
    if (raw is String && raw.trim().isNotEmpty) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is Map) {
          return Map<String, dynamic>.from(decoded);
        }
      } on FormatException {
        // 落到空参数。
      }
    }
    return <String, dynamic>{};
  }

  static Uri resolveHubLlmEndpoint(String baseUrl) {
    final uri = Uri.tryParse(baseUrl.trim());
    if (uri == null ||
        !uri.hasScheme ||
        (uri.scheme != 'http' && uri.scheme != 'https') ||
        uri.host.isEmpty) {
      throw const HubLlmException('模型 API 地址无效，请填写 http 或 https 开头的完整地址');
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

  Map<String, String> _buildHeaders(HubLlmConfig config, Uri endpoint) {
    final headers = <String, String>{
      'Content-Type': 'application/json; charset=utf-8',
      'Accept': 'application/json',
    };
    if (config.apiKey.isNotEmpty) {
      headers['Authorization'] = 'Bearer ${config.apiKey}';
    }
    final host = endpoint.host.toLowerCase();
    if (host == 'opencode.ai' || host.endsWith('.opencode.ai')) {
      headers['User-Agent'] = 'LGroup-Hub';
      headers['x-opencode-session'] = _sessionId;
    }
    return headers;
  }

  static String _excerpt(String raw) {
    final text = raw.trim();
    if (text.length <= 300) {
      return text;
    }
    return '${text.substring(0, 300)}…';
  }

  static String _generateSessionId(Random random) {
    final bytes = List<int>.generate(16, (_) => random.nextInt(256));
    final hex = bytes
        .map((byte) => byte.toRadixString(16).padLeft(2, '0'))
        .join();
    return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-'
        '${hex.substring(12, 16)}-${hex.substring(16, 20)}-'
        '${hex.substring(20)}';
  }
}
