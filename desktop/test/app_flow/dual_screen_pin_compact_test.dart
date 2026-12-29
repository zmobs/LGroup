import 'package:lgroup_app_kit/core/nav_sections.dart';
import 'package:lgroup_app_kit/widgets/app_sidebar.dart';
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

  testWidgets('双屏：支持 compact 的分区固定后可从页头菜单移到左屏', (tester) async {
    final database = await openAppDatabase();
    addTearDown(database.close);
    await pumpApp(tester, database, diaryRepository);
    await pumpFrames(tester);

    await tapSidebarSection(tester, NavSectionId.dashboard);
    await pumpFrames(tester);
    await tester.tap(find.text('固定当前分区'));
    await pumpFrames(tester);

    // 支持 compact 的分区直接渲染页面自身页头，宿主操作收进页头菜单。
    expect(find.byKey(const ValueKey('dual-pane-title')), findsNothing);
    expect(find.byKey(const ValueKey('pane-host-actions')), findsOneWidget);
    expect(
      find.byKey(const ValueKey('dual-pane-compact-unsupported')),
      findsNothing,
    );

    await tester.tap(find.byKey(const ValueKey('pane-host-actions')));
    await tester.pump();
    await pumpFrames(tester);
    await tester.tap(find.byKey(const ValueKey('dual-pane-move-left')));
    await pumpFrames(tester);
    // 左栏原分区是日记：左右交换后右栏回到日记日历，千里眼落在左屏。
    expect(find.byKey(const ValueKey('diary-calendar-pane')), findsOneWidget);
    expect(tester.widget<AppSidebar>(find.byType(AppSidebar)).pinnedId, isNull);
  });
}
