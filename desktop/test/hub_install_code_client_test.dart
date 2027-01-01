import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:lgroup/screens/hub_install_code_client.dart';

void main() {
  http.Response jsonResponse(Object body, {int status = 200}) {
    return http.Response(
      jsonEncode(body),
      status,
      headers: <String, String>{'content-type': 'application/json'},
    );
  }

  test('申请安装码：带终端凭据头并解析 code 与过期时间', () async {
    late http.Request captured;
    final client = HubInstallCodeClient(
      client: MockClient((request) async {
        captured = request;
        return jsonResponse(<String, dynamic>{
          'code': 'inst_abc',
          'expiresAt': DateTime.now()
              .add(const Duration(minutes: 10))
              .millisecondsSinceEpoch,
        });
      }),
    );
    final result = await client.createInstallCode(
      serverUrl: 'https://chat.test.dev/',
      terminalId: 'term_primary',
      token: 'primary-token',
    );
    expect(captured.method, 'POST');
    expect(
      captured.url.toString(),
      'https://chat.test.dev/api/artifacts/install-code',
    );
    expect(captured.headers['x-terminal-id'], 'term_primary');
    expect(captured.headers['x-terminal-token'], 'primary-token');
    expect(result.code, 'inst_abc');
    expect(result.remaining.inMinutes, greaterThan(5));
  });

  test('兼容 installCode 字段与 ISO 过期时间', () async {
    final client = HubInstallCodeClient(
      client: MockClient(
        (_) async => jsonResponse(<String, dynamic>{
          'installCode': 'inst_legacy',
          'expiresAt': DateTime.now()
              .toUtc()
              .add(const Duration(minutes: 20))
              .toIso8601String(),
        }),
      ),
    );
    final result = await client.createInstallCode(
      serverUrl: 'https://chat.test.dev',
      terminalId: 'term_primary',
      token: 'primary-token',
    );
    expect(result.code, 'inst_legacy');
    expect(result.expiresAt.isAfter(DateTime.now()), isTrue);
  });

  test('服务端错误与缺少安装码时抛可读错误', () async {
    final failing = HubInstallCodeClient(
      client: MockClient(
        (_) async =>
            jsonResponse(<String, dynamic>{'error': '未登录'}, status: 401),
      ),
    );
    await expectLater(
      failing.createInstallCode(
        serverUrl: 'https://chat.test.dev',
        terminalId: 'term_primary',
        token: 'bad',
      ),
      throwsA(
        isA<HubInstallCodeException>().having(
          (error) => error.message,
          'message',
          contains('未登录'),
        ),
      ),
    );

    final empty = HubInstallCodeClient(
      client: MockClient(
        (_) async => jsonResponse(<String, dynamic>{'expiresAt': 123}),
      ),
    );
    await expectLater(
      empty.createInstallCode(
        serverUrl: 'https://chat.test.dev',
        terminalId: 'term_primary',
        token: 'primary-token',
      ),
      throwsA(
        isA<HubInstallCodeException>().having(
          (error) => error.message,
          'message',
          contains('没有返回安装码'),
        ),
      ),
    );
  });

  test('缺少凭据或服务器地址时直接失败', () async {
    final client = HubInstallCodeClient(
      client: MockClient((_) async => jsonResponse(<String, dynamic>{})),
    );
    await expectLater(
      client.createInstallCode(
        serverUrl: 'https://chat.test.dev',
        terminalId: '',
        token: 't',
      ),
      throwsA(isA<HubInstallCodeException>()),
    );
    await expectLater(
      client.createInstallCode(serverUrl: '', terminalId: 'term', token: 't'),
      throwsA(isA<HubInstallCodeException>()),
    );
  });
}
