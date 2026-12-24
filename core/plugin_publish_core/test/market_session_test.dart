import 'dart:convert';
import 'dart:io';

import 'package:lgroup_plugin_publish_core/lgroup_plugin_publish_core.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';

import 'fakes.dart';

void main() {
  late Directory home;
  late MarketSessionStore store;

  setUp(() {
    home = tempDir('market_session');
    store = MarketSessionStore(homeDirectory: home);
    addTearDown(() {
      if (home.existsSync()) {
        home.deleteSync(recursive: true);
      }
    });
  });

  test('登录写入 refresh，access 过期/强制时轮换并落盘', () async {
    final paths = <String>[];
    final client = MockClient((request) async {
      paths.add(request.url.path);
      if (request.url.path == '/api/auth/login') {
        final body = jsonDecode(request.body) as Map<String, Object?>;
        expect(body['email'], 'owner@example.com');
        expect(body['code'], '123456');
        return _json(<String, Object?>{
          'ok': true,
          'user': <String, Object?>{
            'role': 'owner',
            'email': 'owner@example.com',
          },
          'access': 'access-1',
          'refresh': 'refresh-1',
          'accessExpiresAt': _inMinutes(60),
          'refreshExpiresAt': _inMinutes(60 * 24),
        });
      }
      if (request.url.path == '/api/auth/refresh') {
        final body = jsonDecode(request.body) as Map<String, Object?>;
        expect(body['refresh'], 'refresh-1');
        return _json(<String, Object?>{
          'ok': true,
          'access': 'access-2',
          'refresh': 'refresh-2',
          'accessExpiresAt': _inMinutes(60),
          'refreshExpiresAt': _inMinutes(60 * 24),
        });
      }
      return _json(<String, Object?>{'ok': true});
    });
    final manager = MarketSessionManager(store: store, client: client);
    addTearDown(manager.close);

    final session = await manager.login(
      serverUrl: 'https://market.test',
      email: 'owner@example.com',
      code: '123456',
    );
    expect(session.email, 'owner@example.com');
    expect(session.refresh, 'refresh-1');
    expect((await store.load())?.refresh, 'refresh-1');

    // 登录返回的 access 仍在有效期内，不触发刷新。
    expect(await manager.accessToken(), 'access-1');
    expect(paths, <String>['/api/auth/login']);

    // 强制刷新：服务端轮换 refresh，本机同步落盘新值。
    expect(await manager.accessToken(force: true), 'access-2');
    expect(paths, <String>['/api/auth/login', '/api/auth/refresh']);
    expect((await store.load())?.refresh, 'refresh-2');
  });

  test('非 owner 账号拒绝登录', () async {
    final client = MockClient(
      (request) async => _json(<String, Object?>{
        'ok': true,
        'user': <String, Object?>{'role': 'member', 'email': 'm@example.com'},
        'access': 'a',
        'refresh': 'r',
        'accessExpiresAt': _inMinutes(60),
        'refreshExpiresAt': _inMinutes(60 * 24),
      }),
    );
    final manager = MarketSessionManager(store: store, client: client);
    addTearDown(manager.close);
    await expectLater(
      manager.login(
        serverUrl: 'https://market.test',
        email: 'm@example.com',
        code: '123456',
      ),
      throwsA(
        isA<PluginPublishException>().having(
          (error) => error.code,
          'code',
          'auth',
        ),
      ),
    );
    expect(await store.load(), isNull);
  });

  test('退出登录清本机文件', () async {
    await store.save(
      MarketSession(
        serverUrl: 'https://market.test',
        email: 'owner@example.com',
        refresh: 'r',
        refreshExpiresAt: DateTime.now().add(const Duration(days: 1)),
      ),
    );
    final client = MockClient((request) async => _json(<String, Object?>{}));
    final manager = MarketSessionManager(store: store, client: client);
    addTearDown(manager.close);
    expect(await manager.load(), isTrue);
    await manager.logout();
    expect(await store.load(), isNull);
  });
}

int _inMinutes(int minutes) {
  return DateTime.now().add(Duration(minutes: minutes)).millisecondsSinceEpoch;
}

http.Response _json(Object? body, [int status = 200]) {
  return http.Response(
    jsonEncode(body),
    status,
    headers: <String, String>{
      'content-type': 'application/json; charset=utf-8',
    },
  );
}
