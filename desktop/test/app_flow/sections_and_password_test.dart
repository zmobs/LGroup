import 'package:dobuilder_app_kit/core/nav_sections.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/app_flow_harness.dart';
import '../support/sidebar_navigation.dart';

void main() {
  late MemoryDiaryRepository diaryRepository;

  setUpAll(initAppFlowTestDatabase);

  setUp(() {
    diaryRepository = MemoryDiaryRepository();
  });

  testWidgets('switches sections and saves a password', (tester) async {
    final database = await openAppDatabase();
    addTearDown(database.close);
    await pumpApp(tester, database, diaryRepository);

    expect(find.text('管理入口'), findsNothing);
    expect(find.text('运行记录'), findsNothing);

    await tapSidebarSection(tester, NavSectionId.vault);
    // 保险箱页是一个混合列表：顶部有类型筛选器与统一的「新建凭据」入口。
    expect(find.text('新建凭据'), findsOneWidget);
    expect(find.text('全部'), findsOneWidget);
    expect(find.text('密码凭据'), findsOneWidget);
    expect(find.text('文件夹凭据'), findsOneWidget);

    // 新建入口是一个菜单，两种依据都从这里进。
    await tester.tap(find.text('新建凭据'));
    await pumpFrames(tester);
    expect(find.text('新建密码凭据'), findsOneWidget);
    expect(find.text('导入文件夹凭据'), findsOneWidget);

    await tester.tap(find.text('新建密码凭据'));
    await pumpFrames(tester);

    // 字段按提示文案 / 前缀图标定位，不用列表下标：表单在「账号」前插了「分组」
    // 字段，按下标取会把值整体填错一行（账号收到手机号）。
    Future<void> fill(Finder field, String value) async {
      await tester.ensureVisible(field);
      await tester.enterText(field, value);
    }

    await fill(fieldByHint('例如：GitHub'), 'GitHub');
    await fill(fieldByHint('例如：https://github.com'), 'https://github.com');
    await fill(fieldByHint('登录账号或用户名'), 'octocat');
    // 手机号与邮箱的提示文案都是「选填」，改用各自的图标区分。
    await fill(fieldByIcon(Icons.smartphone_rounded), '13800138000');
    await fill(fieldByIcon(Icons.alternate_email_rounded), 'me@example.com');
    await fill(fieldByHint('输入或生成一个密码'), 'secret123');

    await tester.tap(find.widgetWithText(FilledButton, '保存'));
    await pumpFrames(tester);

    expect(find.text('GitHub'), findsOneWidget);
    final rows = await database.query('password_entries');
    expect(rows, hasLength(1));
    expect(rows.first['title'], 'GitHub');
    expect(rows.first['website'], 'https://github.com');
    expect(rows.first['username'], 'octocat');
    expect(rows.first['phone'], '13800138000');
    expect(rows.first['email'], 'me@example.com');
    expect(rows.first['password'], 'secret123');
  });
}
