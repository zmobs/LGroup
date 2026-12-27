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

  testWidgets('双屏：固定分区、侧栏置灰、取消固定与退出', (tester) async {
    final database = await openAppDatabase();
    addTearDown(database.close);
    await pumpApp(tester, database, diaryRepository);
    await pumpFrames(tester);

    // 先到一个无门禁分区：离开日记后右栏日历清空（后开覆盖，离开失效）。
    await tapSidebarSection(tester, NavSectionId.apps);
    await pumpFrames(tester);
    expect(find.byKey(const ValueKey('dual-pane-empty')), findsOneWidget);
    expect(find.byKey(const ValueKey('dual-pane-frame')), findsOneWidget);

    // 固定当前分区（应用）→ 右栏显示该分区，左栏回退到上一个分区。
    await tester.tap(find.text('固定当前分区'));
    await pumpFrames(tester);
    // 固定分区页由页面自身页头承载（无双页头），右栏操作收进页头菜单。
    expect(find.byKey(const ValueKey('dual-pane-title')), findsNothing);
    expect(find.byKey(const ValueKey('pane-host-actions')), findsOneWidget);
    expect(find.text('应用'), findsWidgets);

    // 侧栏对应项显示固定图标且不可点。
    expect(find.byKey(const ValueKey('nav-pinned-apps')), findsOneWidget);
    final sidebar = tester.widget<AppSidebar>(find.byType(AppSidebar));
    expect(sidebar.pinnedId, NavSectionId.apps);
    final pinnedInk = find
        .ancestor(
          of: find.byKey(const ValueKey('nav-pinned-apps')),
          matching: find.byType(InkWell),
        )
        .first;
    expect(tester.widget<InkWell>(pinnedInk).onTap, isNull);

    // 取消固定：从页头「右栏操作」菜单点「取消固定」→ 右栏回到空态，双屏保持开启。
    await tester.tap(find.byKey(const ValueKey('pane-host-actions')));
    await tester.pump();
    await pumpFrames(tester);
    await tester.tap(find.text('取消固定'));
    await pumpFrames(tester);
    expect(find.byKey(const ValueKey('dual-pane-empty')), findsOneWidget);
    expect(find.byKey(const ValueKey('nav-pinned-apps')), findsNothing);
    expect(tester.widget<AppSidebar>(find.byType(AppSidebar)).pinnedId, isNull);

    // 退出双屏：右栏整体消失。
    await tester.tap(find.byTooltip('双屏'));
    await pumpFrames(tester);
    expect(find.byKey(const ValueKey('dual-pane-right')), findsNothing);
    expect(find.byKey(const ValueKey('dual-pane-empty')), findsNothing);
  });
}
