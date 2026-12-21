import 'dart:io';

import 'package:dobuilder_app_kit/data/diary_meta_database.dart';
import 'package:dobuilder_app_kit/data/diary_page_index_repository.dart';
import 'package:dobuilder_app_kit/data/diary_tag_repository.dart';
import 'package:dobuilder_app_kit/data/diary_tag_search.dart';
import 'package:do_builder/screens/diary_tag_dialogs.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  late Directory directory;
  late DiaryMetaDatabase metaDb;
  late DiaryTagRepository tags;
  late DiaryTagSearchService search;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfiNoIsolate;
  });

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('do_builder_tag_ui_');
    metaDb = DiaryMetaDatabase(directory);
    tags = DiaryTagRepository(metaDb);
    search = DiaryTagSearchService(pageIndex: DiaryPageIndexRepository(metaDb));
  });

  tearDown(() async {
    await metaDb.close();
    if (await directory.exists()) {
      await directory.delete(recursive: true);
    }
  });

  Future<void> pumpDialog(
    WidgetTester tester, {
    Size size = const Size(1400, 1000),
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: TagWorkspaceDialog(
            tagRepository: tags,
            searchService: search,
            onOpenDate: (_) {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('标签工作区列出标签并可按关键词过滤', (tester) async {
    await tester.runAsync(() async {
      await tags.ensureTag('模型');
      await tags.ensureTag('利率');
    });

    await pumpDialog(tester);
    expect(find.text('共 2 个标签'), findsOneWidget);
    expect(find.text('模型'), findsOneWidget);
    expect(find.text('利率'), findsOneWidget);

    await tester.enterText(find.byType(TextField).first, '利');
    await tester.pumpAndSettle();
    expect(find.text('模型'), findsNothing);
    expect(find.text('利率'), findsOneWidget);

    await tester.enterText(find.byType(TextField).first, '不存在');
    await tester.pumpAndSettle();
    expect(find.text('没有匹配的标签'), findsOneWidget);
  });

  testWidgets('小窗口下标签工作区不溢出', (tester) async {
    await tester.runAsync(() async {
      await tags.ensureTag('模型');
      await tags.ensureTag('利率');
    });

    await pumpDialog(tester, size: const Size(820, 620));
    expect(find.text('模型'), findsOneWidget);
    await tester.tap(find.text('模型'));
    await tester.pumpAndSettle();
    expect(find.text('这个标签还没有关联记录'), findsOneWidget);
  });

  testWidgets('标签可以改名并改色', (tester) async {
    await tester.runAsync(() async {
      await tags.ensureTag('模型', colorArgb: 0xFF2196F3);
    });

    await pumpDialog(tester);
    await tester.tap(find.byTooltip('编辑标签'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, '大模型');
    await tester.tap(find.widgetWithText(FilledButton, '保存'));
    await tester.pumpAndSettle();

    expect(find.text('大模型'), findsOneWidget);
    final renamed = await tester.runAsync(() => tags.getTagByName('大模型'));
    expect(renamed, isNotNull);
  });

  testWidgets('可以新建一个目录标签', (tester) async {
    await tester.runAsync(() => tags.listTags());
    await pumpDialog(tester);
    expect(find.text('暂无标签'), findsOneWidget);

    await tester.tap(find.byTooltip('新建标签'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, '灵感');
    await tester.tap(find.widgetWithText(FilledButton, '创建'));
    await tester.pumpAndSettle();

    expect(find.text('灵感'), findsWidgets);
    final created = await tester.runAsync(() => tags.getTagByName('灵感'));
    expect(created, isNotNull);
  });

  testWidgets('删除标签会移除目录', (tester) async {
    await tester.runAsync(() async {
      await tags.ensureTag('模型');
    });

    await pumpDialog(tester);
    await tester.tap(find.byTooltip('删除标签'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, '删除'));
    await tester.pumpAndSettle();

    expect(find.text('暂无标签'), findsOneWidget);
    expect(await tester.runAsync(() => tags.listTags()), isEmpty);
  });
}
