import 'package:dobuilder_app_kit/data/diary_topic_records.dart';
import 'package:dobuilder_app_kit/data/diary_topic_repository.dart';
import 'package:dobuilder_app_kit/data/diary_topic_variables.dart';
import 'package:do_builder/screens/diary_topic_dialogs.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  DiaryTopic topic({String name = '咖啡记录', bool archived = false}) {
    final now = DateTime(2026, 12, 7, 9);
    return DiaryTopic(
      id: 'tp_${name.hashCode}',
      name: name,
      description: '',
      createdAt: now,
      updatedAt: now,
      archivedAt: archived ? now : null,
    );
  }

  Future<void> pumpWithTrigger(
    WidgetTester tester,
    void Function(BuildContext context) open,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => open(context),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
  }

  List<TopicVariable> variables() => [
    TopicVariable(id: 'v_cup', name: '咖啡杯数', unit: '杯', scale: 0),
    TopicVariable(id: 'v_cost', name: '花费', unit: '元', scale: 2),
  ];

  DiaryTopicRecord record({
    String id = 'tr_1',
    String note = '下午拿铁',
    String dateKey = '2026-12-07',
    Map<String, int> values = const {'v_cup': 20000, 'v_cost': -355000},
  }) {
    final now = DateTime(2026, 12, 7, 9);
    return DiaryTopicRecord(
      id: id,
      topicId: 'tp_test',
      dateKey: dateKey,
      note: note,
      values: values,
      createdAt: now,
      updatedAt: now,
    );
  }

  testWidgets('列表默认显示在用主题，可切到已归档并打开', (tester) async {
    final active = topic(name: '咖啡记录');
    final archived = topic(name: '旧主题', archived: true);
    DiaryTopic? opened;

    await pumpWithTrigger(
      tester,
      (context) => showDialog<DiaryTopic>(
        context: context,
        builder: (_) => TopicListDialog(
          topics: [active],
          archivedTopics: [archived],
          onOpenTopic: (value) => opened = value,
          onCreateTopic: () {},
          onSearch: () {},
        ),
      ),
    );

    expect(find.text('咖啡记录'), findsOneWidget);
    expect(find.text('旧主题'), findsNothing);
    expect(find.textContaining('已归档'), findsOneWidget);

    await tester.tap(find.textContaining('已归档'));
    await tester.pumpAndSettle();
    expect(find.text('旧主题'), findsOneWidget);
    expect(find.text('咖啡记录'), findsNothing);
    expect(find.text('显示在用'), findsOneWidget);

    await tester.tap(find.text('旧主题'));
    await tester.pumpAndSettle();
    expect(opened?.name, '旧主题');
  });

  testWidgets('没有归档主题时不显示切换入口', (tester) async {
    await pumpWithTrigger(
      tester,
      (context) => showDialog<void>(
        context: context,
        builder: (_) => TopicListDialog(
          topics: [topic()],
          archivedTopics: const [],
          onOpenTopic: (_) {},
          onCreateTopic: () {},
          onSearch: () {},
        ),
      ),
    );

    expect(find.text('咖啡记录'), findsOneWidget);
    expect(find.text('已归档'), findsNothing);
  });

  testWidgets('在用主题详情显示归档入口，不显示恢复', (tester) async {
    var archivedTapped = false;
    await pumpWithTrigger(
      tester,
      (context) => showDialog<void>(
        context: context,
        builder: (_) => TopicDetailDialog(
          topicTitle: '咖啡记录',
          variables: const [],
          totals: const {},
          records: const [],
          onArchive: () => archivedTapped = true,
          onEditTopic: () {},
          onDelete: () {},
        ),
      ),
    );

    expect(find.text('归档'), findsOneWidget);
    expect(find.text('恢复'), findsNothing);
    expect(find.text('删除'), findsOneWidget);
    expect(find.text('已归档'), findsNothing);

    await tester.tap(find.text('归档'));
    await tester.pumpAndSettle();
    expect(archivedTapped, isTrue);
  });

  testWidgets('已归档主题详情只显示恢复，并标记已归档', (tester) async {
    var restored = false;
    var edited = false;
    await pumpWithTrigger(
      tester,
      (context) => showDialog<void>(
        context: context,
        builder: (_) => TopicDetailDialog(
          topicTitle: '旧主题',
          archived: true,
          variables: const [],
          totals: const {},
          records: const [],
          onEditTopic: () => edited = true,
          onRestore: () => restored = true,
        ),
      ),
    );

    expect(find.text('已归档'), findsOneWidget);
    expect(find.text('恢复'), findsOneWidget);
    expect(find.text('归档'), findsNothing);
    expect(find.text('编辑主题'), findsNothing);

    await tester.tap(find.text('恢复'));
    await tester.pumpAndSettle();
    expect(restored, isTrue);
    expect(edited, isFalse);
  });

  testWidgets('详情按变量 id 显示累计值，并列出记录', (tester) async {
    await pumpWithTrigger(
      tester,
      (context) => showDialog<void>(
        context: context,
        builder: (_) => TopicDetailDialog(
          topicTitle: '咖啡记录',
          variables: variables(),
          totals: const {'v_cup': 50000, 'v_cost': -355000},
          records: [record()],
        ),
      ),
    );

    expect(find.text('记录 · 1 条'), findsOneWidget);
    expect(find.text('下午拿铁'), findsOneWidget);
    expect(find.textContaining('5 杯'), findsOneWidget);
    // 累计值在汇总区与记录行里各出现一次。
    expect(find.textContaining('-35.50 元'), findsWidgets);
  });

  testWidgets('点击记录触发编辑回调并关闭详情', (tester) async {
    DiaryTopicRecord? edited;
    await pumpWithTrigger(
      tester,
      (context) => showDialog<void>(
        context: context,
        builder: (_) => TopicDetailDialog(
          topicTitle: '咖啡记录',
          variables: const [],
          totals: const {},
          records: [record()],
          onEditRecord: (value) => edited = value,
        ),
      ),
    );

    await tester.tap(find.text('下午拿铁'));
    await tester.pumpAndSettle();
    expect(edited?.id, 'tr_1');
    expect(find.byType(TopicDetailDialog), findsNothing);
  });

  testWidgets('在用主题详情可「新增记录」，点击后关闭弹窗并回调', (tester) async {
    var created = false;
    await pumpWithTrigger(
      tester,
      (context) => showDialog<void>(
        context: context,
        builder: (_) => TopicDetailDialog(
          topicTitle: '咖啡记录',
          variables: const [],
          totals: const {},
          records: const [],
          onCreateRecord: () => created = true,
        ),
      ),
    );

    expect(find.text('新增记录'), findsOneWidget);
    expect(find.textContaining('主题只做变量统计'), findsOneWidget);

    await tester.tap(find.text('新增记录'));
    await tester.pumpAndSettle();

    expect(created, isTrue);
    expect(find.text('新增记录'), findsNothing);
  });

  testWidgets('归档主题不给「新增记录」入口，但还能删除', (tester) async {
    var deleted = false;
    await pumpWithTrigger(
      tester,
      (context) => showDialog<void>(
        context: context,
        builder: (_) => TopicDetailDialog(
          topicTitle: '旧主题',
          archived: true,
          variables: const [],
          totals: const {},
          records: const [],
          onRestore: () {},
          onDelete: () => deleted = true,
        ),
      ),
    );

    expect(find.text('新增记录'), findsNothing);
    expect(find.textContaining('新增记录'), findsNothing);
    expect(find.text('删除'), findsOneWidget);

    await tester.tap(find.text('删除'));
    await tester.pumpAndSettle();
    expect(deleted, isTrue);
  });

  testWidgets('记录编辑器解析日期与变量数值', (tester) async {
    TopicRecordEditResult? result;
    await pumpWithTrigger(
      tester,
      (context) async => result = await showDialog<TopicRecordEditResult>(
        context: context,
        builder: (_) =>
            TopicRecordDialog(variables: variables(), todayKey: '2026-12-07'),
      ),
    );

    await tester.enterText(find.byType(TextField).at(1), '下午拿铁');
    await tester.enterText(find.byType(TextField).at(2), '2');
    await tester.enterText(find.byType(TextField).at(3), '-35.50');
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();

    expect(result?.dateKey, '2026-12-07');
    expect(result?.note, '下午拿铁');
    expect(result?.values['v_cup'], TopicVariables.parseToMicros('2'));
    expect(result?.values['v_cost'], TopicVariables.parseToMicros('-35.50'));
  });
}
