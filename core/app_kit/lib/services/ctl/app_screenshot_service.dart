import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';
import 'package:path/path.dart' as p;

import '../../widgets/dual_pane_keys.dart';

class AppScreenshotException implements Exception {
  const AppScreenshotException(this.message);

  final String message;

  @override
  String toString() => message;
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
      return <String, Object?>{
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
