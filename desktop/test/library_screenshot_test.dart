import 'dart:io';
import 'dart:ui' as ui;

import 'package:lgroup_app_kit/core/theme.dart';
import 'package:lgroup_app_kit/models/library_bucket.dart';
import 'package:lgroup/screens/library_page.dart';
import 'package:lgroup_app_kit/services/library_service.dart';
import 'package:lgroup_app_kit/services/screen_capture_service.dart';
import 'package:lgroup_app_kit/widgets/screenshot_overlay.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _FakeOverlaySession implements ScreenshotOverlaySession {
  _FakeOverlaySession(this.image);

  @override
  final ui.Image image;

  @override
  Future<void> reveal() async {}

  @override
  Future<void> close() async {}
}

class _FakeScreenCapture extends ScreenCaptureService {
  _FakeScreenCapture(this.image)
    : super(platformOverride: TargetPlatform.windows);

  final ui.Image image;

  @override
  Future<ui.Image> capture({bool hideWindow = true}) async => image;

  @override
  Future<ScreenshotOverlaySession> beginOverlayCapture() async =>
      _FakeOverlaySession(image);
}

class _FailingScreenCapture extends ScreenCaptureService {
  const _FailingScreenCapture()
    : super(platformOverride: TargetPlatform.windows);

  static const _message = '截图需要「屏幕录制」权限：到系统设置里勾选后再试。';

  @override
  Future<ui.Image> capture({bool hideWindow = true}) async {
    throw const ScreenCaptureException(_message);
  }

  @override
  Future<ScreenshotOverlaySession> beginOverlayCapture() async {
    throw const ScreenCaptureException(_message);
  }
}

Future<ui.Image> _paintImage(WidgetTester tester, int width, int height) async {
  final image = await tester.runAsync(() async {
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    canvas.drawRect(
      Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
      Paint()..color = const Color(0xFF3366FF),
    );
    final picture = recorder.endRecording();
    final captured = await picture.toImage(width, height);
    picture.dispose();
    return captured;
  });
  return image!;
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 40; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump();
  }
}

/// 在浮层上拖出一个选区。
Future<void> _selectRegion(WidgetTester tester) async {
  final gesture = await tester.startGesture(const Offset(200, 200));
  await gesture.moveTo(const Offset(500, 400));
  await gesture.up();
  await tester.pump();
}

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfiNoIsolate;
  });

  late Directory dataDir;

  setUp(() async {
    dataDir = await Directory.systemTemp.createTemp('do_builder_shot_pages_');
  });

  tearDown(() async {
    await LibraryService.sharedFor(dataDir).close();
    if (await dataDir.exists()) {
      await dataDir.delete(recursive: true);
    }
  });

  Future<void> pumpPage(
    WidgetTester tester,
    ScreenCaptureService capture,
  ) async {
    tester.view.physicalSize = const Size(1500, 950);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: Scaffold(
          body: LibraryPage(dataDirectory: dataDir, screenCapture: capture),
        ),
      ),
    );
    await _settle(tester);
  }

  testWidgets('截图按钮打开选区浮层，保存后按后缀进照片', (tester) async {
    final image = await _paintImage(tester, 400, 200);
    await pumpPage(tester, _FakeScreenCapture(image));

    await tester.tap(find.text('截图'));
    await _settle(tester);
    expect(find.byType(ScreenshotOverlay), findsOneWidget);

    await _selectRegion(tester);
    await tester.tap(find.text('保存到资料库'));
    await _settle(tester);

    expect(find.textContaining('已保存到资料库'), findsOneWidget);
    expect(find.text('照片'), findsOneWidget);
    expect(find.text('1'), findsOneWidget);

    await tester.runAsync(() async {
      final service = LibraryService.sharedFor(dataDir);
      final items = await service.allItems();
      expect(items, hasLength(1));
      expect(items.single.bucket, LibraryBucket.photo);
      expect(items.single.fileName, startsWith('截图 '));
      expect(items.single.fileName, endsWith('.png'));
      expect(await File(service.absolutePathOf(items.single)).exists(), isTrue);
    });
  });

  testWidgets('取消截图不写入资料库', (tester) async {
    final image = await _paintImage(tester, 300, 150);
    await pumpPage(tester, _FakeScreenCapture(image));

    await tester.tap(find.text('截图'));
    await _settle(tester);
    await _selectRegion(tester);
    await tester.tap(find.text('取消'));
    await _settle(tester);

    expect(find.text('暂无文件'), findsNWidgets(4));
    await tester.runAsync(() async {
      expect(await LibraryService.sharedFor(dataDir).allItems(), isEmpty);
    });
  });

  testWidgets('截图失败时提示原因且不写库', (tester) async {
    await pumpPage(tester, const _FailingScreenCapture());

    await tester.tap(find.text('截图'));
    await _settle(tester);

    expect(find.text(_FailingScreenCapture._message), findsOneWidget);
    expect(find.byType(ScreenshotOverlay), findsNothing);
    await tester.runAsync(() async {
      expect(await LibraryService.sharedFor(dataDir).allItems(), isEmpty);
    });
  });
}
