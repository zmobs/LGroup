import 'dart:convert';
import 'dart:io';

import 'package:lgroup/screens/account_page.dart';
import 'package:lgroup_app_kit/services/chat/account_controller.dart';
import 'package:lgroup_app_kit/services/chat/account_service.dart';
import 'package:lgroup_app_kit/services/chat/local_totp_record.dart';
import 'package:lgroup_app_kit/services/chat/terminal_provision_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:qr_flutter/qr_flutter.dart';

import 'support/temp_dir.dart';

const _jsonHeaders = <String, String>{
  'content-type': 'application/json; charset=utf-8',
};

Map<String, Object?> _authPayload({String role = 'owner'}) {
  final now = DateTime.now().millisecondsSinceEpoch;
  return <String, Object?>{
    'ok': true,
    'user': <String, Object?>{
      'id': 'usr_owner',
      'email': 'owner@example.com',
      'role': role,
    },
    'access': 'access-token',
    'refresh': 'refresh-token',
    'accessExpiresAt': now + 3600 * 1000,
    'refreshExpiresAt': now + 30 * 24 * 3600 * 1000,
  };
}

Map<String, Object?> _devicesPayload() => <String, Object?>{
  'ok': true,
  'room': 'lobby',
  'devices': <Object?>[
    <String, Object?>{
      'id': 'term_1',
      'deviceId': 'dev_local',
      'name': '办公机',
      'artifact': 'primary',
      'isPrimary': true,
      'online': true,
      'platform': 'windows',
    },
    <String, Object?>{
      'id': 'term_2',
      'deviceId': '',
      'name': 'Mac 分身',
      'artifact': 'satellite',
      'isPrimary': false,
      'online': false,
      'platform': 'macos',
    },
    <String, Object?>{
      'id': 'term_3',
      'deviceId': '',
      'name': '旧 Mac 分身',
      'artifact': 'satellite',
      'isPrimary': false,
      'online': false,
      'revoked': true,
      'platform': 'macos',
    },
  ],
};

void main() {
  late Directory dataDirectory;

  setUp(() async {
    dataDirectory = await Directory.systemTemp.createTemp(
      'dobuilder_acct_page_',
    );
  });

  tearDown(() async {
    await deleteTempDirectory(dataDirectory);
  });

  Future<void> settle(WidgetTester tester) async {
    for (var index = 0; index < 12; index += 1) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 20));
    }
  }

  /// 等某个条件成立：真实文件 IO（凭据落盘）完成的时间不固定，用条件而非
  /// 固定次数的 pump 更稳。
  Future<void> waitFor(WidgetTester tester, bool Function() done) async {
    for (var index = 0; index < 60 && !done(); index += 1) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 20));
    }
    await settle(tester);
  }

  /// 登录页顶部有「第一次用」引导，800×600 的测试窗口里下面的按钮会被推到
  /// 折叠线以下；点之前先滚到可见位置，否则 tap 会落在窗口外。
  Future<void> tapText(WidgetTester tester, String text) async {
    final finder = find.text(text);
    await tester.ensureVisible(finder);
    await settle(tester);
    await tester.tap(finder);
    await settle(tester);
  }

  /// 同上：输入框也可能被推到折叠线以下，先滚到可见位置再输入。
  Future<void> typeInto(WidgetTester tester, Finder finder, String text) async {
    await tester.ensureVisible(finder);
    await settle(tester);
    await tester.enterText(finder, text);
    await settle(tester);
  }

  MockClient buildClient({bool provisionable = true, String role = 'owner'}) {
    return MockClient((request) async {
      final path = request.url.path;
      if (path == '/api/auth/login') {
        return http.Response(
          jsonEncode(_authPayload(role: role)),
          200,
          headers: _jsonHeaders,
        );
      }
      if (path == '/api/auth/delete-account') {
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        if (request.headers['authorization'] != 'Bearer access-token' ||
            body['code'] != '123456') {
          return http.Response(
            jsonEncode(<String, Object?>{'error': '验证码不正确'}),
            401,
            headers: _jsonHeaders,
          );
        }
        return http.Response(
          jsonEncode(<String, Object?>{'ok': true}),
          200,
          headers: _jsonHeaders,
        );
      }
      if (path == '/api/auth/redeem') {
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
      if (path == '/api/auth/admin-reset') {
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        if (request.headers['authorization'] != 'Bearer admin-token' ||
            body['email'] != 'member@example.com') {
          return http.Response(
            jsonEncode(<String, Object?>{'error': '管理员口令不正确'}),
            401,
            headers: _jsonHeaders,
          );
        }
        return http.Response(
          jsonEncode(<String, Object?>{
            'ok': true,
            'totp': <String, Object?>{
              'secret': 'M7UTWBLA2E3AE6LNN2KJK67LA7FGX3HJ',
              'otpauth': 'otpauth://totp/LGroup:member@example.com?secret=M7UTWBLA2E3AE6LNN2KJK67LA7FGX3HJ&issuer=LGroup',
            },
          }),
          200,
          headers: _jsonHeaders,
        );
      }
      if (path == '/api/me/terminals' && request.method == 'POST') {
        if (!provisionable) {
          return http.Response(
            jsonEncode(<String, Object?>{'error': '服务器已关闭自动终端申领'}),
            503,
            headers: _jsonHeaders,
          );
        }
        return http.Response(
          jsonEncode(<String, Object?>{
            'ok': true,
            'terminalId': 'term_1',
            'token': 'terminal-token',
            'room': 'lobby',
            'slotId': 'slot_1',
            'artifact': 'primary',
            'isOwner': true,
            'createdAt': 1,
            'rotated': false,
          }),
          200,
          headers: _jsonHeaders,
        );
      }
      if (path == '/api/invites' && request.method == 'GET') {
        return http.Response(
          jsonEncode(<String, Object?>{
            'quota': role == 'owner' ? null : 3,
            'used': 1,
            'canInvite': true,
            'invites': <Object?>[
              <String, Object?>{
                'id': 'inv_1',
                'email': 'xiaoming@example.com',
                'displayName': '小明',
                'avatar': '',
                'status': 'accepted',
                'createdAt': 1,
                'usedAt': 2,
              },
            ],
          }),
          200,
          headers: _jsonHeaders,
        );
      }
      if (path == '/api/me/terminals' && request.method == 'GET') {
        return http.Response(
          jsonEncode(_devicesPayload()),
          200,
          headers: _jsonHeaders,
        );
      }
      return http.Response('{"error":"Not found"}', 404, headers: _jsonHeaders);
    });
  }

  AccountController buildController(MockClient client) {
    return AccountController(
      dataDirectory: dataDirectory,
      accountService: AccountService(
        dataDirectory: dataDirectory,
        client: client,
      ),
      provisionService: TerminalProvisionService(client: client),
    );
  }

  Widget wrap(Widget child) => MaterialApp(home: Scaffold(body: child));

  testWidgets('未登录时展示邮箱 + 验证码登录与邀请码入口', (tester) async {
    final controller = buildController(buildClient());
    addTearDown(controller.dispose);
    // testWidgets 里真实文件 IO 必须放进 runAsync，否则 future 永远不会完成。
    await tester.runAsync(() => controller.load());
    await tester.pumpWidget(
      wrap(
        AccountPage(
          controller: controller,
          serverUrl: 'https://chat.example.com',
        ),
      ),
    );
    await settle(tester);

    expect(find.text('账号'), findsOneWidget);
    expect(find.text('邮箱'), findsOneWidget);
    expect(find.text('6 位验证码'), findsOneWidget);
    expect(find.widgetWithText(FilledButton, '登录'), findsOneWidget);
    expect(find.text('验证码登录'), findsOneWidget);
    expect(find.text('首次登录'), findsOneWidget);
    expect(find.textContaining('服务器：https://chat.example.com'), findsOneWidget);
  });

  testWidgets('登录成功后只展示账号信息，不展示终端状态与指路按钮', (tester) async {
    final controller = buildController(buildClient());
    addTearDown(controller.dispose);
    await tester.runAsync(() => controller.load());
    var openedCliAccess = 0;
    await tester.pumpWidget(
      wrap(
        AccountPage(
          controller: controller,
          serverUrl: 'https://chat.example.com',
          onOpenCliAccess: () => openedCliAccess += 1,
        ),
      ),
    );
    await settle(tester);

    final fields = find.byType(TextField);
    await tester.enterText(fields.at(0), 'owner@example.com');
    await tester.enterText(fields.at(1), '123456');
    await tester.tap(find.widgetWithText(FilledButton, '登录'));
    await waitFor(tester, () => controller.terminalReady);

    expect(controller.signedIn, isTrue);
    // 邮箱出现两次：标题栏显示当前账号，资料卡里也有邮箱。
    expect(find.textContaining('owner@example.com'), findsWidgets);
    // 本机终端只是 CLI / 调试能力，界面不再展示状态行。
    expect(controller.terminalReady, isTrue);
    expect(find.text('本机终端'), findsNothing);
    expect(find.text('已就绪'), findsNothing);

    // 设备列表已移到「分身」页：账号页不再展示设备条目。
    await waitFor(tester, () => controller.devices.isNotEmpty);
    await settle(tester);
    expect(find.text('我的设备'), findsNothing);
    expect(find.text('办公机'), findsNothing);
    expect(find.textContaining('Mac 分身'), findsNothing);

    // 邀请槽位：已加入成员占位并带昵称，主账号注明不限额。
    await waitFor(tester, () => controller.invites.invites.isNotEmpty);
    expect(find.text('邀请用户'), findsWidgets);
    expect(find.text('小明'), findsOneWidget);
    expect(find.textContaining('主账号不限人数'), findsOneWidget);

    // 三个「去xx」指路按钮已移除，账号页不内联设备操作。
    expect(find.text('去分身任务'), findsNothing);
    expect(find.text('去来组团'), findsNothing);
    expect(find.text('去终端管理'), findsNothing);
    expect(find.widgetWithText(TextButton, '撤销'), findsNothing);

    // 授权管理已从侧栏收进账号面板，登录后可见。
    expect(find.text('授权管理'), findsOneWidget);
    await tapText(tester, '授权管理');
    expect(openedCliAccess, 1);

    // 退出入口收在右上角更多菜单里。
    await tester.tap(find.byTooltip('更多操作'));
    await settle(tester);
    expect(find.text('退出登录'), findsOneWidget);
    expect(find.text('退出全部设备'), findsOneWidget);
  });

  testWidgets('成员删除账号需要验证码二次确认', (tester) async {
    final controller = buildController(buildClient(role: 'member'));
    addTearDown(controller.dispose);
    await tester.runAsync(() => controller.load());
    await tester.pumpWidget(
      wrap(
        AccountPage(
          controller: controller,
          serverUrl: 'https://chat.example.com',
        ),
      ),
    );
    await settle(tester);

    final fields = find.byType(TextField);
    await tester.enterText(fields.at(0), 'owner@example.com');
    await tester.enterText(fields.at(1), '123456');
    await tester.tap(find.widgetWithText(FilledButton, '登录'));
    await waitFor(tester, () => controller.terminalReady);

    await tester.tap(find.byTooltip('更多操作'));
    await settle(tester);
    await tester.tap(find.text('删除账号'));
    await settle(tester);

    expect(find.text('删除账号？'), findsOneWidget);
    // 没填满 6 位之前不能提交。
    final deleteButton = find.widgetWithText(FilledButton, '删除账号');
    expect(tester.widget<FilledButton>(deleteButton).onPressed, isNull);

    await tester.enterText(find.byType(TextField).last, '123456');
    await settle(tester);
    await tester.tap(deleteButton);
    await waitFor(tester, () => !controller.signedIn);

    expect(controller.signedIn, isFalse);
    expect(find.text('删除账号？'), findsNothing);
  });

  testWidgets('登录成功但终端领取失败时不在账号页报错', (tester) async {
    final controller = buildController(buildClient(provisionable: false));
    addTearDown(controller.dispose);
    await tester.runAsync(() => controller.load());
    await tester.pumpWidget(
      wrap(
        AccountPage(
          controller: controller,
          serverUrl: 'https://chat.example.com',
        ),
      ),
    );
    await settle(tester);

    final fields = find.byType(TextField);
    await tester.enterText(fields.at(0), 'owner@example.com');
    await tester.enterText(fields.at(1), '123456');
    await tester.tap(find.widgetWithText(FilledButton, '登录'));
    await waitFor(
      tester,
      () => controller.terminalPhase == AccountTerminalPhase.failed,
    );

    expect(controller.signedIn, isTrue);
    expect(find.textContaining('自动终端申领'), findsNothing);
    expect(find.text('重试领取'), findsNothing);
  });

  testWidgets('首次登录：兑换邀请后进入第 2 步扫码绑定并完成登录', (tester) async {
    final controller = buildController(buildClient());
    addTearDown(controller.dispose);
    await tester.runAsync(() => controller.load());
    await tester.pumpWidget(
      wrap(
        AccountPage(
          controller: controller,
          serverUrl: 'https://chat.example.com',
        ),
      ),
    );
    await settle(tester);

    await tapText(tester, '首次登录');
    final fields = find.byType(TextField);
    // 「首次登录」第 1 步只有两个输入：邮箱、邀请码。
    expect(fields, findsNWidgets(2));
    await typeInto(tester, fields.at(0), 'member@example.com');
    await typeInto(tester, fields.at(1), 'invite-code');
    await tapText(tester, '下一步：兑换邀请码');
    await waitFor(tester, () => controller.terminalReady);
    await settle(tester);

    expect(find.text('第 2 步 / 共 2 步 · 绑定认证器'), findsOneWidget);
    // 手机认证器要扫码：步骤里必须有二维码，内容与展示的 otpauth 一致。
    expect(find.byType(QrImageView), findsOneWidget);
    expect(find.textContaining('otpauth://totp/'), findsOneWidget);
    expect(find.textContaining('JBSWY3DPEHPK3PXP'), findsWidgets);
    expect(find.textContaining('关闭后无法再次查看'), findsOneWidget);
    expect(find.text('复制全部'), findsOneWidget);

    final finishButton = find.text('我已扫码，完成登录');
    await tester.ensureVisible(finishButton);
    await settle(tester);
    await tester.tap(finishButton);
    await settle(tester);
    expect(find.text('第 2 步 / 共 2 步 · 绑定认证器'), findsNothing);
    expect(find.text('邀请用户'), findsWidgets);
    expect(find.textContaining('我的积分'), findsOneWidget);
  });

  testWidgets('已有 otpauth / secret 可在本机生成二维码', (tester) async {
    final controller = buildController(buildClient());
    addTearDown(controller.dispose);
    await tester.runAsync(() => controller.load());
    await tester.pumpWidget(
      wrap(
        AccountPage(
          controller: controller,
          serverUrl: 'https://chat.example.com',
        ),
      ),
    );
    await settle(tester);

    await tapText(tester, '首次登录');
    await tapText(tester, '怎么绑定');
    await tapText(tester, '已有二维码');
    expect(find.text('认证器二维码'), findsOneWidget);
    expect(find.byType(QrImageView), findsNothing);

    // 粘贴 Base32 secret：本机拼出 otpauth 并画二维码。
    await tester.enterText(find.byType(TextField).last, 'JBSWY3DPEHPK3PXP');
    await settle(tester);
    expect(find.byType(QrImageView), findsOneWidget);

    // 看不懂的内容给出原因，而不是画一个空码。
    await tester.enterText(find.byType(TextField).last, 'not-a-secret');
    await settle(tester);
    expect(find.byType(QrImageView), findsNothing);
    expect(find.textContaining('无法识别'), findsOneWidget);

    await tester.tap(find.text('关闭'));
    await settle(tester);
    expect(find.text('认证器二维码'), findsNothing);
  });

  testWidgets('未登录页说明第一次用要先绑定认证器', (tester) async {
    final controller = buildController(buildClient());
    addTearDown(controller.dispose);
    await tester.runAsync(() => controller.load());
    await tester.pumpWidget(
      wrap(
        AccountPage(
          controller: controller,
          serverUrl: 'https://chat.example.com',
          totpRecordLoader: () async => null,
        ),
      ),
    );
    await settle(tester);

    await tapText(tester, '首次登录');
    expect(find.text('第 1 步 / 共 2 步 · 兑换邀请码'), findsOneWidget);
    await tapText(tester, '怎么绑定');
    expect(find.text('怎么绑定认证器'), findsOneWidget);
    expect(find.textContaining('账号没有自助注册'), findsOneWidget);
    expect(find.text('从本机记录生成二维码'), findsOneWidget);
    expect(find.text('已有二维码'), findsOneWidget);
  });

  testWidgets('主账号可从本机 bootstrap 记录一键生成二维码', (tester) async {
    final controller = buildController(buildClient());
    addTearDown(controller.dispose);
    await tester.runAsync(() => controller.load());
    await tester.pumpWidget(
      wrap(
        AccountPage(
          controller: controller,
          serverUrl: 'https://chat.example.com',
          totpRecordLoader: () async => LocalTotpRecord(
            path: '/home/me/.config/dobuilder/owner-bootstrap.json',
            email: 'owner@example.com',
            setup: const AccountTotpSetup(
              secret: 'JBSWY3DPEHPK3PXP',
              otpauth: 'otpauth://totp/LGroup:owner@example.com?secret=JBSWY3DPEHPK3PXP&issuer=LGroup',
              recoveryCodes: <String>['AAAAA-BBBBB'],
            ),
          ),
        ),
      ),
    );
    await settle(tester);

    await tapText(tester, '首次登录');
    await tapText(tester, '怎么绑定');
    await tapText(tester, '从本机记录生成二维码');

    expect(find.text('本机保存的认证器配置'), findsOneWidget);
    expect(find.byType(QrImageView), findsOneWidget);
    expect(find.textContaining('JBSWY3DPEHPK3PXP'), findsWidgets);
    expect(find.textContaining('AAAAA-BBBBB'), findsOneWidget);
    expect(find.textContaining('来源：/home/me/'), findsOneWidget);
    // 本机记录可以反复打开，不能照抄服务端一次性响应的警告文案。
    expect(find.textContaining('关闭后无法再次查看'), findsNothing);
  });

  testWidgets('本机没有 bootstrap 记录时说明原因并允许手动粘贴', (tester) async {
    final controller = buildController(buildClient());
    addTearDown(controller.dispose);
    await tester.runAsync(() => controller.load());
    await tester.pumpWidget(
      wrap(
        AccountPage(
          controller: controller,
          serverUrl: 'https://chat.example.com',
          totpRecordLoader: () async => null,
        ),
      ),
    );
    await settle(tester);

    await tapText(tester, '首次登录');
    await tapText(tester, '怎么绑定');
    await tapText(tester, '从本机记录生成二维码');

    expect(find.text('认证器二维码'), findsOneWidget);
    expect(find.textContaining('本机没有找到 bootstrap 记录'), findsOneWidget);

    // 找不到文件不是死路：手动粘贴 secret 仍然能出二维码。
    await tester.enterText(find.byType(TextField).last, 'JBSWY3DPEHPK3PXP');
    await settle(tester);
    expect(find.byType(QrImageView), findsOneWidget);
  });
}
