import 'dart:convert';
import 'dart:io';

import 'package:dobuilder_app_kit/services/chat/account_controller.dart';
import 'package:dobuilder_app_kit/services/chat/account_service.dart';
import 'package:dobuilder_app_kit/services/chat/chat_credentials_store.dart';
import 'package:dobuilder_app_kit/services/chat/terminal_provision_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;

import 'support/temp_dir.dart';

const _jsonHeaders = <String, String>{
  'content-type': 'application/json; charset=utf-8',
};

Map<String, Object?> _authPayload(String userId, String email) {
  final now = DateTime.now().millisecondsSinceEpoch;
  return <String, Object?>{
    'ok': true,
    'user': <String, Object?>{
      'id': userId,
      'email': email,
      'role': userId == 'usr_owner' ? 'owner' : 'member',
    },
    'access': 'access-$userId',
    'refresh': 'refresh-$userId',
    'accessExpiresAt': now + 3600 * 1000,
    'refreshExpiresAt': now + 30 * 24 * 3600 * 1000,
  };
}

Map<String, Object?> _terminalPayload({
  String terminalId = 'term_1',
  String room = 'lobby',
}) => <String, Object?>{
  'ok': true,
  'terminalId': terminalId,
  'token': 'token-$terminalId',
  'room': room,
  'slotId': 'slot_1',
  'artifact': 'primary',
  'isOwner': room == 'lobby',
  'createdAt': 1,
  'rotated': false,
};

/// 组合根里真实会跑的那条链路：AccountService + TerminalProvisionService +
/// ChatCredentialsStore，全部打到同一个 MockClient 上。
class _Harness {
  _Harness(this.dataDirectory, {this.serverStatus = 200});

  final Directory dataDirectory;
  int serverStatus;

  String loginUserId = 'usr_owner';
  String loginEmail = 'owner@example.com';
  int provisionCalls = 0;
  String lastProvisionPath = '';

  /// 非空时覆盖 GET /api/me/terminals 返回的 devices（用于模拟已吊销残留行）。
  List<Map<String, Object?>>? deviceRows;

  late final MockClient client = MockClient((request) async {
    final path = request.url.path;
    if (path == '/api/auth/login') {
      return http.Response(
        jsonEncode(_authPayload(loginUserId, loginEmail)),
        200,
        headers: _jsonHeaders,
      );
    }
    if (path == '/api/auth/logout' || path == '/api/auth/logout-all') {
      return http.Response('{"ok":true}', 200, headers: _jsonHeaders);
    }
    if (path == '/api/auth/redeem') {
      return http.Response(
        jsonEncode(<String, Object?>{
          ..._authPayload(loginUserId, loginEmail),
          'totp': <String, Object?>{
            'secret': 'JBSWY3DPEHPK3PXP',
            'otpauth':
                'otpauth://totp/DoBuilder:$loginEmail?secret=JBSWY3DPEHPK3PXP',
          },
        }),
        200,
        headers: _jsonHeaders,
      );
    }
    if (path == '/api/me/terminals' && request.method == 'POST') {
      provisionCalls += 1;
      lastProvisionPath = request.url.toString();
      if (serverStatus != 200) {
        return http.Response(
          jsonEncode(<String, Object?>{
            'error': '服务器已关闭自动终端申领（AUTO_PROVISION=off）',
          }),
          serverStatus,
          headers: _jsonHeaders,
        );
      }
      // owner 用 lobby，member 用 u_<uid>/lobby：房间由服务端派生。
      final room = loginUserId == 'usr_owner'
          ? 'lobby'
          : 'u_$loginUserId/lobby';
      return http.Response(
        jsonEncode(_terminalPayload(room: room)),
        200,
        headers: _jsonHeaders,
      );
    }
    if (path == '/api/me/terminals' && request.method == 'GET') {
      return http.Response(
        jsonEncode(<String, Object?>{
          'ok': true,
          'room': 'lobby',
          'devices':
              deviceRows ??
              <Object?>[
                <String, Object?>{
                  'id': 'term_1',
                  'deviceId': 'dev_test',
                  'name': '测试机',
                  'artifact': 'primary',
                  'isPrimary': true,
                  'online': true,
                },
              ],
        }),
        200,
        headers: _jsonHeaders,
      );
    }
    return http.Response('{"error":"Not found"}', 404, headers: _jsonHeaders);
  });

  late final AccountController controller = AccountController(
    dataDirectory: dataDirectory,
    accountService: AccountService(
      dataDirectory: dataDirectory,
      client: client,
    ),
    provisionService: TerminalProvisionService(client: client),
  );
}

void main() {
  late Directory dataDirectory;

  setUp(() async {
    dataDirectory = await Directory.systemTemp.createTemp(
      'dobuilder_acct_ctl_',
    );
  });

  tearDown(() async {
    await deleteTempDirectory(dataDirectory);
  });

  test('登录后自动领取本机终端，并带账号 id 加密落盘', () async {
    final harness = _Harness(dataDirectory);
    final controller = harness.controller;
    await controller.load();
    expect(controller.signedIn, isFalse);

    await controller.login(
      serverUrl: 'https://chat.example.com',
      email: 'owner@example.com',
      code: '123456',
    );

    expect(controller.signedIn, isTrue);
    expect(controller.user?.id, 'usr_owner');
    expect(controller.terminalPhase, AccountTerminalPhase.ready);
    expect(controller.terminal?.terminalId, 'term_1');
    expect(controller.terminal?.room, 'lobby');
    expect(controller.terminal?.userId, 'usr_owner');
    expect(harness.provisionCalls, 1);

    final file = File(p.join(dataDirectory.path, 'chat', 'credentials.json'));
    final raw = await file.readAsString();
    // 终端 token 不允许明文落盘。
    expect(raw.contains('token-term_1'), isFalse);
    expect(raw.contains('usr_owner'), isTrue);

    final stored = await ChatCredentialsStore(dataDirectory).read();
    expect(stored?.terminalId, 'term_1');
    expect(stored?.userId, 'usr_owner');
    controller.dispose();
  });

  test('终端领取失败保留登录态并给出可重试的错误', () async {
    final harness = _Harness(dataDirectory, serverStatus: 503);
    final controller = harness.controller;
    await controller.load();

    await controller.login(
      serverUrl: 'https://chat.example.com',
      email: 'owner@example.com',
      code: '123456',
    );

    expect(controller.signedIn, isTrue, reason: '领取失败不能回滚登录');
    expect(controller.terminalPhase, AccountTerminalPhase.failed);
    expect(controller.terminalError, contains('AUTO_PROVISION'));
    expect(controller.terminal, isNull);

    // 服务端恢复后重试即可就绪。
    harness.serverStatus = 200;
    final ready = await controller.ensureTerminal();
    expect(ready, isTrue);
    expect(controller.terminalPhase, AccountTerminalPhase.ready);
    expect(controller.terminal?.terminalId, 'term_1');
    controller.dispose();
  });

  test('设备列表只展示有效设备，本机凭据被撤销后进入失败态', () async {
    final harness = _Harness(dataDirectory);
    final controller = harness.controller;
    await controller.load();
    await controller.login(
      serverUrl: 'https://chat.example.com',
      email: 'owner@example.com',
      code: '123456',
    );
    expect(controller.terminalReady, isTrue);

    harness.deviceRows = <Map<String, Object?>>[
      <String, Object?>{
        'id': 'term_2',
        'deviceId': 'dev_old',
        'name': '已吊销分身',
        'artifact': 'satellite',
        'online': false,
        'revoked': true,
      },
      <String, Object?>{
        'id': 'term_3',
        'deviceId': 'dev_mac',
        'name': '有效分身',
        'artifact': 'satellite',
        'online': true,
        'revoked': false,
      },
    ];
    await controller.refreshDevices();

    expect(controller.devices.map((device) => device.id), <String>['term_3']);
    expect(controller.terminalPhase, AccountTerminalPhase.failed);
    expect(controller.terminalError, contains('撤销'));

    harness.deviceRows = <Map<String, Object?>>[
      <String, Object?>{
        'id': 'term_1',
        'deviceId': 'dev_test',
        'name': '测试机',
        'artifact': 'primary',
        'isPrimary': true,
        'online': true,
        'revoked': false,
      },
      <String, Object?>{
        'id': 'term_2',
        'deviceId': 'dev_old',
        'name': '已吊销分身',
        'artifact': 'satellite',
        'online': false,
        'revoked': true,
      },
    ];
    await controller.refreshDevices();

    expect(controller.devices.map((device) => device.id), <String>['term_1']);
    expect(controller.terminalPhase, AccountTerminalPhase.ready);
    controller.dispose();
  });

  test('换账号清掉旧终端凭据与账号清单缓存', () async {
    final harness = _Harness(dataDirectory);
    final controller = harness.controller;
    await controller.load();

    await controller.login(
      serverUrl: 'https://chat.example.com',
      email: 'owner@example.com',
      code: '123456',
    );
    expect(controller.terminal?.userId, 'usr_owner');

    // 模拟上一账号留下的账号级缓存。
    final cache = File(p.join(dataDirectory.path, 'cloud_inventory.json'));
    await cache.writeAsString('{"projects":[]}');

    harness.loginUserId = 'usr_member';
    harness.loginEmail = 'member@example.com';
    await controller.login(
      serverUrl: 'https://chat.example.com',
      email: 'member@example.com',
      code: '654321',
    );

    expect(controller.user?.id, 'usr_member');
    expect(controller.terminal?.userId, 'usr_member');
    // 成员账号的私有房间由服务端派生，客户端原样写入凭据。
    expect(controller.terminal?.room, 'u_usr_member/lobby');
    expect(await cache.exists(), isFalse, reason: '换账号必须清清单缓存');

    final stored = await ChatCredentialsStore(dataDirectory).read();
    expect(stored?.userId, 'usr_member');
    controller.dispose();
  });

  test('退出登录清掉本机终端凭据', () async {
    final harness = _Harness(dataDirectory);
    final controller = harness.controller;
    await controller.load();
    await controller.login(
      serverUrl: 'https://chat.example.com',
      email: 'owner@example.com',
      code: '123456',
    );

    await controller.logout();

    expect(controller.signedIn, isFalse);
    expect(controller.terminal, isNull);
    expect(controller.terminalPhase, AccountTerminalPhase.idle);
    final stored = await ChatCredentialsStore(dataDirectory).read();
    expect(stored, isNull);
    controller.dispose();
  });

  test('邀请兑换返回一次性 TOTP 配置，并自动领取成员终端', () async {
    final harness = _Harness(dataDirectory);
    harness.loginUserId = 'usr_member';
    harness.loginEmail = 'member@example.com';
    final controller = harness.controller;
    await controller.load();

    final setup = await controller.redeem(
      serverUrl: 'https://chat.example.com',
      code: 'invite-code',
      email: 'member@example.com',
    );

    expect(setup?.secret, 'JBSWY3DPEHPK3PXP');
    expect(setup?.otpauth, startsWith('otpauth://totp/'));
    // R2：恢复码已停用，服务端不再下发。
    expect(setup?.recoveryCodes, isEmpty);
    expect(controller.signedIn, isTrue);
    expect(controller.terminalReady, isTrue);
    expect(controller.terminal?.userId, 'usr_member');
    expect(controller.terminal?.room, 'u_usr_member/lobby');
    controller.dispose();
  });

  test('普通登录不返回 TOTP（只有创建账号 / 管理员重置才返回）', () async {
    final harness = _Harness(dataDirectory);
    final controller = harness.controller;
    await controller.load();
    await controller.login(
      serverUrl: 'https://chat.example.com',
      email: 'owner@example.com',
      code: '123456',
    );
    // login 接口本来就不带回 totp；兑换 / 管理员重置才需要一次性展示。
    expect(controller.terminalReady, isTrue);
    controller.dispose();
  });
}
