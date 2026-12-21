import 'dart:ui' as ui;

import 'package:dobuilder_app_kit/services/screen_capture_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

Future<ui.Image> _paintImage(int width, int height) async {
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  canvas.drawRect(
    Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
    Paint()..color = const Color(0xFF3366FF),
  );
  final picture = recorder.endRecording();
  final image = await picture.toImage(width, height);
  picture.dispose();
  return image;
}

void main() {
  test('截图文件名带日期与点分隔时间', () {
    expect(
      screenshotFileName(DateTime(2026, 12, 12, 9, 5, 3)),
      '截图 2026-12-12 09.05.03.png',
    );
    expect(
      screenshotFileName(DateTime(2027, 1, 2, 23, 59, 59)),
      '截图 2027-01-02 23.59.59.png',
    );
  });

  test('只有 Windows 与 macOS 支持截图', () {
    expect(
      const ScreenCaptureService(platformOverride: TargetPlatform.windows)
          .isSupported,
      isTrue,
    );
    expect(
      const ScreenCaptureService(platformOverride: TargetPlatform.macOS)
          .isSupported,
      isTrue,
    );
    expect(
      const ScreenCaptureService(platformOverride: TargetPlatform.linux)
          .isSupported,
      isFalse,
    );
  });

  test('不支持的平台直接给出可读的错误', () async {
    const service = ScreenCaptureService(
      platformOverride: TargetPlatform.linux,
    );

    await expectLater(
      service.capture(hideWindow: false),
      throwsA(
        isA<ScreenCaptureException>().having(
          (error) => error.message,
          'message',
          '当前系统还不支持截图。',
        ),
      ),
    );
  });

  testWidgets('裁剪后编码出的 PNG 尺寸等于选区', (tester) async {
    await tester.runAsync(() async {
      final image = await _paintImage(120, 80);
      final png = await encodeScreenshotPng(
        image,
        crop: const Rect.fromLTWH(10, 20, 30, 40),
      );
      final codec = await ui.instantiateImageCodec(png);
      final frame = await codec.getNextFrame();

      expect(frame.image.width, 30);
      expect(frame.image.height, 40);
      frame.image.dispose();
      image.dispose();
    });
  });

  testWidgets('不传选区时按原图尺寸编码', (tester) async {
    await tester.runAsync(() async {
      final image = await _paintImage(64, 48);
      final png = await encodeScreenshotPng(image);
      final codec = await ui.instantiateImageCodec(png);
      final frame = await codec.getNextFrame();

      expect(frame.image.width, 64);
      expect(frame.image.height, 48);
      frame.image.dispose();
      image.dispose();
    });
  });
}
