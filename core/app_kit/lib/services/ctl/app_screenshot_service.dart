import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';
import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;

import '../../widgets/dual_pane_keys.dart';

class AppScreenshotException implements Exception {
  const AppScreenshotException(this.message);

  final String message;

  @override
  String toString() => message;
}

class ScreenshotComparison {
  const ScreenshotComparison({
    required this.matched,
    required this.diffPixels,
    required this.totalPixels,
    required this.diffRatio,
    required this.reason,
    this.diffPng,
  });

  final bool matched;
  final int diffPixels;
  final int totalPixels;
  final double diffRatio;
  final String reason;
  final Uint8List? diffPng;
}

/// 比较两张 PNG：按像素通道差统计差异占比，超过 [tolerance] 判失败。
///
/// 输出差异图：未变像素压成浅灰，变化像素标红；尺寸不一致时 [diffPng] 为空。
ScreenshotComparison compareScreenshotPng(
  Uint8List actualPng,
  Uint8List baselinePng, {
  double tolerance = 0.002,
  int channelThreshold = 16,
}) {
  final actual = img.decodePng(actualPng);
  final baseline = img.decodePng(baselinePng);
  if (actual == null || baseline == null) {
    throw const AppScreenshotException('PNG 解码失败，无法比对。');
  }
  if (actual.width != baseline.width || actual.height != baseline.height) {
    return ScreenshotComparison(
      matched: false,
      diffPixels: actual.width * actual.height,
      totalPixels: actual.width * actual.height,
      diffRatio: 1,
      reason:
          '尺寸不一致：实际 ${actual.width}x${actual.height}，'
          '基线 ${baseline.width}x${baseline.height}',
    );
  }
  final width = actual.width;
  final height = actual.height;
  final diff = img.Image(width: width, height: height);
  var diffPixels = 0;
  for (var y = 0; y < height; y++) {
    for (var x = 0; x < width; x++) {
      final a = actual.getPixel(x, y);
      final b = baseline.getPixel(x, y);
      final changed =
          (a.r.toInt() - b.r.toInt()).abs() > channelThreshold ||
          (a.g.toInt() - b.g.toInt()).abs() > channelThreshold ||
          (a.b.toInt() - b.b.toInt()).abs() > channelThreshold ||
          (a.a.toInt() - b.a.toInt()).abs() > channelThreshold;
      if (changed) {
        diffPixels++;
        diff.setPixelRgba(x, y, 255, 0, 0, 255);
      } else {
        final r = a.r.toInt();
        final g = a.g.toInt();
        final bl = a.b.toInt();
        final gray = ((r * 3 + g * 6 + bl) ~/ 10);
        final faded = 190 + (gray * 65 ~/ 255);
        diff.setPixelRgba(x, y, faded, faded, faded, 255);
      }
    }
  }
  final totalPixels = width * height;
  final diffRatio = totalPixels == 0 ? 0.0 : diffPixels / totalPixels;
  final matched = diffRatio <= tolerance;
  return ScreenshotComparison(
    matched: matched,
    diffPixels: diffPixels,
    totalPixels: totalPixels,
    diffRatio: diffRatio,
    reason: matched
        ? ''
        : '差异像素占比 ${(diffRatio * 100).toStringAsFixed(3)}% 超过容差 ${(tolerance * 100).toStringAsFixed(3)}%',
    diffPng: matched ? null : img.encodePng(diff),
  );
}

/// 截取主窗口当前界面（含弹窗与浮层）并保存为 PNG。
///
/// 宿主在根 Widget 外包一层 [RepaintBoundary]（key 用 [boundaryKey]），
/// 这里直接从渲染树取当前帧，不依赖系统录屏权限，也不受窗口遮挡影响。
/// 支持整窗（`all`）、左屏（`left`）、右屏/副屏（`right`）或自定义矩形裁剪。
class AppScreenshotService {
  AppScreenshotService._();

  static final AppScreenshotService instance = AppScreenshotService._();

  final GlobalKey boundaryKey = GlobalKey(
    debugLabel: 'app-screenshot-boundary',
  );

  Future<Map<String, Object?>> capture({
    required Directory dataDirectory,
    String? outputPath,
    double scale = 1.0,
    String region = 'all',
    Rect? regionRect,
    String? baselinePath,
    String? diffPath,
    double tolerance = 0.002,
  }) async {
    final context = boundaryKey.currentContext;
    if (context == null) {
      throw const AppScreenshotException('主窗口尚未挂载，无法截图。');
    }
    final renderObject = context.findRenderObject();
    if (renderObject is! RenderRepaintBoundary) {
      throw const AppScreenshotException('主窗口不是可截图的绘制边界。');
    }
    final devicePixelRatio = View.maybeOf(context)?.devicePixelRatio ?? 1.0;
    if (renderObject.debugNeedsPaint) {
      await _waitUntilPainted(renderObject);
    }
    if (renderObject.debugNeedsPaint) {
      throw const AppScreenshotException('界面正在重绘，请稍后重试。');
    }
    Rect? logicalCrop;
    if (regionRect != null) {
      if (regionRect.width <= 0 || regionRect.height <= 0) {
        throw const AppScreenshotException('截图区域宽高必须大于 0。');
      }
      logicalCrop = regionRect;
    } else if (region != 'all') {
      logicalCrop = _paneLogicalRect(renderObject, region);
    }
    final pixelRatio = (devicePixelRatio * scale).clamp(0.5, 4.0);
    final ui.Image image;
    try {
      image = await renderObject.toImage(pixelRatio: pixelRatio);
    } catch (error) {
      throw AppScreenshotException('截取画面失败：$error');
    }
    try {
      Rect? cropPx;
      if (logicalCrop != null) {
        final bounds = ui.Rect.fromLTWH(
          0,
          0,
          image.width.toDouble(),
          image.height.toDouble(),
        );
        cropPx = ui.Rect.fromLTRB(
          logicalCrop.left * pixelRatio,
          logicalCrop.top * pixelRatio,
          logicalCrop.right * pixelRatio,
          logicalCrop.bottom * pixelRatio,
        ).intersect(bounds);
        if (cropPx.width < 1 || cropPx.height < 1) {
          throw const AppScreenshotException('截图区域超出窗口范围。');
        }
      }
      final bytes = cropPx == null
          ? await _encodePng(image)
          : await _cropToPng(image, cropPx);
      final target = _resolveTarget(
        dataDirectory,
        outputPath,
        _fileTag(region: region, hasRect: regionRect != null),
      );
      await target.parent.create(recursive: true);
      await target.writeAsBytes(bytes, flush: true);
      final width = cropPx == null ? image.width : cropPx.width.round();
      final height = cropPx == null ? image.height : cropPx.height.round();
      final result = <String, Object?>{
        'path': target.path,
        'region': regionRect != null ? 'rect' : region,
        if (logicalCrop != null)
          'cropRect': <String, Object?>{
            'x': logicalCrop.left,
            'y': logicalCrop.top,
            'width': logicalCrop.width,
            'height': logicalCrop.height,
          },
        'width': width,
        'height': height,
        'pixelRatio': pixelRatio,
        'bytes': bytes.length,
        'capturedAt': DateTime.now().toIso8601String(),
      };
      final baseline = baselinePath?.trim();
      if (baseline != null && baseline.isNotEmpty) {
        final baselineFile = File(_resolveRelative(dataDirectory, baseline));
        if (!await baselineFile.exists()) {
          throw AppScreenshotException('基线文件不存在：${baselineFile.path}');
        }
        final comparison = compareScreenshotPng(
          bytes,
          await baselineFile.readAsBytes(),
          tolerance: tolerance,
        );
        result['baseline'] = baselineFile.path;
        result['matched'] = comparison.matched;
        result['diffPixels'] = comparison.diffPixels;
        result['diffRatio'] = comparison.diffRatio;
        result['tolerance'] = tolerance;
        if (comparison.reason.isNotEmpty) {
          result['reason'] = comparison.reason;
        }
        if (comparison.diffPng != null) {
          final diffFile = diffPath?.trim().isNotEmpty == true
              ? File(_resolveRelative(dataDirectory, diffPath!))
              : File(p.setExtension(target.path, '-diff.png'));
          await diffFile.parent.create(recursive: true);
          await diffFile.writeAsBytes(comparison.diffPng!, flush: true);
          result['diffPath'] = diffFile.path;
        }
      }
      return result;
    } finally {
      image.dispose();
    }
  }

  Rect _paneLogicalRect(RenderRepaintBoundary boundary, String region) {
    final key = switch (region) {
      'left' => dualPaneLeftSlotKey,
      'right' => dualPaneRightSlotKey,
      _ => throw AppScreenshotException('未知的截图区域：$region'),
    };
    final paneContext = key.currentContext;
    if (paneContext == null) {
      throw AppScreenshotException(
        region == 'right' ? '当前没有右侧屏：双屏未开启或右栏已关闭。' : '当前没有左侧屏。',
      );
    }
    final paneObject = paneContext.findRenderObject();
    if (paneObject is! RenderBox || !paneObject.hasSize) {
      throw const AppScreenshotException('分栏尚未完成布局，无法截图。');
    }
    final topLeft = paneObject.localToGlobal(Offset.zero, ancestor: boundary);
    return topLeft & paneObject.size;
  }

  Future<Uint8List> _encodePng(ui.Image image) async {
    final byteData = await image.toByteData(format: ui.ImageByteFormat.png);
    if (byteData == null) {
      throw const AppScreenshotException('生成 PNG 失败。');
    }
    return byteData.buffer.asUint8List(
      byteData.offsetInBytes,
      byteData.lengthInBytes,
    );
  }

  Future<Uint8List> _cropToPng(ui.Image image, ui.Rect crop) async {
    final width = crop.width.round().clamp(1, image.width);
    final height = crop.height.round().clamp(1, image.height);
    final recorder = ui.PictureRecorder();
    final canvas = ui.Canvas(recorder);
    canvas.drawImageRect(
      image,
      crop,
      ui.Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
      ui.Paint(),
    );
    final picture = recorder.endRecording();
    final cropped = await picture.toImage(width, height);
    picture.dispose();
    try {
      return await _encodePng(cropped);
    } finally {
      cropped.dispose();
    }
  }

  Future<void> _waitUntilPainted(RenderRepaintBoundary boundary) async {
    for (var attempt = 0; attempt < 8 && boundary.debugNeedsPaint; attempt++) {
      final endOfFrame = SchedulerBinding.instance.endOfFrame;
      SchedulerBinding.instance.scheduleFrame();
      try {
        await endOfFrame.timeout(const Duration(milliseconds: 120));
      } on TimeoutException {
        return;
      }
    }
  }

  String _resolveRelative(Directory dataDirectory, String raw) {
    final trimmed = raw.trim();
    return p.isAbsolute(trimmed)
        ? trimmed
        : p.join(dataDirectory.path, trimmed);
  }

  String _fileTag({required String region, required bool hasRect}) {
    if (hasRect) {
      return 'rect';
    }
    return region == 'all' ? '' : region;
  }

  File _resolveTarget(Directory dataDirectory, String? outputPath, String tag) {
    final trimmed = outputPath?.trim() ?? '';
    if (trimmed.isEmpty) {
      return File(
        p.join(dataDirectory.path, 'screenshots', _defaultFileName(tag)),
      );
    }
    var resolved = p.isAbsolute(trimmed)
        ? trimmed
        : p.join(dataDirectory.path, trimmed);
    final looksLikeDirectory =
        trimmed.endsWith('/') ||
        trimmed.endsWith('\\') ||
        Directory(resolved).existsSync() ||
        p.extension(resolved).isEmpty;
    if (looksLikeDirectory) {
      resolved = p.join(resolved, _defaultFileName(tag));
    }
    return File(resolved);
  }

  String _defaultFileName(String tag) {
    final now = DateTime.now();
    String two(int value) => value.toString().padLeft(2, '0');
    String three(int value) => value.toString().padLeft(3, '0');
    final stamp =
        '${now.year}${two(now.month)}${two(now.day)}-'
        '${two(now.hour)}${two(now.minute)}${two(now.second)}-'
        '${three(now.millisecond)}';
    final prefix = tag.isEmpty ? 'screenshot' : 'screenshot-$tag';
    return '$prefix-$stamp.png';
  }
}
