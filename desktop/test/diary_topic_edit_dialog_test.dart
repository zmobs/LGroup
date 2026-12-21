import 'package:dobuilder_app_kit/data/diary_topic_repository.dart';
import 'package:dobuilder_app_kit/data/diary_topic_variables.dart';
import 'package:dobuilder_app_kit/widgets/diary_topic_edit_dialog.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  DiaryTopic topic({String name = '咖啡记录', String description = ''}) {
    final now = DateTime(2026, 12, 7, 9);
    return DiaryTopic(
      id: 'tp_1a2b3c4d',
      name: name,
      description: description,
      createdAt: now,
      updatedAt: now,
    );
  }

  Future<_HostState> openDialog(
    WidgetTester tester, {
    DiaryTopic? target,
    List<TopicVariable> variables = const [],
  }) async {
    await tester.pumpWidget(
      _Host(topic: target ?? topic(), variables: variables),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    return tester.state<_HostState>(find.byType(_Host));
  }

  testWidgets('回填名称、说明与变量，最多 12 个的提示可见', (tester) async {
    await openDialog(
      tester,
      target: topic(description: '每天一杯'),
      variables: [TopicVariable(name: '杯数', unit: '杯', scale: 0)],
    );

    expect(find.widgetWithText(TextField, '咖啡记录'), findsOneWidget);
    expect(find.widgetWithText(TextField, '每天一杯'), findsOneWidget);
    expect(find.widgetWithText(TextField, '杯数'), findsOneWidget);
    expect(find.widgetWithText(TextField, '杯'), findsOneWidget);
    expect(find.textContaining('最多 12 个'), findsOneWidget);
  });

  testWidgets('改名、改说明、加变量后保存带回结果', (tester) async {
    final host = await openDialog(tester);

    await tester.enterText(find.widgetWithText(TextField, '咖啡记录'), '咖啡与花费');
    await tester.enterText(
      find.widgetWithText(TextField, '说明（可选）'),
      '记录每天的摄入与开销',
    );
    await tester.tap(find.text('添加变量'));
    await tester.pumpAndSettle();

    final rowFields = find.widgetWithText(TextField, '变量名');
    expect(rowFields, findsOneWidget);
    await tester.enterText(rowFields, '花费');
    await tester.enterText(find.widgetWithText(TextField, '单位'), '元');

    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();

    final result = host.result;
    expect(result, isNotNull);
    expect(result!.name, '咖啡与花费');
    expect(result.description, '记录每天的摄入与开销');
    expect(result.variables, hasLength(1));
    expect(result.variables.single.name, '花费');
    expect(result.variables.single.unit, '元');
  });

  testWidgets('名称为空时不保存，提示后仍停在弹窗', (tester) async {
    final host = await openDialog(tester);

    await tester.enterText(find.widgetWithText(TextField, '咖啡记录'), '   ');
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();

    expect(host.result, isNull);
    expect(find.text('编辑主题'), findsOneWidget);
    expect(find.text('主题名不能为空'), findsOneWidget);
  });

  testWidgets('变量名重复时不保存', (tester) async {
    final host = await openDialog(
      tester,
      variables: [TopicVariable(name: '杯数')],
    );

    await tester.tap(find.text('添加变量'));
    await tester.pumpAndSettle();
    await tester.enterText(find.widgetWithText(TextField, '变量名').last, '杯数');
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();

    expect(host.result, isNull);
    expect(find.textContaining('变量名重复'), findsOneWidget);
  });

  testWidgets('改变量名时带回改名映射', (tester) async {
    final host = await openDialog(
      tester,
      variables: [TopicVariable(name: '杯数', unit: '杯', scale: 0)],
    );

    await tester.enterText(find.widgetWithText(TextField, '杯数'), '杯数2');
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();

    final result = host.result;
    expect(result, isNotNull);
    expect(result!.variables.single.name, '杯数2');
    expect(result.variableRenames, {'杯数': '杯数2'});
  });

  testWidgets('删除变量行后保存，变量列表随之减少', (tester) async {
    final host = await openDialog(
      tester,
      variables: [
        TopicVariable(name: '杯数', unit: '杯', scale: 0),
        TopicVariable(name: '花费', unit: '元', scale: 2),
      ],
    );

    await tester.tap(find.byTooltip('删除变量').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();

    final result = host.result;
    expect(result, isNotNull);
    expect(result!.variables, hasLength(1));
    expect(result.variables.single.name, '花费');
  });
}

class _Host extends StatefulWidget {
  const _Host({required this.topic, required this.variables});

  final DiaryTopic topic;
  final List<TopicVariable> variables;

  @override
  State<_Host> createState() => _HostState();
}

class _HostState extends State<_Host> {
  DiaryTopicEditResult? result;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () async {
              final value = await showDialog<DiaryTopicEditResult>(
                context: context,
                builder: (_) => DiaryTopicEditDialog(
                  topic: widget.topic,
                  variables: widget.variables,
                ),
              );
              if (mounted) {
                setState(() => result = value);
              }
            },
            child: const Text('open'),
          ),
        ),
      ),
    );
  }
}
