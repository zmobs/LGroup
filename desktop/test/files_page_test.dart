import 'dart:io';

import 'package:lgroup/screens/files_page.dart';
import 'package:lgroup_app_kit/data/app_config.dart';
import 'package:lgroup_app_kit/widgets/file_viewer_panel.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory sandbox;
  late Directory root;
  late AppConfig config;

  setUp(() async {
    sandbox = await Directory.systemTemp.createTemp('files_page_test_');
    root = Directory('${sandbox.path}${Platform.pathSeparator}root')
      ..createSync();
    config = AppConfig(
      rootDirectory: Directory('${sandbox.path}${Platform.pathSeparator}config')
        ..createSync(),
    );
  });

  tearDown(() {
    if (sandbox.existsSync()) {
      sandbox.deleteSync(recursive: true);
    }
  });

  /// widget 测试里真实磁盘 IO 必须在 runAsync 中推进，否则 await 不会返回。
  Future<void> settleIo(WidgetTester tester) async {
    for (var i = 0; i < 10; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 30)),
      );
      await tester.pump();
    }
  }

  Future<void> rememberRoot(WidgetTester tester, String path) async {
    await tester.runAsync(() => config.writeFilesPageDirectory(path));
  }

  Future<void> pumpPage(WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: FilesPage(config: config)),
      ),
    );
    await settleIo(tester);
  }

  testWidgets('没有记住目录时展示打开文件夹的空状态', (tester) async {
    await pumpPage(tester);

    expect(find.text('还没有打开文件夹'), findsOneWidget);
    expect(find.widgetWithText(FilledButton, '打开文件夹'), findsWidgets);
  });

  testWidgets('恢复上次目录、文本可编辑并保存回原文件', (tester) async {
    final file = File('${root.path}${Platform.pathSeparator}notes.txt')
      ..writeAsStringSync('hello');
    await rememberRoot(tester, root.path);

    await pumpPage(tester);

    expect(find.text('notes.txt'), findsOneWidget);

    await tester.tap(find.text('notes.txt'));
    await settleIo(tester);
    expect(find.byType(FileViewerPanel), findsOneWidget);
    expect(find.text('hello'), findsOneWidget);

    await tester.enterText(find.byType(TextField).first, 'hello world');
    await tester.pump();
    await tester.tap(find.widgetWithText(FilledButton, '保存'));
    await settleIo(tester);

    expect(file.readAsStringSync(), 'hello world');
  });

  testWidgets('解锁后可浏览数据目录（门禁由个人数据组统一承担）', (tester) async {
    final guarded = Directory('${root.path}${Platform.pathSeparator}vault_data')
      ..createSync();
    File('${guarded.path}${Platform.pathSeparator}secret.txt')
        .writeAsStringSync('secret');
    File('${root.path}${Platform.pathSeparator}public.txt')
        .writeAsStringSync('ok');
    await rememberRoot(tester, root.path);

    await pumpPage(tester);

    expect(find.text('public.txt'), findsOneWidget);
    expect(find.text('vault_data'), findsOneWidget);
  });

  testWidgets('目录树懒加载子目录并展开文件', (tester) async {
    final sub = Directory('${root.path}${Platform.pathSeparator}docs')
      ..createSync();
    File('${sub.path}${Platform.pathSeparator}readme.md')
        .writeAsStringSync('# hi');
    await rememberRoot(tester, root.path);

    await pumpPage(tester);

    expect(find.text('docs'), findsOneWidget);
    expect(find.text('readme.md'), findsNothing);

    await tester.tap(find.text('docs'));
    await settleIo(tester);
    expect(find.text('readme.md'), findsOneWidget);
  });

  testWidgets('支持类型按内置阅读器表格展示，系统打开的格式不出现', (tester) async {
    await pumpPage(tester);

    await tester.tap(find.byTooltip('阅读器与支持类型'));
    await tester.pumpAndSettle();

    expect(find.text('阅读器与支持类型'), findsOneWidget);
    expect(find.text('文本阅读器'), findsOneWidget);
    expect(find.text('图片查看器'), findsOneWidget);
    expect(find.text('音乐播放器'), findsNothing);
    expect(find.widgetWithText(ActionChip, '添加'), findsNWidgets(2));

    expect(find.text('pdf'), findsNothing);
    expect(find.text('mp4'), findsNothing);
    expect(find.text('zip'), findsNothing);
  });

  testWidgets('支持后缀过多时默认折叠，点击后展开全部并可收起', (tester) async {
    await pumpPage(tester);

    await tester.tap(find.byTooltip('阅读器与支持类型'));
    await tester.pumpAndSettle();

    final expandAll = find.textContaining('展开全部');
    expect(expandAll, findsNWidgets(2));
    expect(find.text('bash'), findsOneWidget);
    expect(find.text('toml'), findsNothing);

    final collapsedCount = find.byType(InputChip).evaluate().length;
    await tester.tap(expandAll.first);
    await tester.pumpAndSettle();

    expect(find.text('收起'), findsOneWidget);
    expect(find.text('toml'), findsOneWidget);
    expect(
      find.byType(InputChip).evaluate().length,
      greaterThan(collapsedCount),
    );

    final collapseChip = find.widgetWithText(ActionChip, '收起');
    await tester.ensureVisible(collapseChip);
    await tester.pumpAndSettle();
    await tester.tap(collapseChip);
    await tester.pumpAndSettle();

    expect(find.textContaining('展开全部'), findsNWidgets(2));
    expect(find.text('toml'), findsNothing);
    expect(find.byType(InputChip).evaluate().length, collapsedCount);
  });
}
