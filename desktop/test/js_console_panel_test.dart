import 'package:dobuilder_app_kit/services/js_console/js_console_service.dart';
import 'package:dobuilder_app_kit/widgets/js_console_panel.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fake_app_config.dart';
import 'support/fake_js_engine.dart';

void main() {
  late JsConsoleService service;
  late FakeJsEngine engine;

  setUp(() {
    // 输入框聚焦时会有光标闪烁动画，固定光标避免等待动画稳定。
    EditableText.debugDeterministicCursor = true;
    engine = FakeJsEngine();
    service = JsConsoleService(
      config: FakeAppConfig(),
      engineFactory: () => engine,
    );
  });

  tearDown(() {
    EditableText.debugDeterministicCursor = false;
    service.dispose();
  });

  Future<void> pumpPanel(WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            height: 320,
            child: JsConsolePanel(service: service, onClose: () {}),
          ),
        ),
      ),
    );
    await tester.pump();
  }

  Future<void> submit(WidgetTester tester, String text) async {
    await tester.enterText(find.byType(TextField), text);
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump();
  }

  testWidgets('runs a command and shows the value', (tester) async {
    await pumpPanel(tester);
    await submit(tester, '1 + 1');

    expect(find.textContaining('<<1 + 1>>'), findsOneWidget);
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      isEmpty,
    );
  });

  testWidgets('prints console output', (tester) async {
    await pumpPanel(tester);
    await submit(tester, 'console.log("hi")');

    expect(find.text('hi'), findsOneWidget);
  });

  testWidgets('shows errors from the engine', (tester) async {
    await pumpPanel(tester);
    await submit(tester, 'bad');

    expect(find.textContaining('SyntaxError: bad'), findsOneWidget);
  });

  testWidgets('arrow up recalls the last command', (tester) async {
    await pumpPanel(tester);
    await submit(tester, '2 + 2');

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pump();

    final field = tester.widget<TextField>(find.byType(TextField));
    expect(field.controller!.text, '2 + 2');
  });

  testWidgets('ctrl+l clears the output', (tester) async {
    await pumpPanel(tester);
    await submit(tester, '1 + 1');
    expect(find.textContaining('<<1 + 1>>'), findsOneWidget);

    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyL);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();

    expect(find.textContaining('<<1 + 1>>'), findsNothing);
  });

  testWidgets('reset button disposes the engine', (tester) async {
    await pumpPanel(tester);
    await submit(tester, '1 + 1');

    await tester.tap(find.byTooltip('重置会话'));
    await tester.pump();

    expect(engine.disposed, isTrue);
    expect(find.text('会话已重置'), findsOneWidget);
  });

  testWidgets('keeps the continuation prompt after an open block', (
    tester,
  ) async {
    await pumpPanel(tester);
    await submit(tester, 'if (true) {');

    expect(find.text('... '), findsOneWidget);

    await submit(tester, 'console.log(1)');
    await submit(tester, '}');

    expect(find.text('... '), findsNothing);
  });
}
