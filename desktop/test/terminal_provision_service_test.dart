import 'dart:convert';

import 'package:dobuilder_app_kit/services/chat/terminal_provision_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

TerminalProvisionService _service(http.Client client) {
  return TerminalProvisionService(client: client);
}

void main() {
  group('TerminalProvisionService', () {
    test('成功申领时打开放端点且不带任何口令', () async {
      http.Request? captured;
      final client = MockClient((request) async {
        captured = request;
        return http.Response(
          jsonEncode(<String, String>{
            'id': 'term_abc123',
            'token': 'one-time-token',
            'label': '家里的台式机',
            'displayName': '台式机',
          }),
          200,
          headers: <String, String>{'content-type': 'application/json'},
        );
      });

      final service = _service(client);
      final terminal = await service.create(
        serverUrl: 'https://chat.example.com/',
        label: '家里的台式机',
        displayName: '台式机',
      );

      expect(terminal.id, 'term_abc123');
      expect(terminal.token, 'one-time-token');
      expect(terminal.label, '家里的台式机');
      expect(terminal.displayName, '台式机');
      expect(
        captured!.url.toString(),
        'https://chat.example.com/api/terminals',
      );
      expect(captured!.headers['authorization'], isNull);
      final body = jsonDecode(captured!.body) as Map<String, dynamic>;
      expect(body['label'], '家里的台式机');
      expect(body['displayName'], '台式机');
      service.close();
    });

    test('Token 不出现在 toString 中', () {
      const terminal = ProvisionedTerminal(
        id: 'term_x',
        token: 'super-secret',
        label: '',
        displayName: '',
      );
      expect(terminal.toString(), isNot(contains('super-secret')));
    });

    test('服务端拒绝时带一句原因且不回显口令', () async {
      final client = MockClient(
        (_) async => http.Response.bytes(
          utf8.encode(jsonEncode(<String, String>{'error': '服务繁忙'})),
          503,
          headers: <String, String>{
            'content-type': 'application/json; charset=utf-8',
          },
        ),
      );
      final service = _service(client);

      expect(
        () => service.create(serverUrl: 'https://chat.example.com'),
        throwsA(
          isA<TerminalProvisionException>().having(
            (error) => error.message,
            'message',
            allOf(contains('503'), contains('服务繁忙')),
          ),
        ),
      );
      service.close();
    });

    test('返回格式无法识别时报错', () async {
      final client = MockClient((_) async => http.Response('{}', 200));
      final service = _service(client);

      expect(
        () => service.create(serverUrl: 'https://chat.example.com'),
        throwsA(isA<TerminalProvisionException>()),
      );
      service.close();
    });

    test('服务器地址无效时不发请求', () async {
      var called = false;
      final client = MockClient((_) async {
        called = true;
        return http.Response('{}', 200);
      });
      final service = _service(client);

      expect(
        () => service.create(serverUrl: ''),
        throwsA(isA<TerminalProvisionException>()),
      );
      expect(called, isFalse);
      service.close();
    });

    test('登录即终端：带会话 Bearer 与 deviceId 打 /api/me/terminals', () async {
      http.Request? captured;
      final client = MockClient((request) async {
        captured = request;
        return http.Response(
          jsonEncode(<String, Object?>{
            'ok': true,
            'terminalId': 'term_me',
            'token': 'session-token',
            'room': 'u_usr_2/lobby',
            'slotId': 'slot_me',
            'artifact': 'primary',
            'isOwner': false,
            'createdAt': 1,
            'rotated': true,
          }),
          200,
          headers: <String, String>{'content-type': 'application/json'},
        );
      });

      final service = _service(client);
      final terminal = await service.createWithSession(
        serverUrl: 'https://chat.example.com/',
        accessToken: 'access-token',
        deviceId: 'dev_abc',
        name: '办公机',
        platform: 'windows',
      );

      expect(
        captured!.url.toString(),
        'https://chat.example.com/api/me/terminals',
      );
      expect(captured!.headers['authorization'], 'Bearer access-token');
      final body = jsonDecode(captured!.body) as Map<String, dynamic>;
      expect(body['deviceId'], 'dev_abc');
      expect(body['artifact'], 'primary');
      expect(terminal.terminalId, 'term_me');
      expect(terminal.room, 'u_usr_2/lobby');
      expect(terminal.rotated, isTrue);
      expect(terminal.token, isNot(contains('toString')));
      expect(terminal.toString(), isNot(contains('session-token')));
      service.close();
    });

    test('登录即终端：会话失效 / 频率限制 / 关闭开关分别给可读文案', () async {
      Future<TerminalProvisionException> failure(int status) async {
        final client = MockClient(
          (_) async => http.Response(
            jsonEncode(<String, String>{'error': '服务端原因'}),
            status,
            headers: <String, String>{
              'content-type': 'application/json; charset=utf-8',
            },
          ),
        );
        final service = _service(client);
        try {
          await service.createWithSession(
            serverUrl: 'https://chat.example.com',
            accessToken: 'access-token',
            deviceId: 'dev_abc',
          );
          fail('应当抛出异常');
        } on TerminalProvisionException catch (error) {
          service.close();
          return error;
        }
      }

      expect((await failure(401)).message, contains('重新登录'));
      expect((await failure(409)).message, contains('领取终端被拒绝'));
      expect((await failure(429)).message, contains('频繁'));
      expect((await failure(503)).message, contains('未启用登录即终端'));
    });

    test('登录即终端：没登录时不发请求', () async {
      var called = false;
      final client = MockClient((_) async {
        called = true;
        return http.Response('{}', 200);
      });
      final service = _service(client);

      expect(
        () => service.createWithSession(
          serverUrl: 'https://chat.example.com',
          accessToken: '',
          deviceId: 'dev_abc',
        ),
        throwsA(isA<TerminalProvisionException>()),
      );
      expect(called, isFalse);
      service.close();
    });
  });
}
