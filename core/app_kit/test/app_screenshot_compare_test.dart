import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:lgroup_app_kit/services/ctl/app_screenshot_service.dart';

Uint8List _solidPng(int width, int height, int r, int g, int b) {
  final image = img.Image(width: width, height: height);
  for (var y = 0; y < height; y++) {
    for (var x = 0; x < width; x++) {
      image.setPixelRgba(x, y, r, g, b, 255);
    }
  }
  return img.encodePng(image);
}

void main() {
  test('identical PNGs match with zero diff pixels', () {
    final png = _solidPng(20, 20, 10, 20, 30);
    final result = compareScreenshotPng(png, png);
    expect(result.matched, isTrue);
    expect(result.diffPixels, 0);
    expect(result.diffRatio, 0);
    expect(result.diffPng, isNull);
  });

  test('single changed pixel exceeds strict tolerance and yields diff png', () {
    final baseline = _solidPng(20, 20, 10, 20, 30);
    final changed = _solidPng(20, 20, 10, 20, 30);
    final decoded = img.decodePng(changed)!;
    decoded.setPixelRgba(5, 5, 255, 0, 0, 255);
    final actual = img.encodePng(decoded);
    final strict = compareScreenshotPng(actual, baseline, tolerance: 0.001);
    expect(strict.matched, isFalse);
    expect(strict.diffPixels, 1);
    expect(strict.diffRatio, closeTo(1 / 400, 1e-9));
    expect(strict.diffPng, isNotNull);
    final lenient = compareScreenshotPng(actual, baseline, tolerance: 0.01);
    expect(lenient.matched, isTrue);
    expect(lenient.diffPng, isNull);
  });

  test('different dimensions fail comparison', () {
    final baseline = _solidPng(20, 20, 10, 20, 30);
    final actual = _solidPng(21, 20, 10, 20, 30);
    final result = compareScreenshotPng(actual, baseline);
    expect(result.matched, isFalse);
    expect(result.reason, contains('尺寸不一致'));
    expect(result.diffPng, isNull);
  });
}
