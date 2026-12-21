import 'dart:convert';

import 'package:dobuilder_app_kit/models/chat_models.dart';
import 'package:dobuilder_satellite_core/dobuilder_satellite_core.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

/// 产物索引客户端：地址、鉴权头、各种状态码的兜底语义。
///
/// 这条链路只影响平台卡片头部一行文案，最要紧的是**别把「读不到」当成「没有」**，
/// 也别让 404（旧部署）把整页拉红。
void main() {
  const credentials = ChatCredentials(
    serverUrl: 'https://chat.test.dev',
    terminalId: 'term_1',
    token: 'tok_1',
  );

  Map<String, dynamic> entry({
    String platform = 'macos',
    String kind = 'agent',
  }) {
    return <String, dynamic>{
      'platform': platform,
      'arch': 'arm64',
      'kind': kind,
      'sha': 'abcdef1234567890',
      'file': 'DoBuilder-Agent-$platform-$kind.zip',
      'size': 2048,
      'sha256': 'a' * 64,
      'builtAt': 1765600000000,
      'runner': 'macos-latest',
    };
  }

  group('fetchLatest', () {
    test('请求打到 /api/artifacts/latest，带终端凭据，解析出产物列表', () async {
      late Uri requested;
      late Map<String, String> headers;
      final service = ArtifactIndexService(
        client: MockClient((request) async {
          requested = request.url;
          headers = request.headers;
          return http.Response(
            jsonEncode(<String, dynamic>{
              'artifacts': <dynamic>[entry(), entry(kind: 'app')],
            }),
            200,
            headers: const <String, String>{'content-type': 'application/json'},
          );
        }),
      );

      final artifacts = await service.fetchLatest(credentials: credentials);

      expect(
        requested.toString(),
        'https://chat.test.dev/api/artifacts/latest',
      );
      expect(headers['x-terminal-id'], 'term_1');
      expect(headers['x-terminal-token'], 'tok_1');
      expect(artifacts, hasLength(2));
      expect(artifacts.first.shortSha, 'abcdef1');
      expect(artifacts.last.isApp, isTrue);
    });

    test('服务端地址末尾带斜杠也不会拼出双斜杠', () async {
      late Uri requested;
      final service = ArtifactIndexService(
        client: MockClient((request) async {
          requested = request.url;
          return http.Response('{"artifacts":[]}', 200);
        }),
      );

      await service.fetchLatest(
        credentials: const ChatCredentials(
          serverUrl: 'https://chat.test.dev/',
          terminalId: 'term_1',
          token: 'tok_1',
        ),
      );

      expect(
        requested.toString(),
        'https://chat.test.dev/api/artifacts/latest',
      );
    });

    test('404（旧部署没有这个接口）返回空列表，不抛错', () async {
      final service = ArtifactIndexService(
        client: MockClient((_) async => http.Response('Not Found', 404)),
      );

      expect(await service.fetchLatest(credentials: credentials), isEmpty);
    });

    test('401 / 403 抛凭据错误，界面据此显示「未知」', () async {
      for (final status in <int>[401, 403]) {
        final service = ArtifactIndexService(
          client: MockClient(
            (_) async => http.Response('{"error":"no"}', status),
          ),
        );
        await expectLater(
          service.fetchLatest(credentials: credentials),
          throwsA(isA<ArtifactIndexException>()),
        );
      }
    });

    test('500 抛带状态码的错误', () async {
      final service = ArtifactIndexService(
        client: MockClient((_) async => http.Response('boom', 500)),
      );
      await expectLater(
        service.fetchLatest(credentials: credentials),
        throwsA(
          isA<ArtifactIndexException>().having(
            (error) => error.message,
            'message',
            contains('500'),
          ),
        ),
      );
    });

    test('单条坏数据被跳过，好数据照常返回', () async {
      final service = ArtifactIndexService(
        client: MockClient(
          (_) async => http.Response(
            jsonEncode(<String, dynamic>{
              'artifacts': <dynamic>[
                <String, dynamic>{'platform': 'macos'},
                entry(),
              ],
            }),
            200,
          ),
        ),
      );

      final artifacts = await service.fetchLatest(credentials: credentials);
      expect(artifacts, hasLength(1));
      expect(artifacts.single.platform, 'macos');
    });

    test('返回体不是对象时抛格式错误', () async {
      final service = ArtifactIndexService(
        client: MockClient((_) async => http.Response('[]', 200)),
      );
      await expectLater(
        service.fetchLatest(credentials: credentials),
        throwsA(isA<ArtifactIndexException>()),
      );
    });

    test('没有 artifacts 字段时按空列表处理', () async {
      final service = ArtifactIndexService(
        client: MockClient((_) async => http.Response('{"ok":true}', 200)),
      );
      expect(await service.fetchLatest(credentials: credentials), isEmpty);
    });
  });
}
