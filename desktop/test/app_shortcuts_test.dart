import 'package:dobuilder_app_kit/core/app_shortcuts.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('Ctrl+O 触发打开文件回调', (tester) async {
    var opened = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: openFileShortcut(
          onOpenFile: () async => opened++,
          child: const Focus(
            autofocus: true,
            child: Scaffold(body: SizedBox.expand()),
          ),
        ),
      ),
    );
    await tester.pump();

    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyO);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();

    expect(opened, 1);
  });

  testWidgets('Ctrl+S 不触发打开文件回调', (tester) async {
    var opened = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: openFileShortcut(
          onOpenFile: () async => opened++,
          child: const Focus(
            autofocus: true,
            child: Scaffold(body: SizedBox.expand()),
          ),
        ),
      ),
    );
    await tester.pump();

    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyS);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();

    expect(opened, 0);
  });
}
