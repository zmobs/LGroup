import 'dart:convert';

import 'package:dobuilder_app_kit/models/llm_usage.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('解析 OpenAI 风格的 usage', () {
    final usage = LlmUsage.parseResponse({
      'usage': {
        'prompt_tokens': 120,
        'completion_tokens': 30,
        'total_tokens': 150,
      },
    });

    expect(usage, isNotNull);
    expect(usage!.inputTokens, 120);
    expect(usage.outputTokens, 30);
    expect(usage.totalTokens, 150);
    expect(usage.combinedTotal, 150);
    expect(usage.estimated, isFalse);
  });

  test('解析 Anthropic 风格与字符串数字', () {
    final usage = LlmUsage.parseResponse({
      'usage': {'input_tokens': '88', 'output_tokens': 12},
    });

    expect(usage?.inputTokens, 88);
    expect(usage?.outputTokens, 12);
    expect(usage?.combinedTotal, 100);
  });

  test('解析 Ollama 原生字段（在响应顶层）', () {
    final usage = LlmUsage.parseResponse({
      'prompt_eval_count': 64,
      'eval_count': 16,
      'message': {'content': 'hi'},
    });

    expect(usage?.inputTokens, 64);
    expect(usage?.outputTokens, 16);
  });

  test('解析缓存命中与推理 token', () {
    final usage = LlmUsage.parseResponse({
      'usage': {
        'prompt_tokens': 1000,
        'completion_tokens': 200,
        'prompt_tokens_details': {'cached_tokens': 768},
        'completion_tokens_details': {'reasoning_tokens': 128},
      },
    });

    expect(usage?.inputTokens, 1000);
    expect(usage?.cachedInputTokens, 768);
    expect(usage?.reasoningTokens, 128);
  });

  test('解析 DeepSeek 的缓存命中字段', () {
    final usage = LlmUsage.parseResponse({
      'usage': {
        'prompt_tokens': 1000,
        'completion_tokens': 200,
        'prompt_cache_hit_tokens': 512,
      },
    });

    expect(usage?.cachedInputTokens, 512);
  });

  test('没有 usage 字段时返回 null，交给调用方估算', () {
    expect(LlmUsage.parseResponse({'choices': []}), isNull);
    expect(LlmUsage.parseResponse(null), isNull);
    expect(LlmUsage.parseResponse('nope'), isNull);
  });

  test('估算按中英文字符区分，并标记 estimated', () {
    final usage = LlmUsage.estimate(
      messages: const <Map<String, dynamic>>[
        {'role': 'system', 'content': '你是设备助手'},
        {'role': 'user', 'content': 'ping pong please'},
      ],
      tools: const <Map<String, dynamic>>[
        <String, dynamic>{
          'type': 'function',
          'function': <String, dynamic>{'name': 'device_info'},
        },
      ],
      content: '本机内存 32 GB。',
    );

    expect(usage.estimated, isTrue);
    // 中文按 1 token/字，英文约 4 字符/token，量级应明显大于 0 且小于字符总数。
    expect(usage.inputTokens, greaterThan(6));
    expect(usage.outputTokens, greaterThan(0));
    expect(usage.inputTokens, lessThan(200));
  });

  test('落盘格式可往返，且兼容旧版原始 usage 字段', () {
    const usage = LlmUsage(
      inputTokens: 10,
      outputTokens: 4,
      totalTokens: 14,
      estimated: true,
    );
    final restored = LlmUsage.fromMap(
      jsonDecode(jsonEncode(usage.toJson())) as Map<String, dynamic>,
    );
    expect(restored?.inputTokens, 10);
    expect(restored?.totalTokens, 14);
    expect(restored?.estimated, isTrue);

    // 旧版本直接把服务端 usage 原样落盘，也要能读出来。
    final legacy = LlmUsage.fromMap(const <String, dynamic>{
      'prompt_tokens': 120,
      'completion_tokens': 30,
    });
    expect(legacy?.inputTokens, 120);
    expect(legacy?.outputTokens, 30);
  });

  test('反复落盘不会让 raw 层层嵌套', () {
    final first = LlmUsage.parseResponse({
      'usage': {'prompt_tokens': 10, 'completion_tokens': 2},
    })!;
    final second = LlmUsage.fromMap(
      jsonDecode(jsonEncode(first.toJson())) as Map<String, dynamic>,
    )!;
    final third = LlmUsage.fromMap(
      jsonDecode(jsonEncode(second.toJson())) as Map<String, dynamic>,
    )!;

    expect(third.inputTokens, 10);
    expect(third.outputTokens, 2);
    expect(third.raw?['prompt_tokens'], 10);
    expect(third.raw?.containsKey('raw'), isFalse);
  });

  test('非法数值按缺失处理，不当成 0', () {
    final usage = LlmUsage.fromMap(const <String, dynamic>{
      'prompt_tokens': -5,
      'completion_tokens': 'abc',
    });
    expect(usage, isNull);
  });
}
