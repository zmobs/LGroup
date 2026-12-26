import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/app_flow_harness.dart';

void main() {
  late MemoryDiaryRepository diaryRepository;

  setUpAll(initAppFlowTestDatabase);

  setUp(() {
    diaryRepository = MemoryDiaryRepository();
  });

  testWidgets('JS 控制台默认落右栏，后开覆盖日历，可主动关闭', (tester) async {
    final database = await openAppDatabase();
    addTearDown(database.close);
    await pumpApp(tester, database, diaryRepository);
    await pumpFrames(tester);
    expect(find.byKey(const ValueKey('diary-calendar-pane')), findsOneWidget);

    await tester.tap(find.byTooltip('JS 控制台'));
    await pumpFrames(tester);

    final title = find.byKey(const ValueKey('dual-pane-title'));
    expect(tester.widget<Text>(title).data, 'JS 控制台');
    expect(find.byKey(const ValueKey('diary-calendar-pane')), findsNothing);

    await tester.tap(find.byTooltip('关闭'));
    await pumpFrames(tester);
    expect(find.byKey(const ValueKey('dual-pane-empty')), findsOneWidget);
  });
}
