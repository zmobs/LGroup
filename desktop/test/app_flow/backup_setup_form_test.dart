import 'package:flutter/material.dart';
import 'package:lgroup_app_kit/core/nav_sections.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/app_flow_harness.dart';
import '../support/sidebar_navigation.dart';

void main() {
  late MemoryDiaryRepository diaryRepository;

  setUpAll(initAppFlowTestDatabase);

  setUp(() {
    diaryRepository = MemoryDiaryRepository();
  });

  testWidgets('backup page adds Baidu through the unified entry', (
    tester,
  ) async {
    final database = await openAppDatabase();
    addTearDown(database.close);
    await pumpApp(tester, database, diaryRepository);

    await tapSidebarSection(tester, NavSectionId.backup);

    expect(find.text('备份内容'), findsOneWidget);
    expect(find.text('备份位置'), findsOneWidget);
    expect(find.text('添加备份仓'), findsOneWidget);

    await tester.ensureVisible(find.text('添加备份仓'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('添加备份仓'));
    await tester.pumpAndSettle();

    expect(find.text('选择备份仓类型'), findsOneWidget);
    expect(find.text('本地目录'), findsOneWidget);
    expect(find.text('百度网盘'), findsOneWidget);

    await tester.tap(find.text('百度网盘'));
    await tester.pumpAndSettle();

    expect(find.text('AppKey'), findsOneWidget);
    expect(find.text('SecretKey'), findsOneWidget);
    expect(find.text('应用名'), findsOneWidget);

    final fields = find.byType(TextFormField);
    expect(fields, findsNWidgets(3));

    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(find.text('选择备份仓类型'), findsNothing);
    expect(find.text('添加备份仓'), findsOneWidget);
  });
}
