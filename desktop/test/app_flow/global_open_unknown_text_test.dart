import 'dart:io';

import 'package:dobuilder_app_kit/widgets/code_editor.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import '../support/app_flow_harness.dart';

void main() {
  late MemoryDiaryRepository diaryRepository;

  setUpAll(initAppFlowTestDatabase);

  setUp(() {
    diaryRepository = MemoryDiaryRepository();
  });

  testWidgets('以文本打开未识别文件后，工作区标签能显示文件内容', (tester) async {
    final database = await openAppDatabase();
    addTearDown(database.close);

    late Directory directory;
    late String path;
    await tester.runAsync(() async {
      directory = await Directory.systemTemp.createTemp(
        'do_builder_global_unknown_text_',
      );
      path = p.join(directory.path, 'secret.token');
      await File(path).writeAsString('token: demo\n');
    });
    addTearDown(() async {
      if (await directory.exists()) {
        await directory.delete(recursive: true);
      }
    });

    await pumpApp(tester, database, diaryRepository);

    // 快捷入口「打开文件」与 Ctrl+O 是同一个全局入口。
    await tester.tap(find.byTooltip('打开文件'));
    await pumpUntil(tester, find.text('文件路径'));

    final dialog = find.byType(AlertDialog);
    await tester.enterText(
      find.descendant(of: dialog, matching: find.byType(TextField)),
      path,
    );
    await tester.tap(find.descendant(of: dialog, matching: find.text('打开')));

    await pumpUntil(tester, find.text('无法识别的文件类型'));
    await tester.tap(find.text('以文本打开'));

    // 未勾选「默认」也要能打开：这里检查标签里真的出现了编辑器与文件内容，
    // 而不是停留在「该文件不是支持的文本或图片格式」的错误页。
    await pumpUntil(tester, find.byType(CodeEditor));
    expect(find.text('该文件不是支持的文本或图片格式'), findsNothing);
    final editor = tester.widget<CodeEditor>(find.byType(CodeEditor).first);
    expect(editor.controller.text, contains('token: demo'));
  });
}
