import 'dart:io';

import 'package:dobuilder_app_kit/widgets/code_editor.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import '../support/app_flow_harness.dart';

/// 按 UTF-16LE + BOM 写文件；Windows 的 `reg export`、PowerShell 5 输出都是这种编码。
List<int> _utf16LeBytes(String text) {
  final bytes = <int>[0xFF, 0xFE];
  for (final unit in text.codeUnits) {
    bytes
      ..add(unit & 0xFF)
      ..add(unit >> 8);
  }
  return bytes;
}

void main() {
  late MemoryDiaryRepository diaryRepository;

  setUpAll(initAppFlowTestDatabase);

  setUp(() {
    diaryRepository = MemoryDiaryRepository();
  });

  testWidgets('UTF-16 文本即使扩展名未知也能以文本打开并正确解码', (tester) async {
    final database = await openAppDatabase();
    addTearDown(database.close);

    late Directory directory;
    late String path;
    const content = '名称: 演示\n说明: 中文内容\n';
    await tester.runAsync(() async {
      directory = await Directory.systemTemp.createTemp(
        'do_builder_global_utf16_',
      );
      path = p.join(directory.path, 'config.token');
      await File(path).writeAsBytes(_utf16LeBytes(content));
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

    await pumpUntil(tester, find.text('无法识别的文件类型'));
    await tester.tap(find.text('以文本打开'));

    await pumpUntil(tester, find.byType(CodeEditor));
    final editor = tester.widget<CodeEditor>(find.byType(CodeEditor).first);
    expect(editor.controller.text, content);
  });
}
