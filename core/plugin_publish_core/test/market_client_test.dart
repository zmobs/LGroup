import 'dart:convert';

import 'package:lgroup_plugin_publish_core/lgroup_plugin_publish_core.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';

void main() {
  test('list 解析 snake_case 字段（公开读不需要管理员口令）', () async {
    final client = MarketClient(
      serverUrl: 'https://market.test',
      adminToken: '',
      client: MockClient((request) async {
        expect(request.headers['authorization'], isNull);
        return _json(<String, Object?>{
          'plugins': <Object?>[
            <String, Object?>{
              'id': 'com.example.demo',
              'name': '演示',
              'description': '描述',
              'repo': 'acme/demo',
              'version': '1.0.0',
            },
          ],
        }, 200);
      }),
    );
    final plugins = await client.list();
    expect(plugins.single.id, 'com.example.demo');
    expect(plugins.single.repo, 'acme/demo');
  });

  test('detail / resolve 404 返回 null', () async {
    final client = MarketClient(
      serverUrl: 'https://market.test',
      adminToken: '',
      client: MockClient((request) async => http.Response('{}', 404)),
    );
    expect(await client.detail('com.example.demo'), isNull);
    expect(
      await client.resolve(
        'com.example.demo',
        platform: 'windows',
        arch: 'x64',
      ),
      isNull,
    );
  });

  test('register 409 视为已登记，401 报凭据错误', () async {
    var call = 0;
    final client = MarketClient(
      serverUrl: 'https://market.test',
      adminToken: 'admin',
      client: MockClient((request) async {
        call++;
        expect(request.headers['authorization'], 'Bearer admin');
        if (call == 1) {
          return _json(<String, Object?>{'error': '已登记'}, 409);
        }
        return _json(<String, Object?>{'error': '管理员口令不正确'}, 401);
      }),
    );
    expect(
      await client.register(
        id: 'com.example.demo',
        name: '演示',
        description: '',
        repo: 'acme/demo',
      ),
      isFalse,
    );
    await expectLater(
      client.register(
        id: 'com.example.demo',
        name: '演示',
        description: '',
        repo: 'acme/demo',
      ),
      throwsA(
        isA<MarketException>().having((error) => error.code, 'code', 'auth'),
      ),
    );
  });

  test('sync / publish 走管理接口并解析产物', () async {
    final calls = <String>[];
    final client = MarketClient(
      serverUrl: 'https://market.test',
      adminToken: 'admin',
      client: MockClient((request) async {
        calls.add('${request.method} ${request.url.path}');
        if (request.url.path.endsWith('/sync')) {
          return _json(<String, Object?>{
            'pluginId': 'com.example.demo',
            'version': '1.0.0',
            'tag': 'v1.0.0',
            'status': 'draft',
            'artifacts': <Object?>[
              <String, Object?>{
                'platform': 'windows',
                'arch': 'x64',
                'sha256': 'a' * 64,
                'size': 16,
              },
            ],
          }, 200);
        }
        return _json(<String, Object?>{'ok': true}, 200);
      }),
    );
    final sync = await client.sync(id: 'com.example.demo', tag: 'v1.0.0');
    expect(sync.artifacts.single.platform, 'windows');
    await client.publish(id: 'com.example.demo', version: '1.0.0');
    expect(calls, hasLength(2));
    expect(calls.last, contains('/versions/1.0.0/publish'));
  });

  test('putVersion / putArtifact 走本地直传接口并带管理员口令', () async {
    final calls = <String>[];
    final client = MarketClient(
      serverUrl: 'https://market.test',
      adminToken: 'admin',
      client: MockClient((request) async {
        expect(request.headers['authorization'], 'Bearer admin');
        calls.add('${request.method} ${request.url.path}');
        if (request.url.path.endsWith('/artifacts/universal')) {
          expect(request.headers['x-plugin-sha256'], 'a' * 64);
          return _json(<String, Object?>{
            'ok': true,
            'platform': 'universal',
            'arch': 'any',
            'sha256': 'a' * 64,
            'size': 5,
          }, 200);
        }
        return _json(<String, Object?>{'ok': true}, 200);
      }),
    );
    await client.putVersion(
      id: 'com.example.demo',
      version: '1.0.0',
      manifest: <String, Object?>{'id': 'com.example.demo', 'version': '1.0.0'},
      ui: <String, Object?>{'schemaVersion': 1},
    );
    final artifact = await client.putArtifact(
      id: 'com.example.demo',
      version: '1.0.0',
      target: 'universal',
      sha256: 'a' * 64,
      bytes: <int>[1, 2, 3, 4, 5],
    );
    expect(artifact.platform, 'universal');
    expect(artifact.arch, 'any');
    expect(calls, <String>[
      'PUT /api/market/plugins/com.example.demo/versions/1.0.0',
      'PUT /api/market/plugins/com.example.demo/versions/1.0.0/artifacts/universal',
    ]);
  });

  test('未配置任何凭据时写接口直接报 auth', () async {
    final client = MarketClient(
      serverUrl: 'https://market.test',
      client: MockClient((request) async => _json(<String, Object?>{}, 200)),
    );
    await expectLater(
      client.publish(id: 'com.example.demo', version: '1.0.0'),
      throwsA(
        isA<MarketException>().having((error) => error.code, 'code', 'auth'),
      ),
    );
  });

  test('tokenProvider：401 后强制刷新并重试一次', () async {
    final forces = <bool>[];
    var calls = 0;
    final client = MarketClient(
      serverUrl: 'https://market.test',
      tokenProvider: ({bool force = false}) async {
        forces.add(force);
        return force ? 'fresh' : 'stale';
      },
      client: MockClient((request) async {
        calls++;
        expect(
          request.headers['authorization'],
          calls == 1 ? 'Bearer stale' : 'Bearer fresh',
        );
        return calls == 1
            ? _json(<String, Object?>{'error': '登录已失效'}, 401)
            : _json(<String, Object?>{'ok': true}, 200);
      }),
    );
    await client.publish(id: 'com.example.demo', version: '1.0.0');
    expect(forces, <bool>[false, true]);
    expect(calls, 2);
  });

  test('配置了凭据时公开读也带 Authorization（兼容管理台本机代理）', () async {
    final client = MarketClient(
      serverUrl: 'https://market.test',
      adminToken: 'cli-keypass',
      client: MockClient((request) async {
        expect(request.headers['authorization'], 'Bearer cli-keypass');
        return _json(<String, Object?>{'plugins': <Object?>[]}, 200);
      }),
    );
    expect(await client.list(), isEmpty);
  });
}

http.Response _json(Object? body, int status) {
  return http.Response(
    jsonEncode(body),
    status,
    headers: <String, String>{
      'content-type': 'application/json; charset=utf-8',
    },
  );
}
