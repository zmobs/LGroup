import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/app_flow_harness.dart';

void main() {
  late MemoryDiaryRepository diaryRepository;

  setUpAll(initAppFlowTestDatabase);

  setUp(() {
    diaryRepository = MemoryDiaryRepository();
  });

  testWidgets('默认双屏：左栏日记，右栏自动显示日历', (tester) async {
    final database = await openAppDatabase();
    addTearDown(database.close);
    await pumpApp(tester, database, diaryRepository);
    await pumpFrames(tester);

    expect(find.byKey(const ValueKey('dual-pane-frame')), findsOneWidget);
    expect(find.byKey(const ValueKey('dual-pane-right')), findsOneWidget);
    expect(find.byKey(const ValueKey('diary-calendar-pane')), findsOneWidget);
    final title = find.byKey(const ValueKey('dual-pane-title'));
    expect(title, findsOneWidget);
    expect(tester.widget<Text>(title).data, '日历');
  });
}
