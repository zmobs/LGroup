import 'package:lgroup_app_kit/data/diary_repository.dart';
import 'package:lgroup_app_kit/data/diary_segment_markdown.dart';
import 'package:lgroup_app_kit/models/diary_tag_catalog.dart';
import 'package:lgroup_app_kit/widgets/diary_segment_edit_dialog.dart';
import 'package:lgroup_app_kit/widgets/diary_segment_status_button.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _Host extends StatefulWidget {
  const _Host({
    required this.segment,
    this.initialTags = const [],
    this.availableTags = const [],
    this.repository,
    this.isNew = false,
  });

  final DiarySegmentBlock segment;
  final List<String> initialTags;
  final List<DiaryTagCatalogItem> availableTags;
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
    bool isNew = false,
  }) async {
    final target = segment ?? DiarySegmentMarkdown.newSegment(title: '改LGroup');
    await tester.pumpWidget(
      _Host(
        segment: target,
        initialTags: initialTags,
        availableTags: availableTags,
        repository: repository,
        isNew: isNew,
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    return tester.state<_HostState>(find.byType(_Host));
  }

  testWidgets('改正文不会丢掉文件头部的标签与旧字段', (tester) async {
    const created = '2026-11-11T21:04:00.000';
    final segment = DiarySegmentBlock(
      id: 'seg_a',
      title: '国债利率',
      tags: const ['利率', '宏观'],
      created: created,
      body: '原文',
      topic: 'tp_old',
      deltas: '变化:3',
    );

    final host = await openDialog(tester, segment: segment);
    await tester.enterText(find.widgetWithText(TextField, '记录内容…'), '改过的正文');
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();

    final result = host.result!.segment;
    expect(result.body, '改过的正文');
    expect(result.tags, ['利率', '宏观']);
    expect(result.created, created);
    expect(result.topic, 'tp_old');
    expect(result.deltas, '变化:3');
    // 变量记录已迁到独立的日记变量功能，碎片弹窗不再提供入口。
    expect(find.text('变量记录'), findsNothing);
    expect(find.text('归属主题'), findsNothing);
  });

  testWidgets('新增标签后保存带回完整列表', (tester) async {
    final host = await openDialog(
      tester,
      initialTags: const ['模型'],
      availableTags: [
        DiaryTagCatalogItem(
          id: 'tag_1',
          name: '生活',
          color: Colors.blue,
          createdAt: DateTime(2026),
          updatedAt: DateTime(2026),
        ),
      ],
    );
    await tester.tap(find.text('添加标签'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('生活'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(host.result!.tagNames, ['模型', '生活']);
  });

  testWidgets('默认无状态，必须手动设为未完成', (tester) async {
    final host = await openDialog(tester);
    expect(find.text('设为未完成'), findsOneWidget);
    expect(find.byType(DiarySegmentStatusButton), findsNothing);

    await tester.tap(find.text('设为未完成'));
    await tester.pumpAndSettle();
    expect(find.text('未完成'), findsOneWidget);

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

  testWidgets('取消 Segment 确认后返回还原标记', (tester) async {
    final host = await openDialog(
      tester,
      segment: DiarySegmentMarkdown.newSegment(title: '周报', body: '旧正文'),
      initialTags: ['模型'],
    );
    await tester.enterText(find.widgetWithText(TextField, '记录内容…'), '还原的正文');
    await tester.tap(find.byTooltip('更多操作'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('取消碎片'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, '还原为正文'));
    await tester.pumpAndSettle();
    expect(host.result!.restoreToBody, isTrue);
    expect(host.result!.segment.body, '还原的正文');
    expect(host.result!.tagNames, ['模型']);
  });

  testWidgets('新增模式空内容不允许保存', (tester) async {
    await openDialog(
      tester,
      segment: DiarySegmentBlock(id: 'seg_new'),
      repository: null,
      isNew: true,
    );
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(find.text('先写点内容再保存'), findsOneWidget);
    // 没有 Navigator 返回，弹窗仍在。
    expect(find.byType(DiarySegmentEditDialog), findsOneWidget);
  });
}
