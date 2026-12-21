import 'package:dobuilder_app_kit/widgets/code_editor.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  Future<void> pumpEditor(
    WidgetTester tester,
    TextEditingController controller, {
    bool showLineNumbers = true,
  }) async {
    final focusNode = FocusNode();
    addTearDown(controller.dispose);
    addTearDown(focusNode.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            height: 320,
            child: CodeEditor(
              controller: controller,
              focusNode: focusNode,
              showLineNumbers: showLineNumbers,
              style: const TextStyle(fontSize: 14, height: 1.5),
            ),
          ),
        ),
      ),
    );
  }

  testWidgets('renders one line number per line and updates with content', (
    tester,
  ) async {
    final controller = TextEditingController(text: 'a\nb');
    await pumpEditor(tester, controller);

    expect(find.text('1'), findsOneWidget);
    expect(find.text('2'), findsOneWidget);
    expect(find.text('3'), findsNothing);

    await tester.enterText(find.byType(TextField), 'a\nb\nc\nd');
    await tester.pump();

    expect(find.text('3'), findsOneWidget);
    expect(find.text('4'), findsOneWidget);
  });

  testWidgets('keeps a single line number for empty content', (tester) async {
    final controller = TextEditingController();
    await pumpEditor(tester, controller);

    expect(find.text('1'), findsOneWidget);
    expect(find.text('2'), findsNothing);
  });

  testWidgets('can be created without line numbers', (tester) async {
    final controller = TextEditingController(text: 'a\nb');
    await pumpEditor(tester, controller, showLineNumbers: false);

    expect(find.text('1'), findsNothing);
    expect(find.byType(TextField), findsOneWidget);
  });
}
