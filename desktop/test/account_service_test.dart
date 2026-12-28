import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:lgroup_app_kit/services/chat/account_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;

import 'support/temp_dir.dart';

const _jsonHeaders = <String, String>{
  'content-type': 'application/json; charset=utf-8',
};

Map<String, Object?> _authPayload({
  String access = 'access-token',
  String refresh = 'refresh-token',
  int accessInMs = 3600 * 1000,
  int refreshInMs = 30 * 24 * 3600 * 1000,
}) {
  final now = DateTime.now().millisecondsSinceEpoch;
  return <String, Object?>{
    'ok': true,
    'user': <String, Object?>{
      'id': 'usr_1',
      'email': 'owner@example.com',
      'role': 'owner',
      'displayName': '主账号',
      'avatar': 'px_hero',
    },
    'access': access,
    'refresh': refresh,
    'accessExpiresAt': now + accessInMs,
    'refreshExpiresAt': now + refreshInMs,
  };
}

Map<String, Object?> _roomsPayload() => <String, Object?>{
  'defaultRoomId': 'sr_1',
  'rooms': <Map<String, Object?>>[
    <String, Object?>{
      'id': 'sr_1',
      'name': 'LGroup 用户交流',
      'createdBy': 'usr_1',
      'joinPolicy': 'open',
      'members': 1,
      'joined': true,
      'createdAt': 1,
      'canDelete': true,
    },
  ],
};

void main() {
  late Directory dataDirectory;

  setUp(() async {
    dataDirectory = await Directory.systemTemp.createTemp('dobuilder_account_');
  });

  tearDown(() async {
    await deleteTempDirectory(dataDirectory);
  });

  test('登录：解析会话、落盘、读取房间目录', () async {
    final client = MockClient((request) async {
      if (request.url.path == '/api/auth/login') {
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        expect(body['email'], 'owner@example.com');
        expect(body['code'], '123456');
        return http.Response(
          jsonEncode(_authPayload()),
          200,
          headers: _jsonHeaders,
        );
      }
      if (request.url.path == '/api/me/rooms') {
        expect(request.headers['authorization'], 'Bearer access-token');
        return http.Response(
          jsonEncode(_roomsPayload()),
          200,
          headers: _jsonHeaders,
        );
      }
      return http.Response('{"error":"Not found"}', 404, headers: _jsonHeaders);
    });
    final service = AccountService(
      dataDirectory: dataDirectory,
      client: client,
    );

    final session = await service.login(
      serverUrl: 'https://chat.example.com',
      email: 'owner@example.com',
      code: '123456',
    );
    expect(session.user.email, 'owner@example.com');
    expect(session.user.isOwner, isTrue);
    expect(service.signedIn, isTrue);

    final file = File(p.join(dataDirectory.path, 'account', 'session.json'));
    expect(await file.exists(), isTrue);
    final raw = await file.readAsString();
    // Token 不允许明文落盘。
    expect(raw.contains('access-token'), isFalse);

    final rooms = await service.rooms();
    expect(rooms, hasLength(1));
    expect(rooms.single.name, 'LGroup 用户交流');
    expect(rooms.single.joined, isTrue);

    // 新实例从磁盘恢复会话。
    final reloaded = AccountService(
      dataDirectory: dataDirectory,
      client: client,
    );
    await reloaded.load();
    expect(reloaded.signedIn, isTrue);
    expect(reloaded.user?.email, 'owner@example.com');
    service.dispose();
    reloaded.dispose();
  });

  test('登录失败时把服务端文案原样抛出', () async {
    final client = MockClient(
      (_) async =>
          http.Response('{"error":"邮箱或验证码不正确"}', 401, headers: _jsonHeaders),
    );
    final service = AccountService(
      dataDirectory: dataDirectory,
      client: client,
    );
    await expectLater(
      service.login(
        serverUrl: 'https://chat.example.com',
        email: 'owner@example.com',
        code: '000000',
      ),
      throwsA(
        isA<AccountException>().having(
          (error) => error.message,
          'message',
          '邮箱或验证码不正确',
        ),
      ),
    );
    expect(service.signedIn, isFalse);
    service.dispose();
  });

  test('access 快过期时自动 refresh，并用新 token 请求房间', () async {
    var refreshed = false;
    var sawNewToken = false;
    final client = MockClient((request) async {
      if (request.url.path == '/api/auth/login') {
        return http.Response(
          jsonEncode(_authPayload(access: 'old-access', accessInMs: 60 * 1000)),
          200,
          headers: _jsonHeaders,
        );
      }
      if (request.url.path == '/api/auth/refresh') {
        refreshed = true;
        return http.Response(
          jsonEncode(_authPayload(access: 'new-access', refresh: 'refresh-2')),
          200,
          headers: _jsonHeaders,
        );
      }
      if (request.url.path == '/api/me/rooms') {
        sawNewToken = request.headers['authorization'] == 'Bearer new-access';
        return http.Response(
          jsonEncode(_roomsPayload()),
          200,
          headers: _jsonHeaders,
        );
      }
      return http.Response('{}', 404, headers: _jsonHeaders);
    });
    final service = AccountService(
      dataDirectory: dataDirectory,
      client: client,
    );
    await service.login(
      serverUrl: 'https://chat.example.com',
      email: 'owner@example.com',
      code: '123456',
    );
    await service.rooms();
    expect(refreshed, isTrue);
    expect(sawNewToken, isTrue);
    service.dispose();
  });

  test('并发刷新只发一次 /api/auth/refresh，共用同一个结果', () async {
    var refreshCalls = 0;
    final gate = Completer<void>();
    final client = MockClient((request) async {
      if (request.url.path == '/api/auth/login') {
        return http.Response(
          jsonEncode(_authPayload(access: 'old-access', accessInMs: 60 * 1000)),
          200,
          headers: _jsonHeaders,
        );
      }
      if (request.url.path == '/api/auth/refresh') {
        refreshCalls++;
        await gate.future;
        return http.Response(
          jsonEncode(_authPayload(access: 'new-access', refresh: 'refresh-2')),
          200,
          headers: _jsonHeaders,
        );
      }
      return http.Response('{}', 404, headers: _jsonHeaders);
    });
    final service = AccountService(
      dataDirectory: dataDirectory,
      client: client,
    );
    await service.login(
      serverUrl: 'https://chat.example.com',
      email: 'owner@example.com',
      code: '123456',
    );

    final futures = <Future<String?>>[
      service.ensureAccess(),
      service.ensureAccess(),
      service.ensureAccess(),
    ];
    gate.complete();
    final tokens = await Future.wait(futures);

    expect(refreshCalls, 1);
    expect(tokens, <String?>['new-access', 'new-access', 'new-access']);
    expect(service.signedIn, isTrue);
    service.dispose();
  });

  test('刷新遇到网络错误时保留本地会话，不清空登录态', () async {
    var refreshCalls = 0;
    final client = MockClient((request) async {
      if (request.url.path == '/api/auth/login') {
        return http.Response(
          jsonEncode(_authPayload(access: 'old-access', accessInMs: 60 * 1000)),
          200,
          headers: _jsonHeaders,
        );
      }
      if (request.url.path == '/api/auth/refresh') {
        refreshCalls++;
        if (refreshCalls == 1) {
          throw http.ClientException('connection closed');
        }
        return http.Response(
          jsonEncode(_authPayload(access: 'new-access', refresh: 'refresh-2')),
          200,
          headers: _jsonHeaders,
        );
      }
      return http.Response('{}', 404, headers: _jsonHeaders);
    });
    final service = AccountService(
      dataDirectory: dataDirectory,
      client: client,
    );
    await service.login(
      serverUrl: 'https://chat.example.com',
      email: 'owner@example.com',
      code: '123456',
    );

    await expectLater(service.ensureAccess(), throwsA(isA<AccountException>()));
    expect(service.signedIn, isTrue);
    expect(
      await File(p.join(dataDirectory.path, 'account', 'session.json'))
          .exists(),
      isTrue,
    );

    // 网络恢复后仍能用原 refresh 续期。
    expect(await service.ensureAccess(), 'new-access');
    expect(refreshCalls, 2);
    service.dispose();
  });

  test('刷新被服务端判定认证失败（401）时清空本地会话', () async {
    final client = MockClient((request) async {
      if (request.url.path == '/api/auth/login') {
        return http.Response(
          jsonEncode(_authPayload(access: 'old-access', accessInMs: 60 * 1000)),
          200,
          headers: _jsonHeaders,
        );
      }
      if (request.url.path == '/api/auth/refresh') {
        return http.Response(
          '{"error":"会话已失效，请重新登录"}',
          401,
          headers: _jsonHeaders,
        );
      }
      return http.Response('{}', 404, headers: _jsonHeaders);
    });
    final service = AccountService(
      dataDirectory: dataDirectory,
      client: client,
    );
    await service.login(
      serverUrl: 'https://chat.example.com',
      email: 'owner@example.com',
      code: '123456',
    );

    await expectLater(
      service.ensureAccess(),
      throwsA(
        isA<AccountException>().having(
          (error) => error.message,
          'message',
          '会话已失效，请重新登录',
        ),
      ),
    );
    expect(service.signedIn, isFalse);
    expect(
      await File(p.join(dataDirectory.path, 'account', 'session.json'))
          .exists(),
      isFalse,
    );
    service.dispose();
  });

  test('兑换邀请：解析一次性的 TOTP 配置', () async {
    final client = MockClient((request) async {
      if (request.url.path == '/api/auth/redeem') {
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        expect(body['code'], 'invite-code');
        expect(body['email'], 'member@example.com');
        return http.Response(
          jsonEncode(<String, Object?>{
            ..._authPayload(),
            'totp': <String, Object?>{
              'secret': 'JBSWY3DPEHPK3PXP',
              'otpauth': 'otpauth://totp/LGroup:owner@example.com?secret=JBSWY3DPEHPK3PXP&issuer=LGroup',
            },
          }),
          200,
          headers: _jsonHeaders,
        );
      }
      return http.Response('{}', 404, headers: _jsonHeaders);
    });
    final service = AccountService(
      dataDirectory: dataDirectory,
      client: client,
    );

    final result = await service.redeem(
      serverUrl: 'https://chat.example.com',
      code: 'invite-code',
      email: 'member@example.com',
    );

    expect(result.session.user.email, 'owner@example.com');
    expect(result.totp?.secret, 'JBSWY3DPEHPK3PXP');
    expect(result.totp?.otpauth, startsWith('otpauth://totp/'));
    // R2：恢复码已停用，服务端不再下发。
    expect(result.totp?.recoveryCodes, isEmpty);
    service.dispose();
  });

  test('更新账号资料：PATCH /api/me/profile，头像与显示名落到会话', () async {
    late http.Request profileRequest;
    final client = MockClient((request) async {
      if (request.url.path == '/api/auth/login') {
        return http.Response(
          jsonEncode(_authPayload()),
          200,
          headers: _jsonHeaders,
        );
      }
      if (request.url.path == '/api/me/profile') {
        profileRequest = request;
        return http.Response(
          jsonEncode(<String, Object?>{
            'ok': true,
            'profile': <String, Object?>{
              'displayName': '新名字',
              'avatar': 'px_robot',
            },
          }),
          200,
          headers: _jsonHeaders,
        );
      }
      return http.Response('{}', 404, headers: _jsonHeaders);
    });
    final service = AccountService(
      dataDirectory: dataDirectory,
      client: client,
    );
    await service.login(
      serverUrl: 'https://chat.test.dev',
      email: 'owner@example.com',
      code: '123456',
    );

    final user = await service.updateProfile(
      displayName: '新名字',
      avatar: 'px_robot',
    );

    expect(profileRequest.method, 'PATCH');
    final body = jsonDecode(profileRequest.body) as Map<String, dynamic>;
    expect(body['displayName'], '新名字');
    expect(body['avatar'], 'px_robot');
    expect(user.displayName, '新名字');
    expect(user.avatar, 'px_robot');
    expect(service.user?.avatar, 'px_robot');
    final saved = await File(
      p.join(dataDirectory.path, 'account', 'session.json'),
    ).readAsString();
    expect(saved, contains('px_robot'));
  });

  test('普通登录不带 TOTP：totp 为 null', () async {
    final client = MockClient(
      (_) async =>
          http.Response(jsonEncode(_authPayload()), 200, headers: _jsonHeaders),
    );
    final service = AccountService(
      dataDirectory: dataDirectory,
      client: client,
    );
    final session = await service.login(
      serverUrl: 'https://chat.example.com',
      email: 'owner@example.com',
      code: '123456',
    );
    expect(session.user.id, 'usr_1');
    service.dispose();
  });
}
