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

  testWidgets('PEM 文件直接从工作区打开，不再询问是否以文本打开', (tester) async {
    final database = await openAppDatabase();
    addTearDown(database.close);

    late Directory directory;
    late String path;
    const pem =
        '-----BEGIN PRIVATE KEY-----\nZGVtbw==\n'
        '-----END PRIVATE KEY-----\n';
    await tester.runAsync(() async {
      directory = await Directory.systemTemp.createTemp('do_builder_open_pem_');
      path = p.join(directory.path, 'server.pem');
      await File(path).writeAsString(pem);
    });
    addTearDown(() async {
      if (await directory.exists()) {
        await directory.delete(recursive: true);
      }
    });

    await pumpApp(tester, database, diaryRepository);

    await tester.tap(find.byTooltip('打开文件'));
    await pumpUntil(tester, find.text('文件路径'));

    final dialog = find.byType(AlertDialog);
    await tester.enterText(
      find.descendant(of: dialog, matching: find.byType(TextField)),
      path,
    );
    await tester.tap(find.descendant(of: dialog, matching: find.text('打开')));

    await pumpUntil(tester, find.byType(CodeEditor));
    expect(find.text('无法识别的文件类型'), findsNothing);
    final editor = tester.widget<CodeEditor>(find.byType(CodeEditor).first);
    expect(editor.controller.text, pem);
  });
}
