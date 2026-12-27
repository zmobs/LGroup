import 'dart:io';

import 'package:lgroup_app_kit/core/theme.dart';
import 'package:lgroup_app_kit/models/library_bucket.dart';
import 'package:lgroup_app_kit/models/library_drag_payload.dart';
import 'package:lgroup/screens/library_page.dart';
import 'package:lgroup_app_kit/services/library_service.dart';
import 'package:lgroup_app_kit/widgets/library_file_list.dart';
import 'package:lgroup_app_kit/widgets/library_folder_rail.dart';
import 'package:lgroup_app_kit/widgets/library_grid.dart';
import 'package:lgroup_app_kit/widgets/pane_viewport.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'support/temp_dir.dart';

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 40; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump();
  }
}

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfiNoIsolate;
  });

  late Directory dataDir;

  setUp(() async {
    dataDir = await Directory.systemTemp.createTemp('do_builder_pages_');
  });

  tearDown(() async {
    await LibraryService.sharedFor(dataDir).close();
    await deleteTempDirectory(dataDir);
  });

  Future<void> pumpPage(
    WidgetTester tester, {
    ValueChanged<String>? onOpenTextFile,
    Future<String> Function()? readViewMode,
    Future<void> Function(String mode)? writeViewMode,
    double width = 1500,
  }) async {
    tester.view.physicalSize = Size(width, 950);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: Scaffold(
          body: PaneViewport(
            child: LibraryPage(
              dataDirectory: dataDir,
              onOpenTextFile: onOpenTextFile,
              readLibraryViewMode: readViewMode,
              writeLibraryViewMode: writeViewMode,
            ),
          ),
        ),
      ),
    );
    await _settle(tester);
  }

  testWidgets('四个分类桶按后缀分流，页签显示计数', (tester) async {
    await tester.runAsync(() async {
      final image = File(p.join(dataDir.path, 'photo.jpg'));
      await image.writeAsBytes([1, 2, 3, 4]);
      final doc = File(p.join(dataDir.path, 'note.md'));
      await doc.writeAsString('hello');
      final pdf = File(p.join(dataDir.path, 'spec.pdf'));
      await pdf.writeAsBytes([5, 6]);
      final zip = File(p.join(dataDir.path, 'pack.zip'));
      await zip.writeAsBytes([7]);
      final service = LibraryService.sharedFor(dataDir);
      await service.importPaths([image.path, doc.path, pdf.path, zip.path]);
    });

    await pumpPage(tester);

    expect(find.text('混合 4'), findsOneWidget);
    expect(find.text('相册 1'), findsOneWidget);
    expect(find.text('视频库 0'), findsOneWidget);
    expect(find.text('文档库 2'), findsOneWidget);
    expect(find.text('其他附件 1'), findsOneWidget);
    // 默认落在混合：四种类型都能看到，且每行带类型徽标。
    expect(find.text('photo.jpg'), findsOneWidget);
    expect(find.text('note.md'), findsOneWidget);
    expect(find.text('spec.pdf'), findsOneWidget);
    expect(find.text('相册'), findsWidgets); // 类型徽标

    await tester.tap(find.text('文档库 2'));
    await _settle(tester);

    expect(find.text('note.md'), findsOneWidget);
    expect(find.text('spec.pdf'), findsOneWidget);
    expect(find.text('photo.jpg'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('资料库里的 PEM 条目交给工作区文本编辑器打开', (tester) async {
    late String storedPath;
    await tester.runAsync(() async {
      final pem = File(p.join(dataDir.path, 'server.pem'));
      await pem.writeAsString(
        '-----BEGIN PRIVATE KEY-----\nZGVtbw==\n'
        '-----END PRIVATE KEY-----\n',
      );
      final service = LibraryService.sharedFor(dataDir);
      final result = await service.importPaths([pem.path]);
      storedPath = service.absolutePathOf(result.items.single);
    });

    final opened = <String>[];
    await pumpPage(tester, onOpenTextFile: opened.add);
    await tester.tap(find.text('其他附件 1'));
    await _settle(tester);
    await tester.tap(find.text('server.pem'));
    await _settle(tester);

    // 不再落到系统默认程序：文本类条目统一由工作区编辑器打开。
    expect(opened, [storedPath]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('日记引用视图跨桶并按最近引用日期汇总', (tester) async {
    late String itemId;
    await tester.runAsync(() async {
      final pdf = File(p.join(dataDir.path, 'spec.pdf'));
      await pdf.writeAsBytes([1, 2, 3]);
      final service = LibraryService.sharedFor(dataDir);
      final result = await service.importPaths([pdf.path]);
      itemId = result.items.single.id;
      final day = Directory(p.join(dataDir.path, 'diary', '2026-12-09'))
        ..createSync(recursive: true);
      await File(p.join(day.path, '2026-12-09.md'))
          .writeAsString('[方案](library://item/$itemId)');
    });

    await pumpPage(tester);

    await tester.tap(find.text('日记引用'));
    await _settle(tester);

    expect(find.text('spec.pdf'), findsOneWidget);
    expect(find.text('2026 年 12 月 9 日'), findsOneWidget);
    expect(find.text('只读'), findsOneWidget);
    expect(find.byTooltip('删除'), findsNothing);
    expect(find.text('文件类型规则'), findsNothing);

    // 日记引用与类型做叉积：切到相册后，被引用的是 pdf，应从这个视图消失，
    // 但仍停留在日记引用视图（副标题带类型）。
    await tester.tap(find.text('相册 0'));
    await _settle(tester);
    expect(find.text('spec.pdf'), findsNothing);
    expect(find.textContaining('日记引用 · 相册'), findsOneWidget);

    await tester.tap(find.text('混合 1'));
    await _settle(tester);
    expect(find.text('spec.pdf'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('默认文件夹与自定义文件夹互斥，全部视图跨文件夹', (tester) async {
    await tester.runAsync(() async {
      final loose = File(p.join(dataDir.path, 'loose.md'));
      await loose.writeAsString('loose');
      final filed = File(p.join(dataDir.path, 'filed.md'));
      await filed.writeAsString('filed');
      final service = LibraryService.sharedFor(dataDir);
      final result = await service.importPaths([loose.path, filed.path]);
      final folder = await service.createGroup(name: '项目');
      await service.moveItemsToFolder(folder.id, [
        result.items.firstWhere((item) => item.fileName == 'filed.md').id,
      ]);
    });

    await pumpPage(tester);

    await tester.tap(find.text('文档库 2'));
    await _settle(tester);

    // 初始落在默认文件夹：只看到未分组的文件。
    expect(find.text('loose.md'), findsOneWidget);
    expect(find.text('filed.md'), findsNothing);

    await tester.tap(find.text('全部'));
    await _settle(tester);
    expect(find.text('loose.md'), findsOneWidget);
    expect(find.text('filed.md'), findsOneWidget);

    await tester.tap(
      find.descendant(
        of: find.byType(LibraryFolderRail),
        matching: find.text('项目'),
      ),
    );
    await _settle(tester);
    expect(find.text('loose.md'), findsNothing);
    expect(find.text('filed.md'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('右键资料库条目弹出完整菜单并可打开移动对话框', (tester) async {
    await tester.runAsync(() async {
      final doc = File(p.join(dataDir.path, 'note.md'));
      await doc.writeAsString('hello');
      await LibraryService.sharedFor(dataDir).importPaths([doc.path]);
    });

    await pumpPage(tester);
    await tester.tap(find.text('文档库 1'));
    await _settle(tester);
    await tester.tap(find.text('note.md'), buttons: kSecondaryButton);
    await _settle(tester);
    await tester.pumpAndSettle();

    expect(find.text('打开'), findsOneWidget);
    expect(find.text('打开所在位置'), findsOneWidget);
    expect(find.text('复制路径'), findsOneWidget);
    expect(find.text('移动到文件夹…'), findsOneWidget);
    expect(find.text('删除'), findsOneWidget);

    await tester.tap(find.text('移动到文件夹…'));
    await tester.pumpAndSettle();
    expect(find.text('移动到文件夹'), findsOneWidget);
    expect(find.text('默认文件夹'), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  testWidgets('文件类型对话框展示锁定的图片规则', (tester) async {
    await pumpPage(tester);

    await tester.tap(find.byTooltip('文件类型规则'));
    await _settle(tester);

    expect(find.text('文件类型'), findsOneWidget);
    expect(find.text('.jpg'), findsOneWidget);
    expect(find.text('内置'), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  testWidgets('空库显示空态与混合及四个零计数', (tester) async {
    await pumpPage(tester);

    expect(find.text('混合 0'), findsOneWidget);
    expect(find.text('相册 0'), findsOneWidget);
    expect(find.text('资料库里还没有文件'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('资料库条目可拖拽，拖到文件夹后完成移动', (tester) async {
    late String docId;
    late String folderId;
    await tester.runAsync(() async {
      final doc = File(p.join(dataDir.path, 'dragme.md'));
      await doc.writeAsString('drag');
      final service = LibraryService.sharedFor(dataDir);
      final result = await service.importPaths([doc.path]);
      docId = result.items.single.id;
      folderId = (await service.createGroup(name: '拖拽目标')).id;
    });

    await pumpPage(tester);
    await tester.tap(find.text('文档库 1'));
    await _settle(tester);

    // 条目被 Draggable 包裹，左栏文件夹是 DragTarget。
    expect(find.byType(Draggable<LibraryDragPayload>), findsWidgets);
    expect(find.byType(DragTarget<LibraryDragPayload>), findsWidgets);

    // 找到条目对应的 Draggable，确认载荷带的是该文件自身。
    final draggable = tester.widget<Draggable<LibraryDragPayload>>(
      find.ancestor(
        of: find.text('dragme.md'),
        matching: find.byType(Draggable<LibraryDragPayload>),
      ),
    );
    expect((draggable.data as LibraryDragPayload).ids, {docId});

    // 直接向目标文件夹的 DragTarget 投递载荷，等价于用户拖放。
    final railTarget = tester.widget<DragTarget<LibraryDragPayload>>(
      find.ancestor(
        of: find.text('拖拽目标'),
        matching: find.byType(DragTarget<LibraryDragPayload>),
      ),
    );
    railTarget.onAcceptWithDetails!(
      DragTargetDetails<LibraryDragPayload>(
        data: LibraryDragPayload({docId}),
        offset: Offset.zero,
      ),
    );
    await _settle(tester);

    final moved = await tester.runAsync(
      () => LibraryService.sharedFor(dataDir).itemsForFolder(folderId),
    );
    expect(moved!.map((item) => item.id), contains(docId));
    expect(tester.takeException(), isNull);
  });

  testWidgets('初始分类可以指定为文档库', (tester) async {
    tester.view.physicalSize = const Size(1500, 950);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: Scaffold(
          body: LibraryPage(
            dataDirectory: dataDir,
            initialBucket: LibraryBucket.document,
          ),
        ),
      ),
    );
    await _settle(tester);

    expect(find.textContaining('文档库'), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  testWidgets('资料库默认网格展示，可切到列表并记住选择', (tester) async {
    final writes = <String>[];
    await tester.runAsync(() async {
      final image = File(p.join(dataDir.path, 'cover.png'));
      await image.writeAsBytes([1, 2, 3, 4]);
      final doc = File(p.join(dataDir.path, 'readme.md'));
      await doc.writeAsString('hello');
      final service = LibraryService.sharedFor(dataDir);
      await service.importPaths([image.path, doc.path]);
    });

    await pumpPage(
      tester,
      readViewMode: () async => 'grid',
      writeViewMode: (mode) async => writes.add(mode),
    );

    expect(find.byType(LibraryGrid), findsOneWidget);
    expect(find.byType(LibraryFileList), findsNothing);
    expect(find.text('cover.png'), findsOneWidget);
    expect(find.text('readme.md'), findsOneWidget);

    await tester.tap(find.byTooltip('列表视图'));
    await _settle(tester);

    expect(find.byType(LibraryFileList), findsOneWidget);
    expect(find.byType(LibraryGrid), findsNothing);
    expect(writes, <String>['list']);
    expect(tester.takeException(), isNull);
  });

  testWidgets('窄栏（副屏）隐藏左侧文件夹树，改由按钮打开弹层', (tester) async {
    await tester.runAsync(() async {
      final doc = File(p.join(dataDir.path, 'readme.md'));
      await doc.writeAsString('hello');
      final service = LibraryService.sharedFor(dataDir);
      await service.importPaths([doc.path]);
    });

    await pumpPage(tester, width: 380);

    expect(tester.takeException(), isNull);
    expect(find.byType(LibraryFolderRail), findsNothing);
    expect(find.byTooltip('选择文件夹'), findsOneWidget);
    expect(find.text('readme.md'), findsOneWidget);

    await tester.tap(find.byTooltip('选择文件夹'));
    await tester.pumpAndSettle();
    expect(find.byType(LibraryFolderRail), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
