import 'dart:convert';

/// 一次大模型请求的 token 用量。
///
/// 优先用服务端返回的 `usage`；很多 OpenAI 兼容服务（本地 Ollama / LM Studio、
/// 部分网关）根本不回，或者字段名不同，所以这里统一成
/// [inputTokens] / [outputTokens] / [totalTokens]，并支持按字符估算兜底，
/// 估算结果用 [estimated] 标记，界面上会明确写「估算」而不是假装精确。
class LlmUsage {
  const LlmUsage({
    this.inputTokens,
    this.outputTokens,
    this.totalTokens,
    this.cachedInputTokens,
    this.reasoningTokens,
    this.estimated = false,
    this.raw,
  });

  /// 输入（prompt）token 数。
  final int? inputTokens;

  /// 输出（completion）token 数。
  final int? outputTokens;

  /// 服务端给的总数；没给时用输入 + 输出。
  final int? totalTokens;

  /// 命中缓存的输入 token（DeepSeek / OpenAI 的 cached tokens）。
  final int? cachedInputTokens;

  /// 推理模型单独计费的思考 token。
  final int? reasoningTokens;

  /// `true` 表示服务端没回 usage，数值是按字符估算的。
  final bool estimated;

  /// 服务端原始 usage 字段，排查计费差异时保留。
  final Map<String, dynamic>? raw;

  bool get isEmpty =>
      inputTokens == null && outputTokens == null && totalTokens == null;

  int? get combinedTotal {
    if (totalTokens != null) {
      return totalTokens;
    }
    if (inputTokens == null && outputTokens == null) {
      return null;
    }
    return (inputTokens ?? 0) + (outputTokens ?? 0);
  }

  /// 从响应体解析 usage，兼容几种常见的字段命名。
  ///
  /// 返回 null 表示响应里没有任何 token 字段，调用方应改用 [estimate]。
  static LlmUsage? parseResponse(Object? decoded) {
    if (decoded is! Map) {
      return null;
    }
    final usage = decoded['usage'];
    if (usage is Map) {
      final parsed = fromMap(Map<String, dynamic>.from(usage));
      if (parsed != null) {
        return parsed;
      }
    }
    // Ollama 原生接口把 prompt_eval_count / eval_count 放在顶层。
    return fromMap(Map<String, dynamic>.from(decoded));
  }

  /// 解析一份 usage 结构：既支持我们落盘的规范化字段，也支持服务端原始命名。
  static LlmUsage? fromMap(Map<String, dynamic> map) {
    final input = _firstInt(map, const <String>[
      'inputTokens',
      'prompt_tokens',
      'input_tokens',
      'prompt_eval_count',
    ]);
    final output = _firstInt(map, const <String>[
      'outputTokens',
      'completion_tokens',
      'output_tokens',
      'eval_count',
    ]);
    final total = _firstInt(map, const <String>['totalTokens', 'total_tokens']);
    final cached =
        _firstInt(map, const <String>['cachedInputTokens']) ??
        _nestedInt(map, 'prompt_tokens_details', 'cached_tokens') ??
        _nestedInt(map, 'input_tokens_details', 'cached_tokens') ??
        _firstInt(map, const <String>[
          'prompt_cache_hit_tokens',
          'cache_read_input_tokens',
        ]);
    final reasoning =
        _firstInt(map, const <String>['reasoningTokens']) ??
        _nestedInt(map, 'completion_tokens_details', 'reasoning_tokens') ??
        _nestedInt(map, 'output_tokens_details', 'reasoning_tokens');
    final estimated = map['estimated'] == true;
    if (input == null && output == null && total == null) {
      return null;
    }
    // 落盘格式把服务端原始字段收在 `raw` 里；优先复用它，避免反复读写的
    // 记录把 raw 一层层套下去越滚越大。
    final raw = map['raw'] is Map
        ? Map<String, dynamic>.from(map['raw'] as Map)
        : map;
    return LlmUsage(
      inputTokens: input,
      outputTokens: output,
      totalTokens: total,
      cachedInputTokens: cached,
      reasoningTokens: reasoning,
      estimated: estimated,
      raw: raw,
    );
  }

  /// 服务端没回 usage 时按字符估算，量级参考用。
  ///
  /// 规则是可解释的近似：中日韩字符约 1 token/字，其余字符约 4 字符/token；
  /// 工具定义也算输入，工具调用参数算输出。不要把估算值当成账单。
  static LlmUsage estimate({
    required List<Map<String, dynamic>> messages,
    List<Map<String, dynamic>> tools = const <Map<String, dynamic>>[],
    String? content,
    List<Map<String, dynamic>> toolCalls = const <Map<String, dynamic>>[],
  }) {
    final promptTexts = <String>[
      for (final message in messages) '${message['content'] ?? ''}',
      if (tools.isNotEmpty) jsonEncode(tools),
    ];
    final outputTexts = <String>[
      ?content,
      for (final call in toolCalls)
        '${call['name'] ?? ''}${call['arguments'] ?? ''}',
    ];
    final input = estimateTokens(promptTexts);
    final output = estimateTokens(outputTexts);
    return LlmUsage(inputTokens: input, outputTokens: output, estimated: true);
  }

  /// 按文本内容估算 token 数。
  static int estimateTokens(Iterable<String> texts) {
    var tokens = 0.0;
    for (final text in texts) {
      for (final rune in text.runes) {
        tokens += _isCjk(rune) ? 1.0 : 0.25;
      }
    }
    return tokens.ceil();
  }

  /// 中日韩文字与全角标点：这类字符基本是「一个字一个 token」。
  static bool _isCjk(int rune) {
    return (rune >= 0x4E00 && rune <= 0x9FFF) ||
        (rune >= 0x3400 && rune <= 0x4DBF) ||
        (rune >= 0x3000 && rune <= 0x303F) ||
        (rune >= 0xFF00 && rune <= 0xFFEF);
  }

  static int? _firstInt(Map<String, dynamic> map, List<String> keys) {
    for (final key in keys) {
      final value = map[key];
      final parsed = _asInt(value);
      if (parsed != null) {
        return parsed;
      }
    }
    return null;
  }

  static int? _nestedInt(Map<String, dynamic> map, String parent, String key) {
    final nested = map[parent];
    if (nested is! Map) {
      return null;
    }
    return _asInt(nested[key]);
  }

  static int? _asInt(Object? value) {
    if (value is int) {
      return value >= 0 ? value : null;
    }
    if (value is num) {
      final rounded = value.round();
      return rounded >= 0 ? rounded : null;
    }
    if (value is String) {
      final parsed = int.tryParse(value.trim());
      return parsed != null && parsed >= 0 ? parsed : null;
    }
    return null;
  }

  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      if (inputTokens != null) 'inputTokens': inputTokens,
      if (outputTokens != null) 'outputTokens': outputTokens,
      if (totalTokens != null) 'totalTokens': totalTokens,
      if (cachedInputTokens != null) 'cachedInputTokens': cachedInputTokens,
      if (reasoningTokens != null) 'reasoningTokens': reasoningTokens,
      if (estimated) 'estimated': true,
      if (raw != null) 'raw': raw,
    };
  }
}
