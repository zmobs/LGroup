import 'dart:convert';
import 'dart:io';

import 'package:lgroup/screens/user_rooms_page.dart';
import 'package:lgroup_app_kit/services/chat/account_controller.dart';
import 'package:lgroup_app_kit/services/chat/account_service.dart';
import 'package:lgroup_app_kit/services/chat/terminal_provision_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'support/temp_dir.dart';

Map<String, Object?> _authPayload({String userId = 'usr_1'}) {
  final now = DateTime.now().millisecondsSinceEpoch;
  return <String, Object?>{
    'ok': true,
    'user': <String, Object?>{
      'id': userId,
      'email': 'owner@example.com',
      'role': 'owner',
    },
    'access': 'access-token',
    'refresh': 'refresh-token',
    'accessExpiresAt': now + 3600 * 1000,
    'refreshExpiresAt': now + 30 * 24 * 3600 * 1000,
  };
}

Map<String, Object?> _terminalPayload() => <String, Object?>{
  'ok': true,
  'terminalId': 'term_1',
  'token': 'terminal-token',
  'room': 'lobby',
  'slotId': 'slot_1',
  'artifact': 'primary',
  'isOwner': true,
  'createdAt': 1,
  'rotated': false,
};

/// 一个「已登录 + 房间目录」的账号服务：只实现页面用到的入口，不碰网络。
class _FakeAccount extends AccountService {
  _FakeAccount(Directory directory) : super(dataDirectory: directory);

  bool joined = false;
  bool left = false;

  @override
  bool get signedIn => true;

  @override
  AccountUser? get user =>
      const AccountUser(id: 'usr_1', email: 'owner@example.com', role: 'owner');

  @override
  String get serverUrl => 'https://chat.example.com';

  @override
  Future<AccountSession?> load() async => null;

  @override
  Future<List<SharedRoomInfo>> rooms() async => <SharedRoomInfo>[
    const SharedRoomInfo(
      id: 'sr_1',
      name: 'DoBuilder 用户交流',
      members: 3,
      joined: true,
      canDelete: true,
      lastMessage: '你好',
      lastMessageFrom: '小明',
      unread: 3,
    ),
    SharedRoomInfo(id: 'sr_2', name: '产品讨论', members: 1, joined: joined),
  ];

  @override
  Future<void> joinRoom(String roomId) async {
    joined = true;
  }

  @override
  Future<void> leaveRoom(String roomId) async {
    left = true;
  }
}

void main() {
  late Directory dataDirectory;

  setUp(() async {
    dataDirectory = await Directory.systemTemp.createTemp('dobuilder_urooms_');
  });

  tearDown(() async {
    await deleteTempDirectory(dataDirectory);
  });

  Widget wrap(Widget child) => MaterialApp(home: Scaffold(body: child));

  /// 页面加载期有无限动画（CircularProgressIndicator），不能用 pumpAndSettle；
  /// 文件/HTTP 的真实异步需要 runAsync 让出事件循环，再 pump 把结果画出来。
  Future<void> settle(WidgetTester tester) async {
    for (var index = 0; index < 10; index += 1) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 20));
    }
  }

  testWidgets('未登录时不再有登录表单，改为「登录账号」', (tester) async {
    final client = MockClient(
      (_) async => http.Response('{"error":"not logged in"}', 401),
    );
    final controller = AccountController(
      dataDirectory: dataDirectory,
      accountService: AccountService(
        dataDirectory: dataDirectory,
        client: client,
      ),
      provisionService: TerminalProvisionService(client: client),
    );
    addTearDown(controller.dispose);
    await tester.runAsync(() => controller.load());

    await tester.pumpWidget(
      wrap(
        UserRoomsPage(
          controller: controller,
          serverUrl: 'https://chat.example.com',
          onGoToAccount: () {},
        ),
      ),
    );
    await settle(tester);

    expect(find.text('用户聊天室'), findsOneWidget);
    expect(find.text('登录账号'), findsOneWidget);
    expect(find.text('邮箱'), findsNothing);
    expect(find.text('6 位验证码'), findsNothing);
  });

  testWidgets('已登录时列出房间，并能加入未加入的房间', (tester) async {
    final account = _FakeAccount(dataDirectory);
    final controller = AccountController(
      dataDirectory: dataDirectory,
      accountService: account,
      provisionService: TerminalProvisionService(),
    );
    addTearDown(controller.dispose);
    await tester.runAsync(() => controller.load());

    await tester.pumpWidget(wrap(UserRoomsPage(controller: controller)));
    await settle(tester);

    expect(find.text('DoBuilder 用户交流'), findsOneWidget);
    expect(find.text('产品讨论'), findsOneWidget);
    expect(find.text('进入'), findsOneWidget);
    expect(find.text('加入'), findsOneWidget);
    expect(find.textContaining('主账号'), findsOneWidget);
    expect(find.textContaining('owner@example.com'), findsOneWidget);
    // 已加入房间展示最近消息预览与未读徽标。
    expect(find.text('小明：你好'), findsOneWidget);
    expect(find.text('3'), findsOneWidget);

    await tester.tap(find.text('加入'));
    await settle(tester);
    expect(account.joined, isTrue);
    expect(find.text('加入'), findsNothing);
    expect(find.text('进入'), findsNWidgets(2));
  });

  testWidgets('房间列表可按名称搜索过滤', (tester) async {
    final account = _FakeAccount(dataDirectory);
    final controller = AccountController(
      dataDirectory: dataDirectory,
      accountService: account,
      provisionService: TerminalProvisionService(),
    );
    addTearDown(controller.dispose);
    await tester.runAsync(() => controller.load());

    await tester.pumpWidget(wrap(UserRoomsPage(controller: controller)));
    await settle(tester);

    expect(find.text('DoBuilder 用户交流'), findsOneWidget);
    expect(find.text('产品讨论'), findsOneWidget);
    await tester.enterText(find.byType(TextField).first, '产品');
    await settle(tester);
    expect(find.text('DoBuilder 用户交流'), findsNothing);
    expect(find.text('产品讨论'), findsOneWidget);
    await tester.enterText(find.byType(TextField).first, '不存在');
    await settle(tester);
    expect(find.text('没有匹配的聊天室'), findsOneWidget);
  });

  testWidgets('已加入非房主房间展示退出按钮并能退出', (tester) async {
    final account = _FakeAccount(dataDirectory)..joined = true;
    final controller = AccountController(
      dataDirectory: dataDirectory,
      accountService: account,
      provisionService: TerminalProvisionService(),
    );
    addTearDown(controller.dispose);
    await tester.runAsync(() => controller.load());

    await tester.pumpWidget(wrap(UserRoomsPage(controller: controller)));
    await settle(tester);

    expect(find.byTooltip('退出聊天室'), findsOneWidget);
    await tester.tap(find.byTooltip('退出聊天室'));
    await settle(tester);
    expect(find.text('退出聊天室「产品讨论」'), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, '退出'));
    await settle(tester);
    expect(account.left, isTrue);
  });

  test('账号会话 payload 解析：登录响应里的 user 决定角色', () {
    final json = _authPayload();
    final user = AccountUser.tryParse(json['user']);
    expect(user?.id, 'usr_1');
    expect(user?.isOwner, isTrue);
    // 终端申请返回的终局信息走 createWithSession 的解析，这里只做 JSON 可编码校验。
    expect(jsonEncode(_terminalPayload()).contains('term_1'), isTrue);
  });
}
