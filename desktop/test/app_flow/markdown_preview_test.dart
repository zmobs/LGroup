import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/app_flow_harness.dart';

void main() {
  late MemoryDiaryRepository diaryRepository;

  setUpAll(initAppFlowTestDatabase);

  setUp(() {
    diaryRepository = MemoryDiaryRepository();
  });

  testWidgets('markdown preview renders the document', (tester) async {
    final database = await openAppDatabase();
    addTearDown(database.close);
    await pumpApp(tester, database, diaryRepository);

    final editor = find.byType(TextField).first;
    await tester.enterText(editor, '# 标题\n\n**加粗**');
    await tester.pump();

    await tester.tap(find.byTooltip('视图模式：编辑'));
    await pumpFrames(tester);
    await tester.tap(find.text('预览'));
    await pumpFrames(tester);

    expect(find.text('标题'), findsOneWidget);
    expect(find.text('加粗'), findsOneWidget);
  });
}
