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

  test('申请 Hub 安装短链：带终端凭据头与 Hub 参数并解析短链', () async {
    late http.Request captured;
    final client = HubInstallCodeClient(
      client: MockClient((request) async {
        captured = request;
        return jsonResponse(<String, dynamic>{
          'code': 'ab12cd',
          'url': 'https://chat.test.dev/j/ab12cd',
          'expiresAt': DateTime.now()
              .add(const Duration(minutes: 30))
              .millisecondsSinceEpoch,
          'platform': 'macos',
        });
      }),
    );
    final result = await client.createHubInstallLink(
      serverUrl: 'https://chat.test.dev/',
      terminalId: 'term_primary',
      token: 'primary-token',
      platform: 'macos',
      arch: 'x64',
      hubId: 'hub_1',
      hubKey: 'aHViLWtleQ==',
      hubKeyId: 'key_1',
      hubJoinCode: 'join-code-abcdef',
      relayUrl: 'wss://chat.test.dev/api/hub/relay',
      relayToken: 'relay-token',
      backupEnabled: true,
      backupUrl: 'https://chat.test.dev',
      backupToken: 'backup-token',
      backupInterval: '600',
      blobStageUrl: 'https://chat.test.dev',
      blobStageToken: 'blob-token',
      blobStageThreshold: '4194304',
    );
    expect(captured.method, 'POST');
    expect(
      captured.url.toString(),
      'https://chat.test.dev/api/artifacts/hub-install-link',
    );
    expect(captured.headers['x-terminal-id'], 'term_primary');
    expect(captured.headers['x-terminal-token'], 'primary-token');
    final body = jsonDecode(captured.body) as Map<String, dynamic>;
    expect(body['platform'], 'macos');
    expect(body['arch'], 'x64');
    expect(body['hubId'], 'hub_1');
    expect(body['hubKey'], 'aHViLWtleQ==');
    expect(body['hubKeyId'], 'key_1');
    expect(body['hubJoinCode'], 'join-code-abcdef');
    expect(body['relayUrl'], 'wss://chat.test.dev/api/hub/relay');
    expect(body['relayToken'], 'relay-token');
    expect(body['backupEnabled'], isTrue);
    expect(body['backupToken'], 'backup-token');
    expect(body['backupInterval'], '600');
    expect(body['blobStageThreshold'], '4194304');
    expect(result.code, 'ab12cd');
    expect(result.url, 'https://chat.test.dev/j/ab12cd');
    // 服务端没带 installPageUrl 时，按 /j/<code> 地址回推出 /i/<code> 安装页。
    expect(result.installPageUrl, 'https://chat.test.dev/i/ab12cd');
    expect(result.platform, 'macos');
    expect(result.remaining.inMinutes, greaterThan(20));
  });

  test('Hub 安装短链：服务端返回 installPageUrl 时优先使用', () async {
    final client = HubInstallCodeClient(
      client: MockClient((_) async => jsonResponse(<String, dynamic>{
            'code': 'ab12cd',
            'url': 'https://chat.test.dev/j/ab12cd',
            'installPageUrl': 'https://chat.test.dev/i/ab12cd?from=server',
            'expiresAt': DateTime.now()
                .add(const Duration(minutes: 30))
                .millisecondsSinceEpoch,
            'platform': 'linux',
          })),
    );
    final result = await client.createHubInstallLink(
      serverUrl: 'https://chat.test.dev',
      terminalId: 'term_primary',
      token: 'primary-token',
      platform: 'linux',
      hubId: 'hub_1',
      hubKey: 'aHViLWtleQ==',
      hubJoinCode: 'join-code-abcdef',
    );
    expect(result.installPageUrl, 'https://chat.test.dev/i/ab12cd?from=server');
  });

  test('Hub 安装短链：Windows 在本地直接拒绝，服务端错误抛可读错误', () async {
    var called = false;
    final client = HubInstallCodeClient(
      client: MockClient((_) async {
        called = true;
        return jsonResponse(<String, dynamic>{'error': '短链已过期'}, status: 410);
      }),
    );
    await expectLater(
      client.createHubInstallLink(
        serverUrl: 'https://chat.test.dev',
        terminalId: 'term_primary',
        token: 'primary-token',
        platform: 'windows',
        hubId: 'hub_1',
        hubKey: 'aHViLWtleQ==',
        hubJoinCode: 'join-code-abcdef',
      ),
      throwsA(isA<HubInstallCodeException>()),
    );
    expect(called, isFalse);

    await expectLater(
      client.createHubInstallLink(
        serverUrl: 'https://chat.test.dev',
        terminalId: 'term_primary',
        token: 'primary-token',
        platform: 'linux',
        hubId: 'hub_1',
        hubKey: 'aHViLWtleQ==',
        hubJoinCode: 'join-code-abcdef',
      ),
      throwsA(
        isA<HubInstallCodeException>().having(
          (error) => error.message,
          'message',
          contains('短链已过期'),
        ),
      ),
    );
    expect(called, isTrue);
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
