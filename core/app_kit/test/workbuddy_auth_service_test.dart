import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lgroup_app_kit/services/chat/workbuddy_auth_service.dart';

void main() {
  test('WorkBuddy 授权：打开浏览器、轮询 token、写入 CLI 明文认证文件', () async {
    final home = await Directory.systemTemp.createTemp('wb-auth-home-');
    addTearDown(() => home.delete(recursive: true));
    final browserUrls = <Uri>[];
    final calls = <String>[];
    var tokenPolls = 0;

    final service = WorkBuddyAuthService(
      homeDirectory: home.path,
      pollInterval: const Duration(milliseconds: 1),
      timeout: const Duration(seconds: 2),
      openBrowser: (uri) async => browserUrls.add(uri),
      request:
          (
            method,
            uri, {
            Map<String, String> headers = const <String, String>{},
            String? body,
          }) async {
            calls.add('$method ${uri.path}');
            if (uri.path.endsWith('/auth/state')) {
              expect(headers['X-No-Authorization'], 'true');
              return const WorkBuddyAuthResponse(
                200,
                '{"code":0,"data":{"state":"st_1","authUrl":"https://www.workbuddy.cn/login?state=st_1"}}',
              );
            }
            if (uri.path.endsWith('/auth/token')) {
              tokenPolls++;
              if (tokenPolls == 1) {
                return const WorkBuddyAuthResponse(
                  200,
                  '{"code":11217,"msg":"login ing..."}',
                );
              }
              return const WorkBuddyAuthResponse(
                200,
                '{"code":0,"data":{"accessToken":"tok_1","refreshToken":"ref_1","tokenType":"bearerToken","expiresIn":3600}}',
              );
            }
            if (uri.path.endsWith('/account')) {
              expect(headers['Authorization'], 'Bearer tok_1');
              return const WorkBuddyAuthResponse(
                200,
                '{"code":0,"data":{"uid":"uid_1","username":"tester","enterpriseId":""}}',
              );
            }
            return const WorkBuddyAuthResponse(404, '{}');
          },
    );

    expect(service.hasSession(), isFalse);
    final result = await service.ensureLoggedIn();
    expect(result.ok, isTrue);
    expect(calls, <String>[
      'POST /v2/plugin/auth/state',
      'GET /v2/plugin/auth/token',
      'GET /v2/plugin/auth/token',
      'GET /v2/plugin/account',
    ]);
    expect(browserUrls.single.toString(), contains('state=st_1'));
    expect(service.hasSession(), isTrue);

    final saved =
        jsonDecode(File(service.authFilePath).readAsStringSync()) as Map;
    expect((saved['auth'] as Map)['accessToken'], 'tok_1');
    expect((saved['auth'] as Map)['expiresAt'], isA<int>());
    expect((saved['account'] as Map)['uid'], 'uid_1');
    expect((saved['accounts'] as List).length, 1);
    expect((saved['allAccounts'] as List).length, 1);

    // 已有登录态时不再重复发起授权。
    final again = await service.ensureLoggedIn();
    expect(again.ok, isTrue);
    expect(calls.length, 4);
  });

  test('WorkBuddy 授权：轮询等待超时返回失败并保留登录链接', () async {
    final home = await Directory.systemTemp.createTemp('wb-auth-timeout-');
    addTearDown(() => home.delete(recursive: true));
    final service = WorkBuddyAuthService(
      homeDirectory: home.path,
      pollInterval: const Duration(milliseconds: 1),
      timeout: const Duration(milliseconds: 20),
      openBrowser: (uri) async {},
      request:
          (
            method,
            uri, {
            Map<String, String> headers = const <String, String>{},
            String? body,
          }) async {
            if (uri.path.endsWith('/auth/state')) {
              return const WorkBuddyAuthResponse(
                200,
                '{"code":0,"data":{"state":"st_1","authUrl":"https://www.workbuddy.cn/login"}}',
              );
            }
            return const WorkBuddyAuthResponse(
              200,
              '{"code":11217,"msg":"login ing..."}',
            );
          },
    );

    final result = await service.ensureLoggedIn();
    expect(result.ok, isFalse);
    expect(result.loginUrl, 'https://www.workbuddy.cn/login');
    expect(service.hasSession(), isFalse);
  });
}
