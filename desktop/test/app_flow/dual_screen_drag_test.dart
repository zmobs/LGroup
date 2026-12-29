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
      matching: find.text('工程'),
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

    // 工程未声明 compact：右栏给出未适配提示与「移到左屏」兜底。
    expect(
      find.byKey(const ValueKey('dual-pane-compact-unsupported')),
      findsOneWidget,
    );
    expect(find.text('「工程」暂未适配右屏窄栏'), findsOneWidget);
    expect(find.text('移到左屏'), findsOneWidget);
    expect(find.byKey(const ValueKey('nav-pinned-projects')), findsOneWidget);
    expect(
      tester.widget<AppSidebar>(find.byType(AppSidebar)).pinnedId,
      NavSectionId.projects,
    );
  });
}
