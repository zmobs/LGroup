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

    await tester.tap(find.byTooltip('双屏'));
    await pumpFrames(tester);
    final rightPane = find.byKey(const ValueKey('dual-pane-right'));
    expect(rightPane, findsOneWidget);

    final sidebarTasks = find.descendant(
      of: find.byType(AppSidebar),
      matching: find.text('任务中心'),
    );
    expect(sidebarTasks, findsOneWidget);

    final gesture = await tester.startGesture(
      tester.getCenter(sidebarTasks),
      kind: PointerDeviceKind.mouse,
    );
    await tester.pump();
    await gesture.moveBy(const Offset(30, 0));
    await tester.pump();
    await gesture.moveTo(tester.getCenter(rightPane));
    await tester.pump();
    await gesture.up();
    await pumpFrames(tester);

    final title = find.byKey(const ValueKey('dual-pane-title'));
    expect(title, findsOneWidget);
    expect(tester.widget<Text>(title).data, '任务中心');
    expect(find.byKey(const ValueKey('nav-pinned-tasks')), findsOneWidget);
    expect(
      tester.widget<AppSidebar>(find.byType(AppSidebar)).pinnedId,
      NavSectionId.tasks,
    );
  });
}
