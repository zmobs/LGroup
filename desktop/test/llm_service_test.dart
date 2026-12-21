import 'dart:convert';

import 'package:dobuilder_app_kit/models/llm_config.dart';
import 'package:dobuilder_app_kit/services/llm/llm_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  test('sends an OpenAI-compatible request and parses the answer', () async {
    late http.Request captured;
    final client = MockClient((request) async {
      captured = request;
      return http.Response(
        jsonEncode({
          'choices': [
            {
              'message': {'content': '# 结果\n\n这是一个测试文件。'},
            },
          ],
        }),
        200,
        headers: {'content-type': 'application/json; charset=utf-8'},
      );
    });
    final service = LlmService(client: client);

    final answer = await service.complete(
      config: const LlmConfig(
        baseUrl: 'https://api.example.com/v1/',
        apiKey: 'test-key',
        model: 'test-model',
      ),
      messages: [
        {'role': 'user', 'content': 'hello'},
      ],
    );

    expect(answer, '# 结果\n\n这是一个测试文件。');
    expect(
      captured.url.toString(),
      'https://api.example.com/v1/chat/completions',
    );
    expect(captured.headers['Authorization'], 'Bearer test-key');
    final body = jsonDecode(captured.body) as Map<String, dynamic>;
    expect(body['model'], 'test-model');
    expect(body['stream'], isFalse);
  });

  test('adds the OpenCode session header for opencode.ai endpoints', () async {
    final captured = <http.Request>[];
    final client = MockClient((request) async {
      captured.add(request);
      return http.Response(
        jsonEncode({
          'choices': [
            {
              'message': {'content': 'ok'},
            },
          ],
        }),
        200,
        headers: {'content-type': 'application/json; charset=utf-8'},
      );
    });
    final service = LlmService(client: client, sessionId: 'session-abc');
    const config = LlmConfig(
      baseUrl: 'https://opencode.ai/zen/go/v1',
      apiKey: 'test-key',
      model: 'test-model',
    );

    await service.complete(
      config: config,
      messages: [
        {'role': 'user', 'content': 'hello'},
      ],
    );
    await service.complete(
      config: config,
      messages: [
        {'role': 'user', 'content': 'again'},
      ],
    );

    expect(captured, hasLength(2));
    expect(captured[0].headers['x-opencode-session'], 'session-abc');
    expect(captured[1].headers['x-opencode-session'], 'session-abc');
    expect(captured[0].headers['User-Agent'], contains('DoBuilder/'));
  });

  test('leaves other providers untouched by OpenCode headers', () async {
    late http.Request captured;
    final client = MockClient((request) async {
      captured = request;
      return http.Response(
        jsonEncode({
          'choices': [
            {
              'message': {'content': 'ok'},
            },
          ],
        }),
        200,
        headers: {'content-type': 'application/json; charset=utf-8'},
      );
    });
    final service = LlmService(client: client);

    await service.complete(
      config: const LlmConfig(
        baseUrl: 'https://api.example.com/v1',
        apiKey: 'test-key',
        model: 'test-model',
      ),
      messages: [
        {'role': 'user', 'content': 'hello'},
      ],
    );

    expect(captured.headers.containsKey('x-opencode-session'), isFalse);
  });

  test('does not duplicate a full chat completions endpoint', () async {
    late Uri endpoint;
    final client = MockClient((request) async {
      endpoint = request.url;
      return http.Response(
        jsonEncode({
          'choices': [
            {
              'message': {'content': 'ok'},
            },
          ],
        }),
        200,
        headers: {'content-type': 'application/json; charset=utf-8'},
      );
    });
    final service = LlmService(client: client);

    await service.complete(
      config: const LlmConfig(
        baseUrl: 'https://api.example.com/v1/chat/completions',
        model: 'test-model',
      ),
      messages: [
        {'role': 'user', 'content': 'hello'},
      ],
    );

    expect(endpoint.toString(), 'https://api.example.com/v1/chat/completions');
  });

  test('surfaces the api error message', () async {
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
        config: const LlmConfig(
          baseUrl: 'https://api.example.com/v1',
          model: 'test-model',
        ),
        messages: [
          {'role': 'user', 'content': 'hello'},
        ],
      ),
      throwsA(
        isA<LlmException>().having(
          (error) => error.message,
          'message',
          contains('invalid api key'),
        ),
      ),
    );
  });

  test(
    'ping sends a minimal request and accepts a successful response',
    () async {
      late http.Request captured;
      final client = MockClient((request) async {
        captured = request;
        return http.Response(
          jsonEncode({
            'choices': [
              {
                'message': {'content': 'p'},
              },
            ],
          }),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );
      });
      final service = LlmService(client: client);

      await service.ping(
        config: const LlmConfig(
          baseUrl: 'https://api.example.com/v1',
          apiKey: 'test-key',
          model: 'test-model',
        ),
      );

      expect(
        captured.url.toString(),
        'https://api.example.com/v1/chat/completions',
      );
      expect(captured.headers['Authorization'], 'Bearer test-key');
      final body = jsonDecode(captured.body) as Map<String, dynamic>;
      expect(body['model'], 'test-model');
      expect(body['max_tokens'], 1);
    },
  );

  test('ping reports an invalid api key', () async {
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
      service.ping(
        config: const LlmConfig(
          baseUrl: 'https://api.example.com/v1',
          model: 'test-model',
        ),
      ),
      throwsA(
        isA<LlmException>().having(
          (error) => error.message,
          'message',
          contains('API Key'),
        ),
      ),
    );
  });

  test('ping reports a missing model or endpoint', () async {
    final client = MockClient((request) async {
      return http.Response(
        jsonEncode({
          'error': {'message': 'model not found'},
        }),
        404,
        headers: {'content-type': 'application/json; charset=utf-8'},
      );
    });
    final service = LlmService(client: client);

    await expectLater(
      service.ping(
        config: const LlmConfig(
          baseUrl: 'https://api.example.com/v1',
          model: 'missing-model',
        ),
      ),
      throwsA(
        isA<LlmException>().having(
          (error) => error.message,
          'message',
          contains('模型名称不存在'),
        ),
      ),
    );
  });
}
