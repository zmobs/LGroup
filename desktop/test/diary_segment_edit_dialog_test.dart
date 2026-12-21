import 'dart:io';

import 'package:dobuilder_app_kit/data/diary_repository.dart';
import 'package:dobuilder_app_kit/data/diary_topic_variables.dart';
import 'package:dobuilder_app_kit/data/diary_segment_markdown.dart';
import 'package:dobuilder_app_kit/models/diary_tag_catalog.dart';
import 'package:dobuilder_app_kit/widgets/diary_segment_edit_dialog.dart';
import 'package:dobuilder_app_kit/widgets/diary_segment_status_button.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

DiaryTagCatalogItem _tag(String name) => DiaryTagCatalogItem(
  id: 'tag_$name',
  name: name,
  color: Colors.blue,
  createdAt: DateTime(2026),
  updatedAt: DateTime(2026),
);

/// widget 测试跑在假异步里，真实文件 IO 不会推进；碎片所在的日期用假仓库代替。
class _FakeRepository extends DiaryRepository {
  _FakeRepository({this.dateKey = '2026-10-28'}) : super(Directory.systemTemp);

  /// 碎片所在的日期；为 null 表示这个碎片还没落盘。
  final String? dateKey;

  @override
  Future<String?> dateKeyForSegment(String segmentId) async => dateKey;
}

class _Host extends StatefulWidget {
  const _Host({
    required this.segment,
    this.initialTags = const [],
    this.availableTags = const [],
    this.variablesByTopic = const {},
    this.loadTopicTotals,
    this.repository,
    this.isNew = false,
  });

  final DiarySegmentBlock segment;
  final List<String> initialTags;
  final List<DiaryTagCatalogItem> availableTags;
  final Map<String, List<TopicVariable>> variablesByTopic;
  final Future<Map<String, int>> Function(String topicId)? loadTopicTotals;
  final DiaryRepository? repository;
  final bool isNew;

  @override
  State<_Host> createState() => _HostState();
}

class _HostState extends State<_Host> {
  DiarySegmentEditResult? result;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      home: Scaffold(
        body: Center(
          child: Builder(
            builder: (context) => ElevatedButton(
              onPressed: () async {
                result = await showDialog<DiarySegmentEditResult>(
                  context: context,
                  builder: (_) => DiarySegmentEditDialog(
                    segment: widget.segment,
                    initialTags: widget.initialTags,
                    availableTags: widget.availableTags,
                    variablesByTopic: widget.variablesByTopic,
                    loadTopicTotals: widget.loadTopicTotals,
                    repository: widget.repository,
                    isNew: widget.isNew,
                  ),
                );
              },
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
  }
}

void main() {
  Future<_HostState> openDialog(
    WidgetTester tester, {
    List<String> initialTags = const [],
    List<DiaryTagCatalogItem> availableTags = const [],
    DiarySegmentBlock? segment,
    DiaryRepository? repository,
    Map<String, List<TopicVariable>> variablesByTopic = const {},
    Future<Map<String, int>> Function(String topicId)? loadTopicTotals,
    bool isNew = false,
  }) async {
    final target =
        segment ?? DiarySegmentMarkdown.newSegment(title: '改DoBuilder');
    await tester.pumpWidget(
      _Host(
        segment: target,
        initialTags: initialTags,
        availableTags: availableTags,
        variablesByTopic: variablesByTopic,
        loadTopicTotals: loadTopicTotals,
        repository: repository,
        isNew: isNew,
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    return tester.state<_HostState>(find.byType(_Host));
  }

  testWidgets('改第一条内容不会丢掉文件头部的标签与创建时间', (tester) async {
    const created = '2026-11-11T21:04:00.000';
    final segment = DiarySegmentBlock(
      id: 'seg_a',
      title: '国债利率',
      tags: const ['利率', '宏观'],
      created: created,
      body: '原文',
    );

    final host = await openDialog(tester, segment: segment);
    await tester.enterText(find.widgetWithText(TextField, '记录内容…'), '改过的正文');
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();

    final result = host.result!.segment;
    expect(result.body, '改过的正文');
    expect(result.global, isFalse);
    expect(result.tags, ['利率', '宏观']);
    expect(result.created, created);
  });

  testWidgets('旧数据的全局标记与变量定义保存时原样带回，但不再有编辑入口', (tester) async {
    final host = await openDialog(
      tester,
      segment: DiarySegmentBlock(
        id: 'seg_a',
        title: '国债利率',
        global: true,
        variables: '杯数:杯:0',
        body: '原文',
      ),
    );

    // 可见范围与变量定义已迁到主题编辑，碎片弹窗不再暴露定义入口。
    expect(find.text('可见范围'), findsNothing);
    expect(find.text('变量记录'), findsNothing);
    expect(find.text('添加变量'), findsNothing);
    expect(find.widgetWithText(TextField, '变量名'), findsNothing);
    expect(find.widgetWithText(InputChip, '全局'), findsNothing);
    expect(find.widgetWithText(InputChip, '仅当天'), findsNothing);

    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();

    expect(host.result!.segment.isGlobal, isTrue);
    expect(host.result!.segment.variables, '杯数:杯:0');
  });

  testWidgets('保存时原样带回初始标签', (tester) async {
    final host = await openDialog(tester, initialTags: ['模型']);
    expect(find.widgetWithText(InputChip, '模型'), findsOneWidget);

    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();

    expect(host.result, isNotNull);
    expect(host.result!.deleted, isFalse);
    expect(host.result!.tagNames, ['模型']);
  });

  testWidgets('新增标签后保存带回完整列表', (tester) async {
    final host = await openDialog(
      tester,
      initialTags: ['模型'],
      availableTags: [_tag('模型')],
    );

    await tester.tap(find.text('添加标签'));
    await tester.pumpAndSettle();
    final dialogField = find.descendant(
      of: find.byType(AlertDialog).last,
      matching: find.byType(TextField),
    );
    await tester.enterText(dialogField, '国债');
    await tester.tap(find.text('添加'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();

    expect(host.result!.tagNames, ['模型', '国债']);
  });

  testWidgets('标题只读居中，正文是唯一内容输入', (tester) async {
    await openDialog(tester);

    final titleText = tester.widget<Text>(find.text('改DoBuilder'));
    expect(titleText.textAlign, TextAlign.center);
    expect(find.widgetWithText(TextField, '记录内容…'), findsOneWidget);
    expect(find.widgetWithText(TextField, 'Segment 标题'), findsNothing);
    expect(find.widgetWithText(TextButton, '删除'), findsNothing);
    // 不再有内嵌进展的入口。
    expect(find.text('新增进展'), findsNothing);
    expect(find.textContaining('进展记录'), findsNothing);
    // 主题未声明变量时不显示变量记录，也不显示变量定义入口。
    expect(find.text('归属主题'), findsOneWidget);
    expect(find.text('变量记录'), findsNothing);
    expect(find.text('添加变量'), findsNothing);
    expect(find.byType(DiarySegmentStatusButton), findsNothing);
  });

  testWidgets('变量记录按已声明变量写回 deltas', (tester) async {
    final host = await openDialog(
      tester,
      segment: DiarySegmentBlock(id: 'seg_d', title: '咖啡记录', topic: 'tp_1'),
      variablesByTopic: {
        'tp_1': [
          TopicVariable(id: 'vn_1', name: '杯数', unit: '杯', scale: 0),
          TopicVariable(id: 'vn_2', name: '花费', unit: '元', scale: 2),
        ],
      },
    );

    expect(find.text('变量记录'), findsOneWidget);
    await tester.enterText(find.byKey(const ValueKey('delta_vn_1_杯数')), '2');
    await tester.enterText(
      find.byKey(const ValueKey('delta_vn_2_花费')),
      '-35.5',
    );
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();

    expect(host.result, isNotNull);
    expect(host.result!.segment.deltas, '杯数:2,花费:-35.5');
  });

  testWidgets('变量记录支持 −/+ 步进，逐步改的是增量', (tester) async {
    final host = await openDialog(
      tester,
      segment: DiarySegmentBlock(id: 'seg_d', title: '咖啡记录', topic: 'tp_1'),
      variablesByTopic: {
        'tp_1': [
          TopicVariable(id: 'vn_1', name: '杯数', unit: '杯', scale: 0),
          TopicVariable(id: 'vn_2', name: '花费', unit: '元', scale: 2),
        ],
      },
    );

    String valueOf(String key) =>
        tester.widget<TextField>(find.byKey(ValueKey(key))).controller!.text;

    await tester.tap(find.byTooltip('加 1 杯'));
    await tester.pumpAndSettle();
    expect(valueOf('delta_vn_1_杯数'), '1');

    await tester.tap(find.byTooltip('减 1 杯'));
    await tester.pumpAndSettle();
    expect(valueOf('delta_vn_1_杯数'), '0');

    // 小数位 2 的变量按 1.00 步进，不会退化成 0.01。
    await tester.ensureVisible(find.byTooltip('加 1 元'));
    await tester.tap(find.byTooltip('加 1 元'));
    await tester.pumpAndSettle();
    expect(valueOf('delta_vn_2_花费'), '1.00');

    await tester.tap(find.byTooltip('减 1 元'));
    await tester.tap(find.byTooltip('减 1 元'));
    await tester.pumpAndSettle();
    expect(valueOf('delta_vn_2_花费'), '-1.00');

    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(host.result!.segment.deltas, '杯数:0,花费:-1.00');
  });

  testWidgets('变量记录显示当前累计与保存后的预览', (tester) async {
    await openDialog(
      tester,
      segment: DiarySegmentBlock(
        id: 'seg_d',
        title: '咖啡记录',
        topic: 'tp_1',
        deltas: '杯数:2',
      ),
      variablesByTopic: {
        'tp_1': [TopicVariable(id: 'vn_1', name: '杯数', unit: '杯', scale: 0)],
      },
      // 索引里已经包含本条碎片已记的 2 杯：3 杯 = 本条 2 + 其它 1。
      loadTopicTotals: (topicId) async =>
          topicId == 'tp_1' ? {'杯数': 30000} : const {},
    );
    await tester.pumpAndSettle();

    // 输入没变：累计不变。
    expect(find.text('当前累计 3 杯 → 保存后 3 杯'), findsOneWidget);

    await tester.tap(find.byTooltip('加 1 杯'));
    await tester.pumpAndSettle();
    expect(find.text('当前累计 3 杯 → 保存后 4 杯（+1 杯）'), findsOneWidget);

    // 直接键入负数同样即时刷新预览。
    await tester.enterText(find.byKey(const ValueKey('delta_vn_1_杯数')), '-1');
    await tester.pumpAndSettle();
    expect(find.text('当前累计 3 杯 → 保存后 0 杯（-3 杯）'), findsOneWidget);
  });

  testWidgets('拿不到累计时退回只显示本次增量', (tester) async {
    await openDialog(
      tester,
      segment: DiarySegmentBlock(id: 'seg_d', title: '咖啡记录', topic: 'tp_1'),
      variablesByTopic: {
        'tp_1': [TopicVariable(id: 'vn_1', name: '杯数', unit: '杯', scale: 0)],
      },
    );

    await tester.enterText(find.byKey(const ValueKey('delta_vn_1_杯数')), '2');
    await tester.pumpAndSettle();
    expect(find.text('本次 +2 杯'), findsOneWidget);
  });

  testWidgets('小数位超出定义时预览给出错误提示', (tester) async {
    await openDialog(
      tester,
      segment: DiarySegmentBlock(id: 'seg_d', title: '咖啡记录', topic: 'tp_1'),
      variablesByTopic: {
        'tp_1': [TopicVariable(id: 'vn_2', name: '花费', unit: '元', scale: 2)],
      },
    );

    await tester.enterText(
      find.byKey(const ValueKey('delta_vn_2_花费')),
      '1.234',
    );
    await tester.pumpAndSettle();
    expect(find.text('只能填数字，最多 2 位小数'), findsOneWidget);
  });

  testWidgets('旧的全局碎片不显示变量记录入口', (tester) async {
    await openDialog(
      tester,
      segment: DiarySegmentBlock(id: 'seg_t', title: '咖啡记录', global: true),
    );
    expect(find.text('归属主题'), findsOneWidget);
    expect(find.text('变量记录'), findsNothing);
    expect(find.text('添加变量'), findsNothing);
  });

  testWidgets('默认无状态，必须手动设为未完成', (tester) async {
    final host = await openDialog(tester);

    // 默认不显示状态徽标，只给一个"设为未完成"入口。
    expect(find.text('设为未完成'), findsOneWidget);
    expect(find.byType(DiarySegmentStatusButton), findsNothing);

    await tester.tap(find.text('设为未完成'));
    await tester.pumpAndSettle();
    expect(find.text('设为未完成'), findsNothing);
    expect(find.text('未完成'), findsOneWidget);

    // 再点徽标可以清除状态，回到无状态。
    await tester.tap(find.byType(DiarySegmentStatusButton));
    await tester.pumpAndSettle();
    await tester.tap(find.text('清除状态'));
    await tester.pumpAndSettle();
    expect(find.text('设为未完成'), findsOneWidget);

    await tester.tap(find.text('设为未完成'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();

    expect(host.result!.segment.status, DiarySegmentStatus.todo);
  });

  testWidgets('更多操作菜单可以重命名并带回新标题', (tester) async {
    final host = await openDialog(tester);

    await tester.tap(find.byTooltip('更多操作'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('重命名碎片'));
    await tester.pumpAndSettle();

    final renameField = find.descendant(
      of: find.byType(AlertDialog).last,
      matching: find.byType(TextField),
    );
    await tester.enterText(renameField, '新的标题');
    await tester.tap(find.widgetWithText(FilledButton, '确定'));
    await tester.pumpAndSettle();

    expect(find.text('新的标题'), findsOneWidget);
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();

    expect(host.result!.segment.title, '新的标题');
  });

  testWidgets('删除 Segment 返回删除标记', (tester) async {
    final host = await openDialog(tester, initialTags: ['模型']);

    await tester.tap(find.byTooltip('更多操作'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('删除碎片'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, '删除'));
    await tester.pumpAndSettle();

    expect(host.result!.deleted, isTrue);
  });

  testWidgets('更多操作菜单提供取消 Segment，确认后返回还原标记', (tester) async {
    final host = await openDialog(
      tester,
      segment: DiarySegmentMarkdown.newSegment(title: '周报', body: '旧正文'),
      initialTags: ['模型'],
    );
    await tester.enterText(find.widgetWithText(TextField, '记录内容…'), '还原的正文');

    await tester.tap(find.byTooltip('更多操作'));
    await tester.pumpAndSettle();
    expect(find.text('取消碎片'), findsOneWidget);
    await tester.tap(find.text('取消碎片'));
    await tester.pumpAndSettle();
    expect(find.text('取消碎片？'), findsOneWidget);

    await tester.tap(find.widgetWithText(FilledButton, '还原为正文'));
    await tester.pumpAndSettle();

    expect(host.result, isNotNull);
    expect(host.result!.restoreToBody, isTrue);
    expect(host.result!.deleted, isFalse);
    expect(host.result!.segment.body, '还原的正文');
    expect(host.result!.segment.title, '周报');
    expect(host.result!.tagNames, ['模型']);
  });

  testWidgets('取消确认框点返回后仍按普通保存处理', (tester) async {
    final host = await openDialog(tester);

    await tester.tap(find.byTooltip('更多操作'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('取消碎片'));
    await tester.pumpAndSettle();
    // 确认框的取消键与编辑弹窗自身的取消键同名，限定在确认框里点。
    final confirmDialog = find.ancestor(
      of: find.text('取消碎片？'),
      matching: find.byType(AlertDialog),
    );
    await tester.tap(
      find.descendant(
        of: confirmDialog,
        matching: find.widgetWithText(TextButton, '取消'),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();

    expect(host.result!.restoreToBody, isFalse);
    expect(host.result!.deleted, isFalse);
  });

  group('碎片文件与引用', () {
    testWidgets('没有引用时提示文件都放在资料库', (tester) async {
      await openDialog(
        tester,
        segment: DiarySegmentBlock(id: 'seg_x', title: '带附件'),
        repository: _FakeRepository(),
      );
      await tester.pumpAndSettle();

      expect(find.text('文件与引用'), findsOneWidget);
      expect(find.text('暂无'), findsOneWidget);
      expect(find.textContaining('文件都存放在资料库'), findsOneWidget);
    });

    testWidgets('还没落盘的碎片提示先保存再引用', (tester) async {
      await openDialog(
        tester,
        segment: DiarySegmentBlock(id: 'seg_new', title: '新碎片'),
        repository: _FakeRepository(dateKey: null),
      );
      await tester.pumpAndSettle();

      expect(find.text('文件与引用'), findsOneWidget);
      expect(find.textContaining('保存后即可引用文件'), findsOneWidget);
    });
  });

  group('新增模式（主题详情里的「新增进展」）', () {
    testWidgets('不显示重命名/取消/删除，空内容不允许保存', (tester) async {
      await openDialog(
        tester,
        segment: DiarySegmentMarkdown.newSegment(topic: 'tp_1'),
        isNew: true,
      );

      // 还没落盘的碎片没有可重命名/还原/删除的对象，整块菜单不出现。
      expect(find.byTooltip('更多操作'), findsNothing);
      expect(find.text('重命名碎片'), findsNothing);
      expect(find.text('取消碎片'), findsNothing);
      expect(find.text('删除碎片'), findsNothing);
      // 归属主题照常预置并可改。
      expect(find.text('归属主题'), findsOneWidget);

      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();
      expect(find.text('先写点内容再保存'), findsOneWidget);
      // 弹窗没被关掉，还能继续写。
      expect(find.text('保存'), findsOneWidget);
    });

    testWidgets('标题为空时取正文首个非空行，归属主题与变量一起带回', (tester) async {
      final host = await openDialog(
        tester,
        segment: DiarySegmentMarkdown.newSegment(
          topic: 'tp_1',
          topicName: '咖啡记录',
        ),
        isNew: true,
        variablesByTopic: {
          'tp_1': [TopicVariable(id: 'vn_1', name: '杯数', unit: '杯', scale: 0)],
        },
      );

      await tester.enterText(
        find.widgetWithText(TextField, '记录内容…'),
        '\n  下午拿铁\n又一杯',
      );
      await tester.enterText(find.byKey(const ValueKey('delta_vn_1_杯数')), '2');
      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();

      expect(host.result, isNotNull);
      expect(host.result!.deleted, isFalse);
      expect(host.result!.restoreToBody, isFalse);
      expect(host.result!.segment.title, '下午拿铁');
      expect(host.result!.segment.topic, 'tp_1');
      expect(host.result!.segment.deltas, '杯数:2');
    });
  });
}
