import 'dart:convert';

import 'package:dobuilder_plugin_publish_core/dobuilder_plugin_publish_core.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';

void main() {
  test('getRepo 读仓库，404 返回 null', () async {
    final client = GitHubClient(
      token: 'ghp_test',
      apiBase: 'https://api.test',
      client: MockClient((request) async {
        expect(request.url.path, '/repos/acme/demo');
        expect(request.headers['authorization'], 'Bearer ghp_test');
        return http.Response(
          jsonEncode(<String, Object?>{
            'full_name': 'acme/demo',
            'html_url': 'https://github.com/acme/demo',
            'default_branch': 'main',
            'private': true,
          }),
          200,
        );
      }),
    );
    final repo = await client.getRepo('acme/demo');
    expect(repo?.fullName, 'acme/demo');
    expect(repo?.private, isTrue);

    final notFound = GitHubClient(
      token: 'ghp_test',
      apiBase: 'https://api.test',
      client: MockClient((request) async => http.Response('{}', 404)),
    );
    expect(await notFound.getRepo('acme/missing'), isNull);
  });

  test('createFromTemplate 用 generate 接口并带私有/描述', () async {
    late Map<String, Object?> body;
    final client = GitHubClient(
      token: 'ghp_test',
      apiBase: 'https://api.test',
      client: MockClient((request) async {
        expect(request.method, 'POST');
        expect(request.url.path, '/repos/acme/template/generate');
        body = jsonDecode(request.body) as Map<String, Object?>;
        return http.Response(
          jsonEncode(<String, Object?>{
            'full_name': 'acme/demo',
            'html_url': 'https://github.com/acme/demo',
            'default_branch': 'main',
            'private': true,
          }),
          201,
        );
      }),
    );
    final repo = await client.createFromTemplate(
      owner: 'acme',
      name: 'demo',
      templateRepo: 'acme/template',
      description: '演示',
    );
    expect(repo.fullName, 'acme/demo');
    expect(body['owner'], 'acme');
    expect(body['name'], 'demo');
    expect(body['private'], isTrue);
    expect(body['description'], '演示');
  });

  test('listRunsForTag 按 head_sha 过滤并倒序', () async {
    final client = GitHubClient(
      token: 'ghp_test',
      apiBase: 'https://api.test',
      client: MockClient((request) async {
        expect(request.url.queryParameters['event'], 'push');
        return http.Response(
          jsonEncode(<String, Object?>{
            'workflow_runs': <Object?>[
              <String, Object?>{
                'id': 1,
                'name': 'release-plugin',
                'status': 'completed',
                'conclusion': 'success',
                'head_branch': 'v1.0.0',
                'head_sha': 'abc123',
                'html_url': 'https://github.com/acme/demo/actions/runs/1',
                'created_at': '2026-12-13T10:00:00Z',
              },
              <String, Object?>{
                'id': 2,
                'name': 'release-plugin',
                'status': 'completed',
                'conclusion': 'success',
                'head_branch': 'v1.0.0',
                'head_sha': 'other',
                'html_url': 'https://github.com/acme/demo/actions/runs/2',
                'created_at': '2026-12-13T11:00:00Z',
              },
            ],
          }),
          200,
        );
      }),
    );
    final runs = await client.listRunsForTag(
      'acme/demo',
      'v1.0.0',
      headSha: 'abc123',
    );
    expect(runs, hasLength(1));
    expect(runs.single.id, 1);
  });

  test('getReleaseByTag 解析资产，下载走 API 字节', () async {
    final client = GitHubClient(
      token: 'ghp_test',
      apiBase: 'https://api.test',
      client: MockClient((request) async {
        if (request.url.path.contains('/releases/tags/')) {
          return http.Response(
            jsonEncode(<String, Object?>{
              'tag_name': 'v1.0.0',
              'html_url': 'https://github.com/acme/demo/releases/tag/v1.0.0',
              'assets': <Object?>[
                <String, Object?>{
                  'name': 'manifest.json',
                  'size': 2,
                  'url': 'https://api.test/assets/manifest.json',
                  'browser_download_url': 'https://github.com/x/manifest.json',
                },
              ],
            }),
            200,
          );
        }
        expect(request.headers['accept'], 'application/octet-stream');
        return http.Response.bytes(<int>[123, 125], 200);
      }),
    );
    final release = await client.getReleaseByTag('acme/demo', 'v1.0.0');
    expect(release?.tagName, 'v1.0.0');
    expect(release?.assets.single.name, 'manifest.json');
    final bytes = await client.downloadAsset(release!.assets.single);
    expect(utf8.decode(bytes), '{}');
  });

  test('401 错误消息不泄露令牌', () async {
    final client = GitHubClient(
      token: 'ghp_super_secret_token',
      apiBase: 'https://api.test',
      client: MockClient(
        (request) async => http.Response(
          jsonEncode(<String, Object?>{
            'message': 'Bad credentials ghp_super_secret_token',
          }),
          401,
        ),
      ),
    );
    await expectLater(
      client.getRepo('acme/demo'),
      throwsA(
        isA<GitHubException>()
            .having((error) => error.code, 'code', 'auth')
            .having(
              (error) => error.message,
              'message',
              isNot(contains('ghp_super_secret_token')),
            ),
      ),
    );
  });
}
