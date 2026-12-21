import 'dart:ui' as ui;

import 'package:dobuilder_app_kit/widgets/screenshot_overlay.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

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

Future<void> _drag(WidgetTester tester, Offset from, Offset to) async {
  final gesture = await tester.startGesture(from);
  await gesture.moveTo(to);
  await gesture.up();
  await tester.pump();
}

void main() {
  group('ScreenshotOverlayGeometry', () {
    const geometry = ScreenshotOverlayGeometry(
      imageSize: Size(400, 200),
      viewSize: Size(200, 200),
    );

    test('显示坐标按比例折回原图像素', () {
      expect(
        geometry.toSourceRect(const Rect.fromLTWH(10, 60, 20, 10)),
        const Rect.fromLTRB(20, 60, 60, 70),
      );
      expect(
        geometry.toSourcePoint(const Offset(100, 100)),
        const Offset(200, 100),
      );
    });

    test('整屏选区映射回整幅原图', () {
      expect(
        geometry.toSourceRect(const Rect.fromLTRB(0, 0, 200, 200)),
        const Rect.fromLTRB(0, 0, 400, 200),
      );
    });

    test('越界的选区被夹回图片范围', () {
      expect(
        geometry.toSourceRect(const Rect.fromLTRB(-50, -50, 500, 500)),
        const Rect.fromLTRB(0, 0, 400, 200),
      );
    });

    test('空选区至少保留 1×1', () {
      final rect = geometry.toSourceRect(const Rect.fromLTWH(10, 60, 0, 0));

      expect(rect.left, 20);
      expect(rect.top, 60);
      expect(rect.width, 1);
      expect(rect.height, 1);
    });

    test('clampToView 把点夹回视图', () {
      expect(
        geometry.clampToView(const Offset(-10, 999)),
        const Offset(0, 200),
      );
    });

    test('clampToViewRect 整理反向越界矩形', () {
      expect(
        geometry.clampToViewRect(const Rect.fromLTRB(300, 300, -30, -30)),
        const Rect.fromLTRB(0, 0, 200, 200),
      );
    });
  });

  group('ScreenshotOverlay 交互', () {
    late ui.Image image;
    ScreenshotOverlayResult? result;
    bool completed = false;

    Future<void> open(WidgetTester tester) async {
      tester.view.physicalSize = const Size(800, 600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      image = await _paintImage(tester, 800, 600);
      result = null;
      completed = false;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: TextButton(
                  onPressed: () async {
                    result = await showScreenshotOverlay(context, image: image);
                    completed = true;
                  },
                  child: const Text('打开'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('打开'));
      await tester.pumpAndSettle();
    }

    testWidgets('拖拽框选后显示尺寸，保存返回原图坐标', (tester) async {
      await open(tester);

      await _drag(tester, const Offset(100, 100), const Offset(300, 250));

      expect(find.text('200 × 150'), findsOneWidget);

      await tester.tap(find.text('保存到资料库'));
      await tester.pumpAndSettle();

      expect(completed, isTrue);
      expect(result!.action, ScreenshotOverlayAction.save);
      expect(result!.crop, const Rect.fromLTRB(100, 100, 300, 250));
    });

    testWidgets('拖选区内可以整体移动', (tester) async {
      await open(tester);
      await _drag(tester, const Offset(100, 100), const Offset(300, 250));

      await _drag(tester, const Offset(200, 175), const Offset(250, 205));

      await tester.tap(find.text('保存到资料库'));
      await tester.pumpAndSettle();

      expect(result!.crop, const Rect.fromLTRB(150, 130, 350, 280));
    });

    testWidgets('拖右下角手柄可以调整选区大小', (tester) async {
      await open(tester);
      await _drag(tester, const Offset(100, 100), const Offset(300, 250));

      await _drag(tester, const Offset(300, 250), const Offset(400, 350));

      await tester.tap(find.text('保存到资料库'));
      await tester.pumpAndSettle();

      expect(result!.crop, const Rect.fromLTRB(100, 100, 400, 350));
    });

    testWidgets('点选区外重新框选', (tester) async {
      await open(tester);
      await _drag(tester, const Offset(100, 100), const Offset(300, 250));

      await _drag(tester, const Offset(500, 400), const Offset(600, 500));

      await tester.tap(find.text('保存到资料库'));
      await tester.pumpAndSettle();

      expect(result!.crop, const Rect.fromLTRB(500, 400, 600, 500));
    });

    testWidgets('复制按钮返回复制动作', (tester) async {
      await open(tester);
      await _drag(tester, const Offset(100, 100), const Offset(300, 250));

      await tester.tap(find.text('复制'));
      await tester.pumpAndSettle();

      expect(result!.action, ScreenshotOverlayAction.copy);
      expect(result!.crop, const Rect.fromLTRB(100, 100, 300, 250));
    });

    testWidgets('Esc 取消返回 null', (tester) async {
      await open(tester);
      await _drag(tester, const Offset(100, 100), const Offset(300, 250));

      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();

      expect(completed, isTrue);
      expect(result, isNull);
    });

    testWidgets('双击选区内直接保存', (tester) async {
      await open(tester);
      await _drag(tester, const Offset(100, 100), const Offset(300, 250));

      await tester.tapAt(const Offset(200, 175));
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tapAt(const Offset(200, 175));
      await tester.pumpAndSettle();

      expect(completed, isTrue);
      expect(result!.action, ScreenshotOverlayAction.save);
      expect(result!.crop, const Rect.fromLTRB(100, 100, 300, 250));
    });

    testWidgets('右键取消返回 null', (tester) async {
      await open(tester);
      await _drag(tester, const Offset(100, 100), const Offset(300, 250));

      final gesture = await tester.startGesture(
        const Offset(200, 175),
        kind: PointerDeviceKind.mouse,
        buttons: kSecondaryMouseButton,
      );
      await gesture.up();
      await tester.pumpAndSettle();

      expect(completed, isTrue);
      expect(result, isNull);
    });
  });
}
