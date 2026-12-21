import 'dart:convert';
import 'dart:io';

import 'package:dobuilder_app_kit/models/chat_models.dart';
import 'package:dobuilder_app_kit/services/chat/chat_credentials_store.dart';
import 'package:dobuilder_app_kit/services/chat/pairing_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

/// 配对协议守卫：串的编解码、码的归一化、两端接口的解析与错误透出。
///
/// 配对是三段里唯一「跨机器、一次性、过期」的流程，错一处就会让用户卡在
/// 一台配不上的分身前面，所以这里把协议边界全部钉住。
void main() {
  group('配对串', () {
    test('编码后能原样解析回来', () {
      const link = PairingLink(
        serverUrl: 'https://chat.example.workers.dev',
        code: '123456',
      );

      final encoded = link.encode();
      expect(encoded, startsWith('dobuilder://pair?'));
      expect(encoded, contains('c=123456'));

      final parsed = PairingLink.tryParse(encoded);
      expect(parsed, isNotNull);
      expect(parsed!.serverUrl, link.serverUrl);
      expect(parsed.code, link.code);
    });

    test('容忍聊天工具带来的引号、尖括号与空白', () {
      const raw =
          '  「dobuilder://pair?u=https%3A%2F%2Fchat.test.dev&c=654321」  ';
      final parsed = PairingLink.tryParse(raw);
      expect(parsed?.code, '654321');
      expect(parsed?.serverUrl, 'https://chat.test.dev');

      final quoted = PairingLink.tryParse(
        '"dobuilder://pair?u=https://chat.test.dev&c=123456"',
      );
      expect(quoted?.code, '123456');
    });

    test('只有 6 位码、没有地址时不算配对串', () {
      // 分身不填 Worker 地址，所以「只贴码」必须明确失败，不能猜地址。
      expect(PairingLink.tryParse('123456'), isNull);
      expect(PairingLink.tryParse(''), isNull);
      expect(
        PairingLink.tryParse('https://chat.test.dev/pair?c=123456'),
        isNull,
      );
    });

    test('地址缺协议时补 https，末尾斜杠去掉', () {
      final parsed = PairingLink.tryParse(
        'dobuilder://pair?u=chat.test.dev%2F&c=123456',
      );
      expect(parsed?.serverUrl, 'https://chat.test.dev');
    });
  });

  group('配对码归一化', () {
    test('全角数字、空格与连字符都能还原成 6 位码', () {
      expect(normalizePairingCode('123456'), '123456');
      expect(normalizePairingCode(' 123-456 '), '123456');
      expect(normalizePairingCode('１２３４５６'), '123456');
    });

    test('长度不是 6 位一律拒绝', () {
      expect(normalizePairingCode('12345'), '');
      expect(normalizePairingCode('1234567'), '');
      expect(normalizePairingCode('abcdef'), '');
    });
  });

  group('主终端生成配对码', () {
    test('带上终端凭据并解析出过期时间', () async {
      late http.Request captured;
      final client = MockClient((request) async {
        captured = request;
        return http.Response(
          jsonEncode(<String, Object>{
            'code': '246810',
            'room': 'lobby',
            'slotId': 'slot_laptop',
            'expiresAt': DateTime.now().millisecondsSinceEpoch + 300000,
            'ttlSeconds': 300,
          }),
          200,
          headers: <String, String>{'content-type': 'application/json'},
        );
      });
      final service = PairingService(client: client);
      const credentials = ChatCredentials(
        serverUrl: 'https://chat.test.dev',
        terminalId: 'term_primary',
        token: 'secret-token',
      );

      final code = await service.createCode(
        credentials: credentials,
        slotId: 'slot_laptop',
      );

      expect(code.code, '246810');
      expect(code.room, 'lobby');
      expect(code.slotId, 'slot_laptop');
      expect(code.remaining.inSeconds, greaterThan(0));
      expect(captured.url.toString(), 'https://chat.test.dev/api/pair/offer');
      expect(captured.headers['x-terminal-id'], 'term_primary');
      expect(captured.headers['x-terminal-token'], 'secret-token');
      final offerBody = jsonDecode(captured.body) as Map<String, dynamic>;
      expect(offerBody['room'], 'lobby');
      expect(offerBody['slotId'], 'slot_laptop');
    });

    test('服务端的拒绝原因原样透出给用户', () async {
      final client = MockClient(
        (_) async => http.Response(
          jsonEncode(<String, Object>{'error': '终端凭据无效'}),
          401,
          headers: <String, String>{'content-type': 'application/json'},
        ),
      );
      final service = PairingService(client: client);

      expect(
        () => service.createCode(
          credentials: const ChatCredentials(
            serverUrl: 'https://chat.test.dev',
            terminalId: 'term_a',
            token: 'bad',
          ),
          slotId: 'slot_laptop',
        ),
        throwsA(
          isA<PairingException>().having(
            (error) => error.message,
            'message',
            '终端凭据无效（HTTP 401）',
          ),
        ),
      );
    });
  });

  group('分身领取凭据', () {
    test('成功后返回新终端身份，请求体带上码与显示名', () async {
      late http.Request captured;
      final client = MockClient((request) async {
        captured = request;
        return http.Response(
          jsonEncode(<String, Object>{
            'id': 'term_satellite',
            'token': 'issued-token',
            'room': 'lobby',
            'primary': <String, Object>{'terminalId': 'term_primary'},
          }),
          200,
          headers: <String, String>{'content-type': 'application/json'},
        );
      });

      // 落盘交给 ChatCredentialsStore（已在 chat_credentials_store_test 覆盖）：
      // 测试进程没有钥匙串主密钥，这里只验证协议这一层。
      final credentials = await PairingService(client: client).claim(
        link: const PairingLink(
          serverUrl: 'https://chat.test.dev',
          code: '246810',
        ),
        displayName: 'Mac 分身',
      );

      expect(credentials.terminalId, 'term_satellite');
      expect(credentials.token, 'issued-token');
      expect(credentials.serverUrl, 'https://chat.test.dev');
      expect(credentials.room, 'lobby');
      expect(credentials.displayName, 'Mac 分身');
      expect(credentials.botConsentAccepted, isTrue);

      expect(captured.url.toString(), 'https://chat.test.dev/api/pair/claim');
      final body = jsonDecode(captured.body) as Map<String, dynamic>;
      expect(body['code'], '246810');
      expect(body['displayName'], 'Mac 分身');
      // 分身不带任何凭据：claim 接口只凭码本身鉴权。
      expect(captured.headers.containsKey('x-terminal-id'), isFalse);
    });

    test('码过期时把服务端说明报给用户，不返回任何凭据', () async {
      final directory = await Directory.systemTemp.createTemp('pair_expired_');
      addTearDown(() => directory.delete(recursive: true));
      final client = MockClient(
        (_) async => http.Response(
          jsonEncode(<String, Object>{'error': '配对码已过期（有效期 5 分钟），请在主终端重新生成'}),
          410,
          headers: <String, String>{'content-type': 'application/json'},
        ),
      );
      final store = ChatCredentialsStore(directory);

      await expectLater(
        PairingService(client: client).claim(
          link: const PairingLink(
            serverUrl: 'https://chat.test.dev',
            code: '246810',
          ),
          displayName: 'Mac 分身',
          store: store,
        ),
        throwsA(
          isA<PairingException>().having(
            (error) => error.message,
            'message',
            contains('配对码已过期'),
          ),
        ),
      );
      expect(await store.read(), isNull);
    });
  });

  group('房间配对状态', () {
    test('解析主终端与已绑定分身', () async {
      final seenAt = DateTime.now().millisecondsSinceEpoch;
      final client = MockClient(
        (_) async => http.Response(
          jsonEncode(<String, Object>{
            'room': 'lobby',
            'primaryExists': true,
            'primaryOnline': true,
            'primary': <String, Object>{
              'terminalId': 'term_primary',
              'name': '我的 Mac',
              'platform': 'macos',
              'artifact': 'primary',
              'online': true,
              'lastSeenAt': seenAt,
            },
            'satellites': <Object>[
              <String, Object>{
                'terminalId': 'term_satellite',
                'name': 'Mac 分身',
                'platform': 'macos',
                'artifact': 'satellite',
                'online': false,
                'lastSeenAt': seenAt,
              },
            ],
          }),
          200,
          headers: <String, String>{'content-type': 'application/json'},
        ),
      );

      final state = await PairingService(client: client)
          .readState(serverUrl: 'https://chat.test.dev');

      expect(state.primaryExists, isTrue);
      expect(state.primaryOnline, isTrue);
      expect(state.primary?.terminalId, 'term_primary');
      expect(state.satellites, hasLength(1));
      expect(state.satellites.first.name, 'Mac 分身');
      expect(state.satellites.first.online, isFalse);
    });

    test('网络不可用时返回空状态，界面按「读不到」处理而不是报错', () async {
      final client = MockClient((_) async => http.Response('', 502));
      final state = await PairingService(client: client)
          .readState(serverUrl: 'https://chat.test.dev');

      expect(state.primaryExists, isFalse);
      expect(state.satellites, isEmpty);
    });

    test('解析服务器 owner；为空串时按未认领处理', () async {
      final owned = PairingService(
        client: MockClient(
          (_) async => http.Response(
            jsonEncode(<String, Object>{
              'primaryExists': true,
              'primaryOnline': true,
              'ownerTerminalId': 'term_owner',
              'satellites': <Object>[],
            }),
            200,
            headers: <String, String>{'content-type': 'application/json'},
          ),
        ),
      );
      final state = await owned.readState(serverUrl: 'https://chat.test.dev');
      expect(state.hasOwner, isTrue);
      expect(state.ownerTerminalId, 'term_owner');

      final legacy = PairingService(
        client: MockClient(
          (_) async => http.Response(
            jsonEncode(<String, Object>{
              'primaryExists': true,
              'primaryOnline': true,
              'ownerTerminalId': '',
              'satellites': <Object>[],
            }),
            200,
            headers: <String, String>{'content-type': 'application/json'},
          ),
        ),
      );
      final legacyState = await legacy.readState(
        serverUrl: 'https://chat.test.dev',
      );
      expect(legacyState.hasOwner, isFalse);
    });
  });

  group('服务器 owner 查询', () {
    test('明确未认领时保留「可达且支持」而不是读失败', () async {
      final service = PairingService(
        client: MockClient(
          (_) async => http.Response(
            jsonEncode(<String, Object>{'ownerTerminalId': ''}),
            200,
            headers: <String, String>{'content-type': 'application/json'},
          ),
        ),
      );

      final lookup = await service.lookupOwner(
        serverUrl: 'https://chat.test.dev',
      );

      expect(lookup.reachable, isTrue);
      expect(lookup.supported, isTrue);
      expect(lookup.ownerTerminalId, isNull);
      expect(lookup.claimed, isFalse);
      expect(lookup.error, isEmpty);
    });

    test('旧部署没有 owner 接口时标记为不支持', () async {
      final service = PairingService(
        client: MockClient((_) async => http.Response('not found', 404)),
      );

      final lookup = await service.lookupOwner(
        serverUrl: 'https://chat.test.dev',
      );

      expect(lookup.reachable, isTrue);
      expect(lookup.supported, isFalse);
      expect(lookup.ownerTerminalId, isNull);
      expect(lookup.error, contains('不支持'));
    });

    test('网络失败时标记为不可达，不能当成空 owner', () async {
      final service = PairingService(
        client: MockClient(
          (_) async => throw http.ClientException('connection reset'),
        ),
      );

      final lookup = await service.lookupOwner(
        serverUrl: 'https://chat.test.dev',
      );

      expect(lookup.reachable, isFalse);
      expect(lookup.supported, isFalse);
      expect(lookup.ownerTerminalId, isNull);
      expect(lookup.error, contains('connection reset'));
    });
  });

  group('服务器 owner 认领与转移', () {
    test('认领时同时带管理员口令与终端凭据', () async {
      late http.Request captured;
      final client = MockClient((request) async {
        captured = request;
        return http.Response(
          jsonEncode(<String, Object>{'ownerTerminalId': 'term_primary'}),
          200,
          headers: <String, String>{'content-type': 'application/json'},
        );
      });
      final service = PairingService(client: client);

      await service.claimOwner(
        serverUrl: 'https://chat.test.dev',
        credentials: const ChatCredentials(
          serverUrl: 'https://chat.test.dev',
          terminalId: 'term_primary',
          token: 'secret-token',
        ),
        adminToken: 'admin-secret',
      );

      expect(captured.url.toString(), 'https://chat.test.dev/api/owner/claim');
      expect(captured.headers['authorization'], 'Bearer admin-secret');
      expect(captured.headers['x-terminal-id'], 'term_primary');
      expect(captured.headers['x-terminal-token'], 'secret-token');
    });

    test('转移只带管理员口令与目标终端', () async {
      late http.Request captured;
      final client = MockClient((request) async {
        captured = request;
        return http.Response(
          jsonEncode(<String, Object>{'ownerTerminalId': 'term_next'}),
          200,
          headers: <String, String>{'content-type': 'application/json'},
        );
      });
      final service = PairingService(client: client);

      await service.transferOwner(
        serverUrl: 'https://chat.test.dev',
        terminalId: 'term_next',
        adminToken: 'admin-secret',
      );

      expect(
        captured.url.toString(),
        'https://chat.test.dev/api/owner/transfer',
      );
      expect(captured.headers['authorization'], 'Bearer admin-secret');
      expect(captured.headers.containsKey('x-terminal-id'), isFalse);
      final body = jsonDecode(captured.body) as Map<String, dynamic>;
      expect(body['terminalId'], 'term_next');
    });

    test('409 冲突把服务端原因透出给用户', () async {
      final client = MockClient(
        (_) async => http.Response(
          jsonEncode(<String, Object>{'error': '服务器已有主终端；如需更换请使用转移接口'}),
          409,
          headers: <String, String>{'content-type': 'application/json'},
        ),
      );
      final service = PairingService(client: client);

      await expectLater(
        service.claimOwner(
          serverUrl: 'https://chat.test.dev',
          credentials: const ChatCredentials(
            serverUrl: 'https://chat.test.dev',
            terminalId: 'term_second',
            token: 'token',
          ),
          adminToken: 'admin-secret',
        ),
        throwsA(
          isA<PairingException>().having(
            (error) => error.message,
            'message',
            contains('服务器已有主终端'),
          ),
        ),
      );
    });
  });
}
