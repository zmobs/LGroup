import 'dart:convert';
import 'dart:io';

import 'package:dobuilder_app_kit/models/llm_config.dart';
import 'package:dobuilder_app_kit/models/llm_usage.dart';
import 'package:dobuilder_app_kit/services/llm/llm_service.dart';
import 'package:dobuilder_app_kit/services/llm/llm_trace.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

const _config = LlmConfig(
  baseUrl: 'https://api.example.com/v1',
  apiKey: 'test-key',
  model: 'test-model',
);

void main() {
  setUp(() async {
    await LlmTraceStore.instance.clear();
  });

  test('带工具的请求会记录 prompt、工具定义与模型返回', () async {
    final client = MockClient((request) async {
      return http.Response(
        jsonEncode({
          'choices': [
            {
              'message': {
                'content': '',
                'tool_calls': [
                  {
                    'id': 'call_1',
                    'type': 'function',
                    'function': {
                      'name': 'device_info',
                      'arguments': '{"scene":"chat"}',
                    },
                  },
                ],
              },
            },
          ],
          'usage': {'prompt_tokens': 12, 'completion_tokens': 3},
        }),
        200,
        headers: {'content-type': 'application/json; charset=utf-8'},
      );
    });
    final service = LlmService(client: client, sessionId: 'session-1');

    final turn = await service.completeWithTools(
      config: _config,
      source: '远程机器人',
      messages: <Map<String, dynamic>>[
        {'role': 'system', 'content': '你是设备助手'},
        {'role': 'user', 'content': '这台机器的内存多大？'},
      ],
      tools: <Map<String, dynamic>>[
        <String, dynamic>{
          'type': 'function',
          'function': <String, dynamic>{
            'name': 'device_info',
            'description': '读取设备信息',
            'parameters': <String, dynamic>{'type': 'object'},
          },
        },
      ],
    );

    expect(turn.hasToolCalls, isTrue);
    final entry = LlmTraceStore.instance.entries.single;
    expect(entry.source, '远程机器人');
    expect(entry.groupId, 'session-1');
    expect(entry.model, 'test-model');
    expect(entry.statusCode, 200);
    expect(entry.failed, isFalse);
    expect(entry.messages.first['role'], 'system');
    expect(entry.messages.first['content'], '你是设备助手');
    expect(entry.toolNames, <String>['device_info']);
    expect(entry.toolCalls.single['name'], 'device_info');
    expect(entry.toolCalls.single['arguments'], '{"scene":"chat"}');
    expect(entry.usage?.inputTokens, 12, reason: '服务端返回的 usage 要原样记下来');
    expect(entry.usage?.outputTokens, 3);
    expect(entry.usage?.estimated, isFalse);
    expect(entry.promptChars, greaterThan(0));
  });

  test('普通对话请求记录模型返回的文本', () async {
    final client = MockClient((request) async {
      return http.Response(
        jsonEncode({
          'choices': [
            {
              'message': {'content': '这是回答'},
            },
          ],
        }),
        200,
        headers: {'content-type': 'application/json; charset=utf-8'},
      );
    });
    final service = LlmService(client: client);

    final answer = await service.complete(
      config: _config,
      source: '聊天室机器人',
      messages: <Map<String, String>>[
        {'role': 'user', 'content': '你好'},
      ],
    );

    expect(answer, '这是回答');
    final entry = LlmTraceStore.instance.entries.single;
    expect(entry.source, '聊天室机器人');
    expect(entry.content, '这是回答');
    expect(entry.tools, isEmpty);
    // 服务端没回 usage：按字符估算兜底，并标记为估算，不能冒充精确值。
    expect(entry.usage, isNotNull);
    expect(entry.usage!.estimated, isTrue);
    expect(entry.usage!.inputTokens, greaterThan(0));
    expect(entry.usage!.outputTokens, greaterThan(0));
  });

  test('请求失败也留下记录，带状态码与错误原因', () async {
    final client = MockClient((request) async {
      return http.Response(
        jsonEncode({
          'error': {'message': 'invalid api key'},
        }),
        401,
        headers: {'content-type': 'application/json; charset=utf-8'},
      );
    });
    final service = LlmService(client: client);

    await expectLater(
      service.complete(
        config: _config,
        source: '聊天室机器人',
        messages: <Map<String, String>>[
          {'role': 'user', 'content': '你好'},
        ],
      ),
      throwsA(isA<LlmException>()),
    );

    final entry = LlmTraceStore.instance.entries.single;
    expect(entry.failed, isTrue);
    expect(entry.statusCode, 401);
    expect(entry.error, contains('invalid api key'));
    expect(entry.messages.single['content'], '你好');
    // 请求在服务端就被拒绝，没有产生 token 消耗，不能瞎估一个数出来。
    expect(entry.usage, isNull);
  });

  test('记录超过上限时丢弃最旧的条目', () {
    for (var index = 0; index < LlmTraceStore.maxEntries + 5; index++) {
      LlmTraceStore.instance.add(
        LlmTraceEntry(
          id: 'trace_$index',
          groupId: 'group',
          startedAt: DateTime(2026, 12, 1, 10, 0, index),
          durationMs: 10,
          source: '测试',
          model: 'm',
          endpoint: 'https://api.example.com/v1/chat/completions',
          messages: const <Map<String, dynamic>>[
            {'role': 'user', 'content': 'hi'},
          ],
          tools: const <Map<String, dynamic>>[],
        ),
      );
    }

    final entries = LlmTraceStore.instance.entries;
    expect(entries, hasLength(LlmTraceStore.maxEntries));
    expect(entries.first.id, 'trace_${LlmTraceStore.maxEntries + 4}');
  });

  test('记录落盘后能在下次启动恢复', () async {
    final directory = await Directory.systemTemp.createTemp(
      'do_builder_trace_',
    );
    addTearDown(() async {
      if (await directory.exists()) {
        await directory.delete(recursive: true);
      }
    });

    final store = LlmTraceStore.instance;
    await store.init(directory);
    await store.clear();
    expect(store.filePath, isNotNull);

    store.add(
      LlmTraceEntry(
        id: 'trace_saved',
        groupId: 'group',
        startedAt: DateTime(2026, 12, 1, 10, 0),
        durationMs: 12,
        source: '远程机器人',
        model: 'test-model',
        endpoint: 'https://api.example.com/v1/chat/completions',
        messages: const <Map<String, dynamic>>[
          {'role': 'system', 'content': '系统提示'},
        ],
        tools: const <Map<String, dynamic>>[],
        content: '落盘内容',
        usage: const LlmUsage(
          inputTokens: 120,
          outputTokens: 30,
          totalTokens: 150,
          cachedInputTokens: 64,
        ),
      ),
    );
    await store.flush();

    // 模拟重启：重新 init 同一目录，应当读回刚才那条。
    await store.init(directory);
    final restored = store.entries.single;
    expect(restored.id, 'trace_saved');
    expect(restored.content, '落盘内容');
    expect(restored.messages.single['content'], '系统提示');
    expect(restored.usage?.inputTokens, 120);
    expect(restored.usage?.outputTokens, 30);
    expect(restored.usage?.totalTokens, 150);
    expect(restored.usage?.cachedInputTokens, 64);
    expect(restored.usage?.estimated, isFalse);
  });

  test('超长文本按上限截断并留下标记', () {
    final long = 'x' * (LlmTraceStore.maxFieldChars + 20);
    final limited = LlmTraceStore.limitText(long);
    expect(limited.length, greaterThan(LlmTraceStore.maxFieldChars));
    expect(limited, contains('已截断'));
  });
}
