import 'package:lgroup_app_kit/core/app_shortcuts.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('Ctrl+S 触发保存回调', (tester) async {
    var saved = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: saveShortcut(
          onSave: () async => saved++,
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

    expect(saved, 1);
  });
}
