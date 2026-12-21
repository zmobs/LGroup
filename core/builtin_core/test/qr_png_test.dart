import 'dart:io';
import 'dart:typed_data';

import 'package:dobuilder_builtin_core/builtin_core.dart';
import 'package:test/test.dart';

void main() {
  test('二维码 PNG：签名、尺寸与灰度像素都对', () {
    final png = generateQrPng('https://example.com', size: 256);
    expect(png.bytes.sublist(0, 8), <int>[137, 80, 78, 71, 13, 10, 26, 10]);
    expect(png.width, png.height);
    expect(png.moduleCount, greaterThan(20));

    // IHDR：宽高与灰度 8 位。
    final bytes = png.bytes;
    expect(_u32(bytes, 16), png.width);
    expect(_u32(bytes, 20), png.height);
    expect(bytes[24], 8); // bit depth
    expect(bytes[25], 0); // color type：grayscale

    // IDAT 解压后每行以 filter 0 开头，长度 = width + 1。
    final idat = _idat(bytes);
    final raw = ZLibDecoder().convert(idat);
    expect(raw.length, (png.width + 1) * png.height);
    for (var y = 0; y < png.height; y++) {
      expect(raw[y * (png.width + 1)], 0, reason: '第 $y 行的 filter 应为 0');
    }
  });

  test('二维码图像有黑有白：定位图案中心是黑的、静区是白的', () {
    final png = generateQrPng('hello', size: 128);
    final raw = ZLibDecoder().convert(_idat(png.bytes));
    final width = png.width;
    final scale = width ~/ (png.moduleCount + 8);
    bool isBlack(int x, int y) => raw[y * (width + 1) + 1 + x] == 0;

    // 左上角定位图案的中心模块（第 3 行第 3 列）必须是黑的。
    final center = (3 + 4) * scale + scale ~/ 2;
    expect(isBlack(center, center), isTrue);
    // 静区（最外一圈）必须是白的。
    expect(isBlack(0, 0), isFalse);
    expect(isBlack(width - 1, width - 1), isFalse);
  });

  test('纠错级别与尺寸参数生效', () {
    final small = generateQrPng('abc', size: 64);
    final large = generateQrPng('abc', size: 512);
    expect(large.width, greaterThan(small.width));

    final high = generateQrPng('abc', size: 256, ecc: QrEcc.high);
    expect(high.moduleCount, greaterThanOrEqualTo(small.moduleCount));
    expect(QrEcc.tryParse('h'), QrEcc.high);
    expect(QrEcc.tryParse('Z'), isNull);
  });
}

int _u32(Uint8List bytes, int offset) =>
    (bytes[offset] << 24) |
    (bytes[offset + 1] << 16) |
    (bytes[offset + 2] << 8) |
    bytes[offset + 3];

/// 取出 PNG 里的 IDAT 数据块。
Uint8List _idat(Uint8List bytes) {
  var offset = 8;
  while (offset < bytes.length) {
    final length = _u32(bytes, offset);
    final type = String.fromCharCodes(bytes.sublist(offset + 4, offset + 8));
    if (type == 'IDAT') {
      return Uint8List.fromList(bytes.sublist(offset + 8, offset + 8 + length));
    }
    offset += 12 + length;
  }
  throw StateError('PNG 里没有 IDAT');
}
