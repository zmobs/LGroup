import 'package:lgroup_app_kit/core/nav_sections.dart';
import 'package:lgroup_app_kit/widgets/app_sidebar.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/app_flow_harness.dart';

void main() {
  late MemoryDiaryRepository diaryRepository;

  setUpAll(initAppFlowTestDatabase);

  setUp(() {
    diaryRepository = MemoryDiaryRepository();
  });

  testWidgets('双屏：从侧栏拖分区到右栏完成固定', (tester) async {
    final database = await openAppDatabase();
    addTearDown(database.close);
    await pumpApp(tester, database, diaryRepository);

    // 默认即双屏，无需再点「双屏」开启。
    await pumpFrames(tester);
    final rightPane = find.byKey(const ValueKey('dual-pane-right'));
    expect(rightPane, findsOneWidget);

    final sidebarApps = find.descendant(
      of: find.byType(AppSidebar),
      matching: find.text('应用'),
    );
    expect(sidebarApps, findsOneWidget);

    final gesture = await tester.startGesture(
      tester.getCenter(sidebarApps),
      kind: PointerDeviceKind.mouse,
    );
    await tester.pump();
    await gesture.moveBy(const Offset(30, 0));
    await tester.pump();
    await gesture.moveTo(tester.getCenter(rightPane));
    await tester.pump();
    await gesture.up();
    await pumpFrames(tester);

    // 固定分区页由页面自身页头承载，不再叠右栏标题栏，避免双页头。
    expect(find.byKey(const ValueKey('dual-pane-title')), findsNothing);
    expect(find.byKey(const ValueKey('pane-host-actions')), findsOneWidget);
    expect(find.text('应用'), findsWidgets);
    expect(find.byKey(const ValueKey('nav-pinned-apps')), findsOneWidget);
    expect(
      tester.widget<AppSidebar>(find.byType(AppSidebar)).pinnedId,
      NavSectionId.apps,
    );
  });
}
