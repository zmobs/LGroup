import 'package:dobuilder_app_kit/models/diary_tag_catalog.dart';
import 'package:dobuilder_app_kit/widgets/diary_tag_editor.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

DiaryTagCatalogItem _tag(String name, Color color) => DiaryTagCatalogItem(
  id: 'tag_$name',
  name: name,
  color: color,
  createdAt: DateTime(2026),
  updatedAt: DateTime(2026),
);

class _Host extends StatefulWidget {
  const _Host({required this.initialTags, this.availableTags = const []});

  final List<String> initialTags;
  final List<DiaryTagCatalogItem> availableTags;

  @override
  State<_Host> createState() => _HostState();
}

class _HostState extends State<_Host> {
  late List<String> tags = [...widget.initialTags];
  final List<List<String>> changes = [];

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      home: Scaffold(
        body: DiaryTagEditor(
          tags: tags,
          availableTags: widget.availableTags,
          onChanged: (next) {
            changes.add(next);
            setState(() => tags = next);
          },
        ),
      ),
    );
  }
}

void main() {
  Future<_HostState> pumpHost(
    WidgetTester tester, {
    List<String> initialTags = const [],
    List<DiaryTagCatalogItem> availableTags = const [],
  }) async {
    await tester.pumpWidget(
      _Host(initialTags: initialTags, availableTags: availableTags),
    );
    await tester.pumpAndSettle();
    return tester.state<_HostState>(find.byType(_Host));
  }

  testWidgets('当前标签渲染成可删除 chip，并带添加入口', (tester) async {
    await pumpHost(tester, initialTags: ['国债', '模型']);
    expect(find.byType(InputChip), findsNWidgets(2));
    expect(find.text('添加标签'), findsOneWidget);
  });

  testWidgets('多个标签并排时留出内边距与间距', (tester) async {
    await pumpHost(tester, initialTags: ['国债', '模型']);

    final chip = tester.widget<InputChip>(find.widgetWithText(InputChip, '国债'));
    // chip 内部要留白，不能用紧凑密度把文字挤在一起。
    expect(chip.padding, isNotNull);
    expect(chip.labelPadding, isNotNull);
    expect(chip.visualDensity, isNull);

    final wrap = tester.widget<Wrap>(
      find.descendant(
        of: find.byType(DiaryTagEditor),
        matching: find.byType(Wrap),
      ),
    );
    expect(wrap.spacing, greaterThanOrEqualTo(10));
    expect(wrap.runSpacing, greaterThanOrEqualTo(10));
  });

  testWidgets('输入新标签名后追加到列表', (tester) async {
    final host = await pumpHost(tester, initialTags: ['国债']);
    await tester.tap(find.text('添加标签'));
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextField), '模型');
    await tester.tap(find.text('添加'));
    await tester.pumpAndSettle();

    expect(host.tags, ['国债', '模型']);
    expect(host.changes, [
      ['国债', '模型'],
    ]);
  });

  testWidgets('点选已有标签直接追加', (tester) async {
    final host = await pumpHost(
      tester,
      availableTags: [_tag('模型', Colors.blue)],
    );
    await tester.tap(find.text('添加标签'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('模型'));
    await tester.pumpAndSettle();

    expect(host.tags, ['模型']);
  });

  testWidgets('删除 chip 从列表移除该标签', (tester) async {
    final host = await pumpHost(tester, initialTags: ['国债', '模型']);
    final deleteIcon = find.descendant(
      of: find.widgetWithText(InputChip, '国债'),
      matching: find.byIcon(Icons.close_rounded),
    );
    await tester.tap(deleteIcon);
    await tester.pumpAndSettle();

    expect(host.tags, ['模型']);
  });

  testWidgets('重复标签（忽略大小写）不会再次追加', (tester) async {
    final host = await pumpHost(tester, initialTags: ['模型']);
    await tester.tap(find.text('添加标签'));
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextField), '模型');
    await tester.tap(find.text('添加'));
    await tester.pumpAndSettle();

    expect(host.tags, ['模型']);
    expect(host.changes, isEmpty);
  });

  testWidgets('取消添加弹窗不改动列表', (tester) async {
    final host = await pumpHost(tester, initialTags: ['国债']);
    await tester.tap(find.text('添加标签'));
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextField), '模型');
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();

    expect(host.tags, ['国债']);
    expect(host.changes, isEmpty);
  });
}
