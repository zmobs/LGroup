import 'package:dobuilder_app_kit/widgets/primary_mode_host.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _DraftEditor extends StatefulWidget {
  const _DraftEditor({this.focusNode, this.autofocus = false});

  final FocusNode? focusNode;
  final bool autofocus;

  @override
  State<_DraftEditor> createState() => _DraftEditorState();
}

class _DraftEditorState extends State<_DraftEditor> {
  final TextEditingController _text = TextEditingController();

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Material(
      child: Column(
        children: <Widget>[
          TextField(
            controller: _text,
            focusNode: widget.focusNode,
            autofocus: widget.autofocus,
          ),
          TextButton(
            onPressed: () => setState(() {}),
            child: const Text('刷新主界面'),
          ),
        ],
      ),
    );
  }
}

void main() {
  testWidgets('显示分身控制台时主终端子树保持挂起且状态不丢', (tester) async {
    var consoleVisible = false;
    late StateSetter setOuterState;

    await tester.pumpWidget(
      MaterialApp(
        home: StatefulBuilder(
          builder: (context, setState) {
            setOuterState = setState;
            return PrimaryModeHost(
              consoleVisible: consoleVisible,
              primary: const _DraftEditor(),
              console: const Scaffold(body: Text('分身控制台')),
            );
          },
        ),
      ),
    );

    await tester.enterText(find.byType(TextField), '还没保存的草稿');
    await tester.pump();

    setOuterState(() => consoleVisible = true);
    await tester.pump();

    expect(find.text('分身控制台'), findsOneWidget);
    expect(find.byType(TextField), findsNothing);
    // 子树仍在树上，只是处于 Offstage。
    expect(find.byType(TextField, skipOffstage: false), findsOneWidget);

    setOuterState(() => consoleVisible = false);
    await tester.pump();

    expect(find.byType(TextField), findsOneWidget);
    final field = tester.widget<TextField>(find.byType(TextField));
    expect(field.controller?.text, '还没保存的草稿');
  });

  testWidgets('主终端隐藏时释放编辑器焦点', (tester) async {
    final focusNode = FocusNode();
    addTearDown(focusNode.dispose);
    var consoleVisible = false;
    late StateSetter setOuterState;

    await tester.pumpWidget(
      MaterialApp(
        home: StatefulBuilder(
          builder: (context, setState) {
            setOuterState = setState;
            return PrimaryModeHost(
              consoleVisible: consoleVisible,
              primary: _DraftEditor(focusNode: focusNode, autofocus: true),
              console: const Scaffold(body: Text('分身控制台')),
            );
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(focusNode.hasFocus, isTrue);

    setOuterState(() => consoleVisible = true);
    await tester.pump();

    expect(focusNode.hasFocus, isFalse);
  });
}
