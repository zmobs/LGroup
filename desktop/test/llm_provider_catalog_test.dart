import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:lgroup_app_kit/services/llm/llm_provider_catalog.dart';

void main() {
  test('服务端目录：隐藏服务商不出现在下拉，但历史源仍可解析', () async {
    final directory = await Directory.systemTemp.createTemp('llm-catalog-');
    addTearDown(() async {
      if (await directory.exists()) {
        await directory.delete(recursive: true);
      }
    });
    final client = MockClient((request) async {
      expect(request.url.path, '/api/llm-providers');
      return http.Response(
        jsonEncode(<String, Object?>{
          'providers': <Object?>[
            <String, Object?>{
              'id': 'deepseek',
              'label': 'DeepSeek',
              'baseUrl': 'https://api.deepseek.com/v1',
              'models': <String>['deepseek-chat', 'deepseek-reasoner'],
              'enabled': true,
            },
            <String, Object?>{
              'id': 'openai',
              'label': 'OpenAI',
              'baseUrl': 'https://api.openai.com/v1',
              'models': <String>['gpt-4o-mini'],
              'enabled': false,
            },
          ],
        }),
        200,
        headers: <String, String>{'content-type': 'application/json'},
      );
    });
    final catalog = LlmProviderCatalog(
      client: client,
      dataDirectoryResolver: () async => directory,
      serverUrlResolver: (_) async => 'https://example.test',
    );
    await catalog.ensureLoaded();
    expect(
      catalog.selectableProviders().map((item) => item.id).toList(),
      <String>['deepseek', 'custom'],
    );
    expect(catalog.find('openai')?.enabled, isFalse);
    expect(catalog.resolve(providerId: 'openai', baseUrl: '').label, 'OpenAI');
    expect(
      catalog.find('deepseek')!.models.map((item) => item.id).toList(),
      <String>['deepseek-chat', 'deepseek-reasoner'],
    );
    expect(File('${directory.path}/llm/providers.json').existsSync(), isTrue);

    // 离线 / 服务端不可用时优先用缓存目录。
    final offline = LlmProviderCatalog(
      client: MockClient((_) async => http.Response('', 503)),
      dataDirectoryResolver: () async => directory,
      serverUrlResolver: (_) async => 'https://example.test',
    );
    await offline.ensureLoaded();
    expect(
      offline.selectableProviders().map((item) => item.id).toList(),
      <String>['deepseek', 'custom'],
    );
  });

  test('解析服务端条目时忽略非法项与保留的 custom', () {
    final parsed = LlmProviderCatalog.parseRemoteProviders(<Object?>[
      <String, Object?>{
        'id': 'custom',
        'label': '自定义',
        'baseUrl': 'https://example.com/v1',
        'enabled': true,
      },
      <String, Object?>{'id': 'broken', 'label': '', 'baseUrl': 'x'},
      <String, Object?>{
        'id': 'demo',
        'label': 'Demo',
        'baseUrl': 'https://demo.example/v1',
        'models': <Object?>['m1', 'm1', '', 2],
        'enabled': 1,
      },
    ]);
    expect(parsed.length, 1);
    expect(parsed.first.id, 'demo');
    expect(parsed.first.enabled, isTrue);
    expect(parsed.first.models.map((item) => item.id).toList(), <String>['m1']);
  });
}
