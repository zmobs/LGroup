import 'dart:convert';
import 'dart:io';

import 'package:dobuilder_app_kit/core/theme.dart';
import 'package:dobuilder_app_kit/widgets/image_viewer_dialog.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// 4x4 纯色 PNG，用于测试内置图片查看器。
const String _pngBase64 =
    'iVBORw0KGgoAAAANSUhEUgAAAAQAAAAECAYAAACp8Z5+AAAAAXNSR0IArs4c6QAAAARn'
    'QU1BAACxjwv8YQUAAAAJcEhZcwAADsMAAA7DAcdvqGQAAAASSURBVBhXY9CoOPEfGTOQ'
    'LgAABMcmcQ8A1zYAAAAASUVORK5CYII=';

void main() {
  late Directory tempDirectory;

  setUp(() async {
    tempDirectory = await Directory.systemTemp.createTemp(
      'do_builder_image_viewer_',
    );
  });

  tearDown(() async {
    // 图片可能还在读取中，Windows 上文件句柄未释放时删不掉，稍后重试。
    for (var attempt = 0; attempt < 20; attempt++) {
      try {
        if (await tempDirectory.exists()) {
          await tempDirectory.delete(recursive: true);
        }
        return;
      } on FileSystemException {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
    }
  });

  Future<File> writeImage(String name) async {
    final file = File('${tempDirectory.path}${Platform.pathSeparator}$name');
    await file.writeAsBytes(base64Decode(_pngBase64));
    return file;
  }

  /// 测试体内做真实文件 IO 必须放进 `runAsync`，否则会被假异步挂住。
  Future<File> writeImageInTest(WidgetTester tester, String name) async {
    final file = await tester.runAsync(() => writeImage(name));
    return file!;
  }

  Future<void> pumpViewer(WidgetTester tester, ImageViewerDialog viewer) async {
    tester.view.physicalSize = const Size(1200, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: Scaffold(body: viewer),
      ),
    );
    await tester.pump();
  }

  /// 真实 IO 需要在假异步之外推进，图片才会读完。
  ///
  /// 读图是「存在 → 取长度 → 读字节」的链式异步，每一步都要靠一次
  /// `pump()` 把回调从假异步里冲出来，所以这里多轮推进。
  Future<void> settleIo(WidgetTester tester) async {
    for (var round = 0; round < 6; round++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
    }
    await tester.pump();
  }

  testWidgets('内置查看器展示文件名并渲染图片', (tester) async {
    final file = await writeImageInTest(tester, 'shot.png');

    await pumpViewer(tester, ImageViewerDialog(path: file.path));
    await settleIo(tester);

    expect(find.text('shot.png'), findsOneWidget);
    expect(find.byType(Image), findsOneWidget);
    expect(find.text('缩放 100%'), findsOneWidget);
  });

  testWidgets('放大与还原按钮调整缩放比例', (tester) async {
    final file = await writeImageInTest(tester, 'shot.png');

    await pumpViewer(tester, ImageViewerDialog(path: file.path));
    await settleIo(tester);

    await tester.tap(find.byTooltip('放大'));
    await tester.pump();
    expect(find.text('缩放 125%'), findsOneWidget);

    await tester.tap(find.byTooltip('还原大小'));
    await tester.pump();
    expect(find.text('缩放 100%'), findsOneWidget);
  });

  testWidgets('可以回退到系统默认程序', (tester) async {
    final file = await writeImageInTest(tester, 'shot.png');
    final opened = <String>[];

    await pumpViewer(
      tester,
      ImageViewerDialog(
        path: file.path,
        onOpenExternally: (path) async => opened.add(path),
      ),
    );
    await settleIo(tester);

    await tester.tap(find.text('用系统应用打开'));
    await tester.pump();

    expect(opened, [file.path]);
  });

  testWidgets('图片不存在时给出提示', (tester) async {
    final missing = File(
      '${tempDirectory.path}${Platform.pathSeparator}missing.png',
    );

    await pumpViewer(tester, ImageViewerDialog(path: missing.path));
    await settleIo(tester);

    expect(find.textContaining('文件不存在'), findsOneWidget);
    expect(find.byType(Image), findsNothing);
  });
}
