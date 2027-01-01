import 'dart:convert';
import 'dart:io';

import 'package:lgroup_app_kit/core/theme.dart';
import 'package:lgroup_app_kit/models/library_bucket.dart';
import 'package:lgroup_app_kit/models/library_drag_payload.dart';
import 'package:lgroup_app_kit/services/file_open_registry.dart';
import 'package:lgroup_app_kit/services/library_service.dart';
import 'package:lgroup_app_kit/widgets/image_viewer_dialog.dart';
import 'package:lgroup_app_kit/widgets/library_file_list.dart';
import 'package:lgroup_app_kit/widgets/library_folder_rail.dart';
import 'package:lgroup_app_kit/widgets/library_grid.dart';
import 'package:lgroup_app_kit/widgets/month_calendar.dart';
import 'package:lgroup_app_kit/widgets/pane_viewport.dart';
import 'package:lgroup/screens/library_page.dart';
import 'package:lgroup_plugin_engine/lgroup_plugin_engine.dart';
import 'package:lgroup_plugin_core/plugin_core.dart';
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

const String _onePixelPngBase64 =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==';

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
    FileOpenRegistry.syncPluginOpeners(const <PluginHostEntry>[]);
    await LibraryService.sharedFor(dataDir).close();
    await deleteTempDirectory(dataDir);
  });

  Future<void> pumpPage(
    WidgetTester tester, {
    ValueChanged<String>? onOpenTextFile,
    Future<void> Function(PluginFileOpenOpener opener, String path)?
    onOpenWithPlugin,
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
              onOpenWithPlugin: onOpenWithPlugin,
              readLibraryViewMode: readViewMode,
              writeLibraryViewMode: writeViewMode,
            ),
          ),
        ),
      ),
    );
    await _settle(tester);
  }

  Future<void> enterBucket(WidgetTester tester, String label) async {
    await tester.tap(find.text(label));
    await _settle(tester);
  }

  testWidgets('首页展示四张类型卡片，点卡片进入类型子页并返回总览', (tester) async {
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

    // 四张类型卡片与计数。
    expect(find.text('照片'), findsOneWidget);
    expect(find.text('视频'), findsOneWidget);
    expect(find.text('文档'), findsOneWidget);
    expect(find.text('其他文件'), findsOneWidget);
    expect(find.text('2'), findsOneWidget);
    expect(find.text('1'), findsNWidgets(2));
    expect(find.text('0'), findsOneWidget);
    // 卡片预览带最近条目文件名。
    expect(find.text('photo.jpg'), findsOneWidget);

    await enterBucket(tester, '文档');

    expect(find.text('note.md'), findsOneWidget);
    expect(find.text('spec.pdf'), findsOneWidget);
    expect(find.text('photo.jpg'), findsNothing);
    expect(find.byTooltip('返回类型总览'), findsOneWidget);
    expect(find.text('全部文档'), findsOneWidget);
    expect(find.text('未分类'), findsWidgets);
    expect(find.text('日记引用'), findsNothing);

    await tester.tap(find.byTooltip('返回类型总览'));
    await _settle(tester);
    expect(find.text('照片'), findsOneWidget);
    expect(find.text('其他文件'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('其他文件里的 PEM 条目经注册表交给工作区文本编辑器打开', (tester) async {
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
    await enterBucket(tester, '其他文件');
    await tester.tap(find.text('server.pem'));
    await _settle(tester);

    expect(opened, [storedPath]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('图片条目经注册表打开内置图片查看器', (tester) async {
    await tester.runAsync(() async {
      final image = File(p.join(dataDir.path, 'pixel.png'));
      await image.writeAsBytes(base64Decode(_onePixelPngBase64));
      await LibraryService.sharedFor(dataDir).importPaths([image.path]);
    });

    await pumpPage(tester);
    await enterBucket(tester, '照片');
    await tester.tap(find.text('pixel.png'));
    await _settle(tester);

    expect(find.byType(ImageViewerDialog), findsOneWidget);
    // 点遮罩关闭查看器，避免影响临时目录清理。
    await tester.tapAt(const Offset(4, 4));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('装了插件打开方式时，音频条目弹出「选择打开方式」', (tester) async {
    final parsed = parsePluginManifest(<String, Object?>{
      'schemaVersion': 1,
      'apiVersion': 1,
      'id': 'com.example.music',
      'name': '示例音乐',
      'version': '1.0.0',
      'kind': 'ui',
      'render': 'script',
      'runtime': <String, Object?>{'entry': 'main.js'},
      'uses': <String>[],
      'actions': <String>['open_file'],
      'fileOpeners': <Object?>[
        <String, Object?>{
          'id': 'music',
          'label': '音乐播放器',
          'extensions': <String>['mp3'],
          'action': 'open_file',
        },
      ],
    });
    final entry = PluginHostEntry(
      manifest: parsed.value!,
      source: PluginEntrySource.installed,
      assets: PluginPackageAssets.directory(Directory('/tmp/example-music')),
      scriptSource: '// noop',
    );
    FileOpenRegistry.syncPluginOpeners(<PluginHostEntry>[entry]);

    late String storedPath;
    await tester.runAsync(() async {
      final song = File(p.join(dataDir.path, 'song.mp3'));
      await song.writeAsBytes([1, 2, 3]);
      final service = LibraryService.sharedFor(dataDir);
      final result = await service.importPaths([song.path]);
      storedPath = service.absolutePathOf(result.items.single);
    });

    final invoked = <String>[];
    await pumpPage(
      tester,
      onOpenWithPlugin: (opener, path) async {
        invoked.add('${opener.pluginId}/${opener.id}->$path');
      },
    );
    await enterBucket(tester, '其他文件');
    await tester.tap(find.text('song.mp3'));
    await _settle(tester);
    await tester.pumpAndSettle();

    expect(find.text('选择打开方式'), findsOneWidget);
    await tester.tap(find.text('示例音乐 · 音乐播放器'));
    await _settle(tester);

    expect(invoked, ['com.example.music/music->$storedPath']);
    expect(tester.takeException(), isNull);
  });

  testWidgets('按日历看：跨类型按引用日期汇总被引用的文件', (tester) async {
    await tester.runAsync(() async {
      final pdf = File(p.join(dataDir.path, 'spec.pdf'));
      await pdf.writeAsBytes([1, 2, 3]);
      final image = File(p.join(dataDir.path, 'photo.png'));
      await image.writeAsBytes(base64Decode(_onePixelPngBase64));
      final service = LibraryService.sharedFor(dataDir);
      final result = await service.importPaths([pdf.path, image.path]);
      final day = Directory(p.join(dataDir.path, 'diary', '2026-12-09'))
        ..createSync(recursive: true);
      await File(p.join(day.path, '2026-12-09.md')).writeAsString(
        '[方案](library://item/${result.items[0].id}) '
        '[图](library://item/${result.items[1].id})',
      );
    });

    await pumpPage(tester);
    await tester.tap(find.text('按日历看'));
    await _settle(tester);

    expect(find.byType(MonthCalendar), findsOneWidget);
    expect(find.text('2026 年 12 月 9 日'), findsOneWidget);
    expect(find.text('spec.pdf'), findsOneWidget);
    expect(find.text('photo.png'), findsOneWidget);
    expect(find.textContaining('引用 1 篇'), findsNWidgets(2));
    expect(find.byTooltip('返回类型总览'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.tap(find.byTooltip('返回类型总览'));
    await _settle(tester);
    expect(find.text('照片'), findsOneWidget);
  });

  testWidgets('按日历看：没有引用时显示空状态', (tester) async {
    await pumpPage(tester);
    await tester.tap(find.text('按日历看'));
    await _settle(tester);

    expect(find.text('日记里还没有引用资料库文件'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('未分类与自定义文件夹互斥，全部文档跨文件夹', (tester) async {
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
    await enterBucket(tester, '文档');

    // 初始落在未分类：只看到未放进文件夹的文件。
    expect(find.text('loose.md'), findsOneWidget);
    expect(find.text('filed.md'), findsNothing);

    await tester.tap(find.text('全部文档'));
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
    await enterBucket(tester, '文档');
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
    expect(find.text('未分类'), findsWidgets);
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

  testWidgets('空库：总览四张卡都显示暂无文件，进入类型子页显示空态', (tester) async {
    await pumpPage(tester);

    expect(find.text('暂无文件'), findsNWidgets(4));
    expect(find.text('照片'), findsOneWidget);
    expect(find.text('其他文件'), findsOneWidget);

    await enterBucket(tester, '文档');
    expect(find.text('资料库里还没有文件'), findsOneWidget);
    expect(find.text('导入文件'), findsWidgets);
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
    await enterBucket(tester, '文档');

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

  testWidgets('初始分类可以指定为文档，直接落在类型子页', (tester) async {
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

    expect(find.byTooltip('返回类型总览'), findsOneWidget);
    expect(find.text('全部文档'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('类型子页默认网格展示，可切到列表并记住选择', (tester) async {
    final writes = <String>[];
    await tester.runAsync(() async {
      final doc = File(p.join(dataDir.path, 'readme.md'));
      await doc.writeAsString('hello');
      await LibraryService.sharedFor(dataDir).importPaths([doc.path]);
    });

    await pumpPage(
      tester,
      readViewMode: () async => 'grid',
      writeViewMode: (mode) async => writes.add(mode),
    );
    await enterBucket(tester, '文档');

    expect(find.byType(LibraryGrid), findsOneWidget);
    expect(find.byType(LibraryFileList), findsNothing);
    expect(find.text('readme.md'), findsOneWidget);

    await tester.tap(find.byTooltip('列表视图'));
    await _settle(tester);

    expect(find.byType(LibraryFileList), findsOneWidget);
    expect(find.byType(LibraryGrid), findsNothing);
    expect(writes, <String>['list']);
    expect(tester.takeException(), isNull);
  });

  testWidgets('窄栏（副屏）总览正常，类型子页隐藏左侧文件夹树改由按钮打开弹层', (tester) async {
    await tester.runAsync(() async {
      final doc = File(p.join(dataDir.path, 'readme.md'));
      await doc.writeAsString('hello');
      await LibraryService.sharedFor(dataDir).importPaths([doc.path]);
    });

    await pumpPage(tester, width: 380);

    expect(tester.takeException(), isNull);
    expect(find.text('照片'), findsOneWidget);

    await enterBucket(tester, '文档');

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
