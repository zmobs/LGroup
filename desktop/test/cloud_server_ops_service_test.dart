import 'dart:convert';

import 'package:dobuilder_app_kit/models/chat_models.dart';
import 'package:dobuilder_app_kit/services/cloudflare/cloud_server_ops_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

/// 设置页「服务器部署与运维」的状态读取守卫。
///
/// 这里不跑真实 npm：只钉住 HTTP 解析、旧部署兼容（没有 owner 接口）与
/// 源码目录解析，避免设置页把「未认领」误显示成「不可达」。
void main() {
  group('服务器源码目录', () {
    test('优先使用显式配置的目录并去掉空白', () {
      final service = CloudServerOpsService(
        defaultServerDir: r'  D:\src\server  ',
      );
      addTearDown(service.close);
      expect(service.resolveDefaultServerDir(), r'D:\src\server');
    });
  });

  group('服务器状态', () {
    test('解析可达性、线上版本与主终端', () async {
      final client = MockClient((request) async {
        switch (request.url.path) {
          case '/health':
            return http.Response(
              jsonEncode(<String, Object>{'ok': true}),
              200,
              headers: <String, String>{'content-type': 'application/json'},
            );
          case '/api/version':
            return http.Response(
              jsonEncode(<String, Object>{'commit': 'abc1234'}),
              200,
              headers: <String, String>{'content-type': 'application/json'},
            );
          case '/api/owner':
            return http.Response(
              jsonEncode(<String, Object>{'ownerTerminalId': 'term_owner'}),
              200,
              headers: <String, String>{'content-type': 'application/json'},
            );
          default:
            return http.Response('', 404);
        }
      });
      final service = CloudServerOpsService(client: client);
      addTearDown(service.close);

      final status = await service.readStatus('https://chat.test.dev');

      expect(status.reachable, isTrue);
      expect(status.remoteCommit, 'abc1234');
      expect(status.ownerTerminalId, 'term_owner');
      expect(status.error, isEmpty);
    });

    test('旧部署没有 owner 接口时保持可达、按未认领展示', () async {
      final client = MockClient((request) async {
        if (request.url.path == '/health') {
          return http.Response('ok', 200);
        }
        if (request.url.path == '/api/version') {
          return http.Response(
            jsonEncode(<String, Object>{'commit': 'deadbee'}),
            200,
            headers: <String, String>{'content-type': 'application/json'},
          );
        }
        return http.Response('not found', 404);
      });
      final service = CloudServerOpsService(client: client);
      addTearDown(service.close);

      final status = await service.readStatus('https://chat.test.dev');

      expect(status.reachable, isTrue);
      expect(status.remoteCommit, 'deadbee');
      expect(status.ownerTerminalId, isEmpty);
    });

    test('连不上时给出错误且不影响后续重试', () async {
      var attempts = 0;
      final service = CloudServerOpsService(
        client: MockClient((_) async {
          attempts++;
          throw http.ClientException('connection reset');
        }),
      );
      addTearDown(service.close);

      final status = await service.readStatus('https://chat.test.dev');

      expect(status.reachable, isFalse);
      expect(status.error, contains('connection reset'));

      final empty = await service.readStatus('   ');
      expect(empty.reachable, isFalse);
      expect(empty.error, isNotEmpty);
      expect(attempts, 1);
    });
  });

  group('认领主终端', () {
    test('管理员口令为空时直接拒绝，不发请求', () async {
      var called = false;
      final service = CloudServerOpsService(
        client: MockClient((_) async {
          called = true;
          return http.Response('', 200);
        }),
      );
      addTearDown(service.close);

      expect(
        () => service.claimOwner(
          serverUrl: 'https://chat.test.dev',
          credentials: const ChatCredentials(
            serverUrl: 'https://chat.test.dev',
            terminalId: 'term_primary',
            token: 'secret-token',
          ),
          adminToken: '  ',
        ),
        throwsA(isA<CloudServerOpsException>()),
      );
      expect(called, isFalse);
    });
  });

  group('自动核对主终端', () {
    const credentials = ChatCredentials(
      serverUrl: 'https://chat.test.dev',
      terminalId: 'term_primary',
      token: 'secret-token',
    );

    test('服务器未认领时用管理员口令自动 claim', () async {
      late http.Request claimRequest;
      final calls = <String>[];
      final service = CloudServerOpsService(
        client: MockClient((request) async {
          calls.add('${request.method} ${request.url.path}');
          if (request.url.path == '/api/owner') {
            return http.Response(
              jsonEncode(<String, Object>{'ownerTerminalId': ''}),
              200,
              headers: <String, String>{'content-type': 'application/json'},
            );
          }
          if (request.url.path == '/api/owner/claim') {
            claimRequest = request;
            return http.Response(
              jsonEncode(<String, Object>{'ownerTerminalId': 'term_primary'}),
              200,
              headers: <String, String>{'content-type': 'application/json'},
            );
          }
          return http.Response('not found', 404);
        }),
      );
      addTearDown(service.close);

      final result = await service.ensureOwner(
        serverUrl: 'https://chat.test.dev',
        credentials: credentials,
        adminToken: 'admin-secret',
      );

      expect(result.stage, OwnerBootstrapStage.claimed);
      expect(result.isOwner, isTrue);
      expect(calls, <String>['GET /api/owner', 'POST /api/owner/claim']);
      expect(claimRequest.headers['authorization'], 'Bearer admin-secret');
      expect(claimRequest.headers['x-terminal-id'], 'term_primary');
      expect(claimRequest.headers['x-terminal-token'], 'secret-token');
    });

    test('本机已是 owner 时不再发认领请求', () async {
      final calls = <String>[];
      final service = CloudServerOpsService(
        client: MockClient((request) async {
          calls.add('${request.method} ${request.url.path}');
          return http.Response(
            jsonEncode(<String, Object>{'ownerTerminalId': 'term_primary'}),
            200,
            headers: <String, String>{'content-type': 'application/json'},
          );
        }),
      );
      addTearDown(service.close);

      final result = await service.ensureOwner(
        serverUrl: 'https://chat.test.dev',
        credentials: credentials,
        adminToken: 'admin-secret',
      );

      expect(result.stage, OwnerBootstrapStage.alreadyOwner);
      expect(result.isOwner, isTrue);
      expect(calls, <String>['GET /api/owner']);
    });

    test('已认领给其他终端时不抢占', () async {
      final calls = <String>[];
      final service = CloudServerOpsService(
        client: MockClient((request) async {
          calls.add('${request.method} ${request.url.path}');
          return http.Response(
            jsonEncode(<String, Object>{'ownerTerminalId': 'term_other'}),
            200,
            headers: <String, String>{'content-type': 'application/json'},
          );
        }),
      );
      addTearDown(service.close);

      final result = await service.ensureOwner(
        serverUrl: 'https://chat.test.dev',
        credentials: credentials,
        adminToken: 'admin-secret',
      );

      expect(result.stage, OwnerBootstrapStage.ownerIsOther);
      expect(result.ownerTerminalId, 'term_other');
      expect(result.isOwner, isFalse);
      expect(calls, <String>['GET /api/owner']);
    });

    test('未认领且没有管理员口令时不发认领请求', () async {
      final calls = <String>[];
      final service = CloudServerOpsService(
        client: MockClient((request) async {
          calls.add('${request.method} ${request.url.path}');
          return http.Response(
            jsonEncode(<String, Object>{'ownerTerminalId': ''}),
            200,
            headers: <String, String>{'content-type': 'application/json'},
          );
        }),
      );
      addTearDown(service.close);

      final result = await service.ensureOwner(
        serverUrl: 'https://chat.test.dev',
        credentials: credentials,
      );

      expect(result.stage, OwnerBootstrapStage.needsAdminToken);
      expect(calls, <String>['GET /api/owner']);
    });

    test('网络失败时保持原状，不尝试认领', () async {
      var calls = 0;
      final service = CloudServerOpsService(
        client: MockClient((_) async {
          calls++;
          throw http.ClientException('connection reset');
        }),
      );
      addTearDown(service.close);

      final result = await service.ensureOwner(
        serverUrl: 'https://chat.test.dev',
        credentials: credentials,
        adminToken: 'admin-secret',
      );

      expect(result.stage, OwnerBootstrapStage.unreachable);
      expect(result.message, contains('connection reset'));
      expect(calls, 1);
    });
  });
}
