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

    // 固定当前分区（应用，未声明 compact）→ 右栏显示未适配提示，左栏回退。
    await tester.tap(find.text('固定当前分区'));
    await pumpFrames(tester);
    expect(
      find.byKey(const ValueKey('dual-pane-compact-unsupported')),
      findsOneWidget,
    );
    expect(find.text('「应用」暂未适配右屏窄栏'), findsOneWidget);
    expect(find.text('移到左屏'), findsOneWidget);
    final title = find.byKey(const ValueKey('dual-pane-title'));
    expect(title, findsOneWidget);
    expect(tester.widget<Text>(title).data, '应用');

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

    // 取消固定：右栏外壳「取消固定」→ 右栏回到空态，双屏保持开启。
    await tester.tap(find.byTooltip('取消固定'));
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
