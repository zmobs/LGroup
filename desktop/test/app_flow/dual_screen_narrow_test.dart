import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/app_flow_harness.dart';

void main() {
  late MemoryDiaryRepository diaryRepository;

  setUpAll(initAppFlowTestDatabase);

  setUp(() {
    diaryRepository = MemoryDiaryRepository();
  });

  testWidgets('窄窗被动折叠：主区提示，拉宽自动恢复，可一键关闭', (tester) async {
    final database = await openAppDatabase();
    addTearDown(database.close);
    await pumpApp(tester, database, diaryRepository);
    await pumpFrames(tester);

    await tester.tap(find.byTooltip('JS 控制台'));
    await pumpFrames(tester);
    expect(find.byKey(const ValueKey('dual-pane-title')), findsOneWidget);

    // 收窄到阈值以下：右栏隐藏、内容保留、主区出现常驻提示条。
    tester.view.physicalSize = const Size(1000, 900);
    await tester.pump();
    await pumpFrames(tester);
    expect(find.byKey(const ValueKey('dual-pane-right')), findsNothing);
    expect(
      find.byKey(const ValueKey('dual-pane-collapsed-banner')),
      findsOneWidget,
    );
    expect(find.textContaining('JS 控制台'), findsWidgets);

    // 拉宽：提示条消失，右栏内容自动恢复。
    tester.view.physicalSize = const Size(1440, 900);
    await tester.pump();
    await pumpFrames(tester);
    expect(
      find.byKey(const ValueKey('dual-pane-collapsed-banner')),
      findsNothing,
    );
    final title = find.byKey(const ValueKey('dual-pane-title'));
    expect(title, findsOneWidget);
    expect(tester.widget<Text>(title).data, 'JS 控制台');

    // 再次收窄后点提示条「关闭」：真正关闭内容，拉宽不再恢复。
    tester.view.physicalSize = const Size(1000, 900);
    await tester.pump();
    await pumpFrames(tester);
    await tester.tap(find.byKey(const ValueKey('dual-pane-collapsed-close')));
    await pumpFrames(tester);
    expect(
      find.byKey(const ValueKey('dual-pane-collapsed-banner')),
      findsNothing,
    );

    tester.view.physicalSize = const Size(1440, 900);
    await tester.pump();
    await pumpFrames(tester);
    expect(find.byKey(const ValueKey('dual-pane-empty')), findsOneWidget);
  });
}
