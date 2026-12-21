import 'dart:async';

import 'package:dobuilder_app_kit/core/editor_context_menu_registry.dart';
import 'package:dobuilder_app_kit/data/diary_segment_markdown.dart';
import 'package:dobuilder_app_kit/widgets/diary_block_editor.dart';
import 'package:dobuilder_app_kit/widgets/diary_segment_edit_dialog.dart';
import 'package:flutter/gestures.dart' show PointerDeviceKind, kSecondaryButton;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _Host extends StatefulWidget {
  const _Host({super.key, required this.initial, this.menuEntries = const []});

  final String initial;
  final List<DiaryEditorMenuEntry> menuEntries;

  @override
  State<_Host> createState() => _HostState();
}

class _HostState extends State<_Host> {
  late String text = widget.initial;
  final DiaryBlockEditorController controller = DiaryBlockEditorController();
  final GlobalKey<NavigatorState> navigatorKey = GlobalKey<NavigatorState>();
  DiarySegmentBlock? openedSegment;
  DiarySegmentBlock? cancelledSegment;
  final List<String> menuCalls = [];

  void setExternalText(String value) {
    setState(() => text = value);
  }

  // 与 diary_page 相同：取消 Segment 时把文字还原进正文。
  Future<void> cancelSegment(DiarySegmentBlock segment) async {
    final restored = DiarySegmentMarkdown.unwrapSegment(text, segment);
    if (restored == null) {
      return;
    }
    cancelledSegment = segment;
    setState(() => text = restored);
  }

  // 与 diary_page 相同的处理方式：弹窗结果按 id 替换或删除对应块。
  Future<void> openSegment(DiarySegmentBlock segment) async {
    setState(() => openedSegment = segment);
    final result = await showDialog<DiarySegmentEditResult>(
      context: navigatorKey.currentContext!,
      builder: (_) => DiarySegmentEditDialog(segment: segment),
    );
    if (result == null) {
      return;
    }
    if (result.restoreToBody) {
      await cancelSegment(result.segment);
      return;
    }
    final blocks = DiarySegmentMarkdown.splitBlocks(text);
    var changed = false;
    final next = <DiaryBlock>[];
    for (final block in blocks) {
      if (block is DiarySegmentBlock && block.id == result.segment.id) {
        changed = true;
        if (!result.deleted) {
          next.add(result.segment);
        }
        continue;
      }
      next.add(block);
    }
    if (!changed) {
      return;
    }
    setState(() => text = DiarySegmentMarkdown.joinBlocks(next));
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      navigatorKey: navigatorKey,
      home: Scaffold(
        body: Column(
          children: [
            Expanded(
              child: DiaryBlockEditor(
                controller: controller,
                initialText: text,
                onChanged: (value) => setState(() => text = value),
                onOpenSegment: (segment) => unawaited(openSegment(segment)),
                onCancelSegment: (segment) => unawaited(cancelSegment(segment)),
                contextMenuItems: [
                  for (final entry in widget.menuEntries)
                    DiaryEditorMenuEntry(
                      label: entry.label,
                      visibility: entry.visibility,
                      onPressed: (selected) =>
                          menuCalls.add('${entry.label}:$selected'),
                    ),
                ],
                style: const TextStyle(fontSize: 14),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

void main() {
  testWidgets('applies external text updates', (tester) async {
    final key = GlobalKey<_HostState>();

    await tester.pumpWidget(_Host(key: key, initial: 'hello'));
    await tester.pumpAndSettle();
    expect(find.text('hello'), findsOneWidget);

    key.currentState!.setExternalText('new content');
    await tester.pumpAndSettle();

    expect(find.text('new content'), findsOneWidget);
    expect(find.text('hello'), findsNothing);
  });

  testWidgets('segment renders as a read-only title row and reports taps', (
    tester,
  ) async {
    const initial =
        '<!-- segment:start id="seg1" title="周报" status="doing" -->\n'
        '正文内容\n'
        '<!-- segment:log id="log1" time="2026-11-10T09:30:00.000" -->\n'
        '进展一\n'
        '<!-- segment:end -->';
    final key = GlobalKey<_HostState>();

    await tester.pumpWidget(_Host(key: key, initial: initial));
    await tester.pumpAndSettle();

    // 标题行可见，segment 正文不直接出现在编辑区。
    expect(find.text('周报'), findsOneWidget);
    expect(find.text('正文内容'), findsNothing);
    // 进展已不再内嵌在 Segment 里，标题行只保留状态。
    expect(find.text('进行中'), findsOneWidget);

    await tester.tap(find.text('周报'));
    await tester.pumpAndSettle();

    expect(key.currentState!.openedSegment?.id, 'seg1');
    expect(find.byType(DiarySegmentEditDialog), findsOneWidget);
  });

  testWidgets('dialog save rewrites the segment and delete removes it', (
    tester,
  ) async {
    const initial =
        '<!-- segment:start id="seg1" title="周报" status="todo" -->\n'
        '<!-- segment:end -->\n'
        '尾部文本';
    final key = GlobalKey<_HostState>();

    await tester.pumpWidget(_Host(key: key, initial: initial));
    await tester.pumpAndSettle();

    await tester.tap(find.text('周报'));
    await tester.pumpAndSettle();

    // 标题只读，这里只改状态并补正文。
    expect(find.widgetWithText(TextField, 'Segment 标题'), findsNothing);
    await tester.enterText(find.widgetWithText(TextField, '记录内容…'), '弹窗里的正文');
    final dialogFinder = find.byType(DiarySegmentEditDialog);
    await tester.tap(
      find.descendant(of: dialogFinder, matching: find.text('未完成')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('已完成').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();

    var blocks = DiarySegmentMarkdown.splitBlocks(key.currentState!.text);
    final segment = blocks.whereType<DiarySegmentBlock>().single;
    expect(segment.title, '周报');
    expect(segment.status, DiarySegmentStatus.done);
    expect(segment.body, '弹窗里的正文');
    expect((blocks.last as DiaryTextBlock).text, '尾部文本');

    // 删除：从更多操作菜单进入。
    await tester.tap(find.text('周报'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('更多操作'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('删除碎片'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, '删除'));
    await tester.pumpAndSettle();

    blocks = DiarySegmentMarkdown.splitBlocks(key.currentState!.text);
    expect(blocks.whereType<DiarySegmentBlock>(), isEmpty);
    expect((blocks.last as DiaryTextBlock).text, '尾部文本');
  });

  testWidgets('inserts a JSON block at the cursor and emits a jsonc fence', (
    tester,
  ) async {
    final key = GlobalKey<_HostState>();
    await tester.pumpWidget(_Host(key: key, initial: 'hello world'));
    await tester.pumpAndSettle();

    await tester.tap(find.byType(TextField).first);
    await tester.pump();
    final active = key.currentState!.controller.activeController!;
    active.selection = const TextSelection.collapsed(offset: 5);
    await tester.pump();

    final created = key.currentState!.controller.insertJsonBlock();
    expect(created, isNotNull);
    await tester.pumpAndSettle();

    final blocks = DiarySegmentMarkdown.splitBlocks(key.currentState!.text);
    expect(blocks.length, 3);
    expect((blocks[0] as DiaryTextBlock).text, 'hello');
    expect(blocks[1], isA<DiaryJsonBlock>());
    expect((blocks[2] as DiaryTextBlock).text, ' world');
    expect(key.currentState!.text, contains('```jsonc'));
    expect(find.text('JSON'), findsOneWidget);
  });

  testWidgets('selected text becomes the initial code of a new JSON block', (
    tester,
  ) async {
    final key = GlobalKey<_HostState>();
    await tester.pumpWidget(_Host(key: key, initial: '{"a": 1} tail'));
    await tester.pumpAndSettle();

    await tester.tap(find.byType(TextField).first);
    await tester.pump();
    final active = key.currentState!.controller.activeController!;
    active.selection = const TextSelection(baseOffset: 0, extentOffset: 8);
    await tester.pump();

    final created = key.currentState!.controller.insertJsonBlock();
    expect(created, isNotNull);
    expect(created!.code, '{"a": 1}');
    await tester.pumpAndSettle();

    final blocks = DiarySegmentMarkdown.splitBlocks(key.currentState!.text);
    expect((blocks.first as DiaryJsonBlock).code, '{"a": 1}');
    expect((blocks.last as DiaryTextBlock).text, ' tail');
  });

  testWidgets('JSON block collapses and expands as a whole', (tester) async {
    const initial = '```jsonc\n{"a": 1}\n```';
    final key = GlobalKey<_HostState>();
    await tester.pumpWidget(_Host(key: key, initial: initial));
    await tester.pumpAndSettle();

    // 展开状态：代码可见，校验通过。
    expect(find.text('{"a": 1}'), findsOneWidget);
    expect(find.textContaining('校验通过'), findsOneWidget);

    // 折叠后只剩摘要行，内容不丢失。
    await tester.tap(find.text('JSON'));
    await tester.pumpAndSettle();
    expect(find.text('{"a": 1}'), findsNothing);
    expect(find.textContaining('1 行'), findsOneWidget);
    expect(key.currentState!.text, initial);

    await tester.tap(find.text('JSON'));
    await tester.pumpAndSettle();
    expect(find.text('{"a": 1}'), findsOneWidget);
  });

  testWidgets('JSON block validates input after the debounce', (tester) async {
    const initial = '```jsonc\n{"a": 1}\n```';
    final key = GlobalKey<_HostState>();
    await tester.pumpWidget(_Host(key: key, initial: initial));
    await tester.pumpAndSettle();

    await tester.enterText(
      find.widgetWithText(TextField, '{"a": 1}'),
      '{\n  "a": x\n}',
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pump();

    expect(find.textContaining('第 2 行：'), findsOneWidget);
    expect(find.textContaining('第 2 行有误'), findsOneWidget);
    expect(key.currentState!.text, contains('"a": x'));

    // 改回合法内容后错误消失。
    await tester.enterText(find.byType(TextField).first, '{"a": 2}');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pump();
    expect(find.textContaining('第 2 行'), findsNothing);
    expect(find.textContaining('校验通过'), findsOneWidget);
  });

  testWidgets('deleting a non-empty JSON block asks for confirmation', (
    tester,
  ) async {
    const initial = '前文\n```jsonc\n{"a": 1}\n```\n后文';
    final key = GlobalKey<_HostState>();
    await tester.pumpWidget(_Host(key: key, initial: initial));
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('删除 JSON 块'));
    await tester.pumpAndSettle();
    expect(find.text('块内内容将一并删除，确定删除？'), findsOneWidget);

    await tester.tap(find.widgetWithText(FilledButton, '删除'));
    await tester.pumpAndSettle();

    expect(key.currentState!.text, isNot(contains('```jsonc')));
    final blocks = DiarySegmentMarkdown.splitBlocks(key.currentState!.text);
    expect(blocks.whereType<DiaryJsonBlock>(), isEmpty);
    expect(find.text('JSON'), findsNothing);
  });

  testWidgets('JSON 卡片右键菜单可一键格式化并写回正文', (tester) async {
    const initial = '```jsonc\n{"a":1,"b":[1,2]}\n```';
    final key = GlobalKey<_HostState>();
    await tester.pumpWidget(_Host(key: key, initial: initial));
    await tester.pumpAndSettle();

    await tester.tap(
      find.text('JSON'),
      buttons: kSecondaryButton,
      kind: PointerDeviceKind.mouse,
    );
    await tester.pumpAndSettle();
    expect(find.text('格式化 JSON'), findsOneWidget);

    await tester.tap(find.text('格式化 JSON'));
    await tester.pumpAndSettle();

    final blocks = DiarySegmentMarkdown.splitBlocks(key.currentState!.text);
    final json = blocks.whereType<DiaryJsonBlock>().single;
    expect(json.code, '{\n  "a": 1,\n  "b": [\n    1,\n    2\n  ]\n}');
  });

  testWidgets('JSON 代码区右键工具栏也有格式化入口', (tester) async {
    const initial = '```jsonc\n{"a":1}\n```';
    final key = GlobalKey<_HostState>();
    await tester.pumpWidget(_Host(key: key, initial: initial));
    await tester.pumpAndSettle();

    // 与文本块的菜单测试一样：直接取 JSON 代码块的 contextMenuBuilder 检查条目。
    final fieldFinder = find.widgetWithText(TextField, '{"a":1}');
    final field = tester.widget<TextField>(fieldFinder);
    final editable = tester.state<EditableTextState>(
      find.descendant(of: fieldFinder, matching: find.byType(EditableText)),
    );
    final menu = field.contextMenuBuilder!(
      tester.element(fieldFinder),
      editable,
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: Center(child: menu)),
      ),
    );
    await tester.pumpAndSettle();

    final overflowButton = find.byIcon(Icons.more_vert);
    if (overflowButton.evaluate().isNotEmpty) {
      await tester.tap(overflowButton);
      await tester.pumpAndSettle();
    }
    expect(find.text('格式化 JSON'), findsOneWidget);
  });

  testWidgets('有选区的菜单：显示选区项，隐藏插入项', (tester) async {
    final key = GlobalKey<_HostState>();
    await tester.pumpWidget(
      _Host(
        key: key,
        initial: 'hello world',
        menuEntries: [
          const DiaryEditorMenuEntry(
            label: '选区项',
            visibility: EditorContextMenuVisibility.selectionOnly,
            onPressed: _noopMenu,
          ),
          const DiaryEditorMenuEntry(
            label: '无选区项',
            visibility: EditorContextMenuVisibility.noSelectionOnly,
            onPressed: _noopMenu,
          ),
          const DiaryEditorMenuEntry(
            label: '通用项',
            visibility: EditorContextMenuVisibility.always,
            onPressed: _noopMenu,
          ),
        ],
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byType(TextField).first);
    await tester.pump();
    final active = key.currentState!.controller.activeController!;
    active.selection = const TextSelection(baseOffset: 0, extentOffset: 5);
    await tester.pump();

    final editable = tester.state<EditableTextState>(
      find.byType(EditableText).first,
    );
    expect(editable.showToolbar(), isTrue);
    await tester.pumpAndSettle();

    final overflowButton = find.byIcon(Icons.more_vert);
    if (overflowButton.evaluate().isNotEmpty) {
      await tester.tap(overflowButton);
      await tester.pumpAndSettle();
    }

    expect(find.text('转化为碎片'), findsNothing);
    expect(find.text('插入 JSON 块'), findsNothing);
    expect(find.text('选区项'), findsOneWidget);
    expect(find.text('无选区项'), findsNothing);
    expect(find.text('通用项'), findsOneWidget);

    // 触发后选中的文字作为参数传给菜单回调。
    expect(key.currentState!.menuCalls, isEmpty);
    await tester.tap(find.text('选区项'));
    await tester.pumpAndSettle();
    expect(key.currentState!.menuCalls, ['选区项:hello']);
  });

  testWidgets('无选区的菜单：显示插入项与无选区项，隐藏选区项', (tester) async {
    final key = GlobalKey<_HostState>();
    await tester.pumpWidget(
      _Host(
        key: key,
        initial: 'hello world',
        menuEntries: [
          const DiaryEditorMenuEntry(
            label: '选区项',
            visibility: EditorContextMenuVisibility.selectionOnly,
            onPressed: _noopMenu,
          ),
          const DiaryEditorMenuEntry(
            label: '无选区项',
            visibility: EditorContextMenuVisibility.noSelectionOnly,
            onPressed: _noopMenu,
          ),
        ],
      ),
    );
    await tester.pumpAndSettle();

    // 记住宿主状态：下面 pumpWidget 会替换整棵树，GlobalKey 会失效。
    final hostState = key.currentState!;
    await tester.tap(find.byType(TextField).first);
    await tester.pump();
    final active = hostState.controller.activeController!;
    active.selection = const TextSelection.collapsed(offset: 5);
    await tester.pump();

    // 光标折叠时 showToolbar 不会弹出，直接用 TextField 的
    // contextMenuBuilder 构建菜单内容来检查条目（右键/长按即走这条路径）。
    final field = tester.widget<TextField>(find.byType(TextField).first);
    final editable = tester.state<EditableTextState>(
      find.byType(EditableText).first,
    );
    final menu = field.contextMenuBuilder!(
      tester.element(find.byType(TextField).first),
      editable,
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: Center(child: menu)),
      ),
    );
    await tester.pumpAndSettle();

    // 与其他菜单一样，放不下的条目会收进「更多」溢出菜单，先展开。
    final overflowButton = find.byIcon(Icons.more_vert);
    if (overflowButton.evaluate().isNotEmpty) {
      await tester.tap(overflowButton);
      await tester.pumpAndSettle();
    }

    expect(find.text('转化为碎片'), findsNothing);
    expect(find.text('插入 JSON 块'), findsOneWidget);
    expect(find.text('选区项'), findsNothing);
    expect(find.text('无选区项'), findsOneWidget);

    // 无选区时回调收到空字符串。
    expect(hostState.menuCalls, isEmpty);
    await tester.tap(find.text('无选区项'));
    await tester.pumpAndSettle();
    expect(hostState.menuCalls, ['无选区项:']);
  });

  testWidgets('弹窗里的「取消 Segment」把标题正文进展还原成正文', (tester) async {
    const initial =
        '前文\n'
        '<!-- segment:start id="seg1" title="周报" status="doing" -->\n'
        '正文内容\n'
        '<!-- segment:log id="log1" time="2026-11-10T09:30:00.000" -->\n'
        '进展一\n'
        '<!-- segment:end -->\n'
        '后文';
    final key = GlobalKey<_HostState>();
    await tester.pumpWidget(_Host(key: key, initial: initial));
    await tester.pumpAndSettle();

    await tester.tap(find.text('周报'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('更多操作'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('取消碎片'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, '还原为正文'));
    await tester.pumpAndSettle();

    final text = key.currentState!.text;
    expect(text, isNot(contains('segment:start')));
    expect(text, isNot(contains('status="doing"')));
    expect(text, contains('周报'));
    expect(text, contains('正文内容'));
    expect(text, contains('进展一'));
    expect(text, contains('前文'));
    expect(text, contains('后文'));
    expect(key.currentState!.cancelledSegment?.id, 'seg1');
  });

  testWidgets('右键 Segment 卡片可以直接取消并还原文字', (tester) async {
    const initial =
        '<!-- segment:start id="seg1" title="周报" -->\n'
        '正文内容\n'
        '<!-- segment:end -->\n'
        '尾部文本';
    final key = GlobalKey<_HostState>();
    await tester.pumpWidget(_Host(key: key, initial: initial));
    await tester.pumpAndSettle();

    await tester.tap(
      find.text('周报'),
      buttons: kSecondaryButton,
      kind: PointerDeviceKind.mouse,
    );
    await tester.pumpAndSettle();
    expect(find.text('取消碎片'), findsOneWidget);

    await tester.tap(find.text('取消碎片'));
    await tester.pumpAndSettle();

    expect(key.currentState!.cancelledSegment?.id, 'seg1');
    final text = key.currentState!.text;
    expect(text, isNot(contains('segment:start')));
    expect(text, contains('周报\n正文内容'));
    expect(text, contains('尾部文本'));
  });
}

void _noopMenu(String selectedText) {}
