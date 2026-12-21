import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:qr/qr.dart';

/// 一次二维码生成的结果。
class QrPng {
  const QrPng({
    required this.bytes,
    required this.width,
    required this.height,
    required this.moduleCount,
  });

  /// PNG 字节（8 位灰度）。
  final Uint8List bytes;

  /// 图像边长（像素）。
  final int width;
  final int height;

  /// 二维码模块数（不含静区）。
  final int moduleCount;
}

/// 纠错级别。
enum QrEcc {
  low('L'),
  medium('M'),
  quartile('Q'),
  high('H');

  const QrEcc(this.wire);

  final String wire;

  int get level => switch (this) {
    QrEcc.low => QrErrorCorrectLevel.L,
    QrEcc.medium => QrErrorCorrectLevel.M,
    QrEcc.quartile => QrErrorCorrectLevel.Q,
    QrEcc.high => QrErrorCorrectLevel.H,
  };

  static QrEcc? tryParse(String value) {
    for (final ecc in values) {
      if (ecc.wire == value.toUpperCase()) {
        return ecc;
      }
    }
    return null;
  }
}

/// 把文本编码成 PNG 二维码（纯 Dart，不联网、不落盘）。
///
/// 编码用 `qr` 包，PNG 由本文件自带的最小编码器输出（灰度 8 位），
/// 避免为了一张图把重量级的图像库拖进分身运行时。
QrPng generateQrPng(String text, {int size = 512, QrEcc ecc = QrEcc.medium}) {
  final code = QrCode.fromData(data: text, errorCorrectLevel: ecc.level);
  final image = QrImage(code);
  final modules = image.moduleCount;
  const quiet = 4;
  final total = modules + quiet * 2;
  var scale = size ~/ total;
  if (scale < 1) {
    scale = 1;
  }
  final width = total * scale;
  final pixels = Uint8List(width * width)..fillRange(0, width * width, 255);
  for (var row = 0; row < modules; row++) {
    for (var col = 0; col < modules; col++) {
      if (!image.isDark(row, col)) {
        continue;
      }
      final x0 = (col + quiet) * scale;
      final y0 = (row + quiet) * scale;
      for (var dy = 0; dy < scale; dy++) {
        final start = (y0 + dy) * width + x0;
        pixels.fillRange(start, start + scale, 0);
      }
    }
  }
  return QrPng(
    bytes: encodeGrayPng(width, width, pixels),
    width: width,
    height: width,
    moduleCount: modules,
  );
}

/// 把 8 位灰度像素编成 PNG。
///
/// 只实现 PNG 必需的四块：IHDR / IDAT / IEND（灰度、无隔行），
/// 压缩用 `dart:io` 的 zlib，CRC32 自己算，避免额外依赖。
Uint8List encodeGrayPng(int width, int height, Uint8List pixels) {
  final raw = BytesBuilder();
  for (var y = 0; y < height; y++) {
    raw.addByte(0); // 每行的 filter：None
    raw.add(pixels.sublist(y * width, (y + 1) * width));
  }
  final idat = ZLibEncoder().convert(raw.takeBytes());

  final out = BytesBuilder()..add(const <int>[137, 80, 78, 71, 13, 10, 26, 10]);
  final ihdr = BytesBuilder()
    ..add(_u32(width))
    ..add(_u32(height))
    ..addByte(8) // bit depth
    ..addByte(0) // color type：grayscale
    ..addByte(0) // compression
    ..addByte(0) // filter
    ..addByte(0); // interlace
  _writeChunk(out, 'IHDR', ihdr.takeBytes());
  _writeChunk(out, 'IDAT', idat);
  _writeChunk(out, 'IEND', const <int>[]);
  return out.takeBytes();
}

void _writeChunk(BytesBuilder out, String type, List<int> data) {
  final typeBytes = ascii.encode(type);
  out
    ..add(_u32(data.length))
    ..add(typeBytes)
    ..add(data)
    ..add(_u32(_crc32(<int>[...typeBytes, ...data])));
}

List<int> _u32(int value) => <int>[
  (value >> 24) & 0xFF,
  (value >> 16) & 0xFF,
  (value >> 8) & 0xFF,
  value & 0xFF,
];

int _crc32(List<int> bytes) {
  var crc = 0xFFFFFFFF;
  for (final byte in bytes) {
    crc ^= byte;
    for (var bit = 0; bit < 8; bit++) {
      crc = (crc & 1) != 0 ? (crc >> 1) ^ 0xEDB88320 : crc >> 1;
    }
  }
  return (crc ^ 0xFFFFFFFF) & 0xFFFFFFFF;
}
