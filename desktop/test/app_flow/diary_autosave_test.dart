import 'package:dobuilder_app_kit/core/formatters.dart';
import 'package:dobuilder_app_kit/data/diary_pages.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/app_flow_harness.dart';

void main() {
  late MemoryDiaryRepository diaryRepository;

  setUpAll(initAppFlowTestDatabase);

  setUp(() {
    diaryRepository = MemoryDiaryRepository();
  });

  testWidgets('diary autosaves markdown content', (tester) async {
    final database = await openAppDatabase();
    addTearDown(database.close);
    await pumpApp(tester, database, diaryRepository);

    final editor = find.byType(TextField).first;
    const content = '# 今天\n\n完成了桌面应用';
    await tester.enterText(editor, content);
    await tester.pump(const Duration(milliseconds: 700));
    await tester.pump();

    final todayKey = formatDateKey(dateOnly(DateTime.now()));
    // 页模型落盘会带 page 标记（`<!-- page:start ... -->`），断言正文即可。
    final saved = diaryRepository.entries[todayKey];
    expect(saved, isNotNull);
    final pages = DiaryPages.split(saved!);
    expect(pages.map((page) => page.body.trim()), <String>[content]);
    expect(find.text('已保存'), findsOneWidget);
  });
}
