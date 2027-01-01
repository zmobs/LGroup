import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import '../core/app_feedback.dart';
import '../core/app_logger.dart';
import '../models/library_item.dart';
import '../widgets/screenshot_overlay.dart';
import 'library_service.dart';
import 'screen_capture_service.dart';

/// 一次截图入库流程的结果状态。
enum ScreenshotFlowStatus {
  /// 用户取消了选区浮层。
  cancelled,

  /// 截图已复制到剪贴板。
  copied,

  /// 截图已保存进资料库。
  saved,

  /// 截图与资料库已有内容重复，没有新增条目。
  duplicate,

  /// 截图或入库失败（原因已提示给用户）。
  failed,
}

/// 截图入库流程的结果。
class ScreenshotFlowResult {
  const ScreenshotFlowResult(this.status, {this.importResult});

  final ScreenshotFlowStatus status;
  final LibraryImportResult? importResult;

  bool get savedToLibrary =>
      status == ScreenshotFlowStatus.saved ||
      status == ScreenshotFlowStatus.duplicate;
}

/// 截整屏 → 全屏浮层框选 → 存进资料库 [folderId]（为空时进默认位置）或复制到剪贴板。
///
/// 截完的临时文件只用来走现有的导入链路（复制进对象库、按后缀归桶、
/// 内容去重），导入后立刻删掉，资料库里留下的是副本。
///
/// 提示文案与失败日志都在这里统一给出；调用方只根据返回状态刷新界面。
Future<ScreenshotFlowResult> captureScreenshotToLibrary({
  required BuildContext context,
  required ScreenCaptureService screenCapture,
  required LibraryService library,
  String? folderId,
  String logTag = 'Library',
}) async {
  Directory? tempDirectory;
  ScreenshotOverlaySession? session;
  final totalWatch = Stopwatch()..start();
  try {
    session = await screenCapture.beginOverlayCapture();
    final image = session.image;
    if (!context.mounted) {
      return const ScreenshotFlowResult(ScreenshotFlowStatus.cancelled);
    }
    final overlay = showScreenshotOverlay(context, image: image);
    // 先把选区浮层画出来，再显示已经铺满屏幕的窗口，避免闪一下资料库页面。
    await WidgetsBinding.instance.endOfFrame.timeout(
      const Duration(milliseconds: 120),
      onTimeout: () {},
    );
    await session.reveal();
    AppLogger.instance.debug(
      logTag,
      '点击到浮层可用耗时 ${totalWatch.elapsedMilliseconds} ms',
    );
    final result = await overlay;
    // 浮层一关就把窗口恢复成正常大小，后面的编码、入库都在正常界面上进行。
    await session.close();
    if (result == null) {
      return const ScreenshotFlowResult(ScreenshotFlowStatus.cancelled);
    }
    final encodeWatch = Stopwatch()..start();
    final png = await encodeScreenshotPng(image, crop: result.crop);
    AppLogger.instance.debug(
      logTag,
      '截图编码 PNG 耗时 ${encodeWatch.elapsedMilliseconds} ms',
    );
    if (!context.mounted) {
      return const ScreenshotFlowResult(ScreenshotFlowStatus.cancelled);
    }
    if (result.action == ScreenshotOverlayAction.copy) {
      final copyWatch = Stopwatch()..start();
      await screenCapture.copyPngToClipboard(png);
      AppLogger.instance.debug(
        logTag,
        '截图写剪贴板耗时 ${copyWatch.elapsedMilliseconds} ms',
      );
      if (context.mounted) {
        context.showAppMessage('已复制截图到剪贴板');
      }
      return const ScreenshotFlowResult(ScreenshotFlowStatus.copied);
    }
    tempDirectory = await Directory.systemTemp.createTemp('dobuilder-shot-');
    final file = File(
      p.join(tempDirectory.path, screenshotFileName(DateTime.now())),
    );
    await file.writeAsBytes(png, flush: true);
    final importWatch = Stopwatch()..start();
    final imported = await library.importPaths([file.path], folderId: folderId);
    AppLogger.instance.debug(
      logTag,
      '截图入库耗时 ${importWatch.elapsedMilliseconds} ms',
    );
    if (imported.added > 0) {
      if (context.mounted) {
        context.showAppMessage('已保存到资料库：${_bucketSummary(imported.items)}');
      }
      return ScreenshotFlowResult(
        ScreenshotFlowStatus.saved,
        importResult: imported,
      );
    }
    if (imported.duplicates > 0) {
      if (context.mounted) {
        context.showAppMessage('这张截图已经在资料库里，没有重复保存');
      }
      return ScreenshotFlowResult(
        ScreenshotFlowStatus.duplicate,
        importResult: imported,
      );
    }
    if (imported.failed > 0) {
      if (context.mounted) {
        context.showAppError('截图保存失败，详见运行日志');
      }
      return ScreenshotFlowResult(
        ScreenshotFlowStatus.failed,
        importResult: imported,
      );
    }
    if (context.mounted) {
      context.showAppMessage(imported.summaryText);
    }
    return ScreenshotFlowResult(
      ScreenshotFlowStatus.failed,
      importResult: imported,
    );
  } on ScreenCaptureException catch (error, stackTrace) {
    AppLogger.instance.warn(
      'ScreenCapture',
      '截图失败',
      error: error,
      stackTrace: stackTrace,
    );
    if (context.mounted) {
      context.showAppError(error.message);
    }
    return const ScreenshotFlowResult(ScreenshotFlowStatus.failed);
  } catch (error, stackTrace) {
    AppLogger.instance.error(
      logTag,
      '截图保存失败',
      error: error,
      stackTrace: stackTrace,
    );
    if (context.mounted) {
      context.showAppError('截图保存失败：$error');
    }
    return const ScreenshotFlowResult(ScreenshotFlowStatus.failed);
  } finally {
    await session?.close();
    if (session != null) {
      // 等浮层那一帧彻底卸载后再释放图片，避免绘制到已释放的图。
      await WidgetsBinding.instance.endOfFrame;
      session.image.dispose();
    }
    if (tempDirectory != null) {
      try {
        if (await tempDirectory.exists()) {
          await tempDirectory.delete(recursive: true);
        }
      } catch (error) {
        AppLogger.instance.warn('ScreenCapture', '清理截图临时目录失败', error: error);
      }
    }
  }
}

String _bucketSummary(List<LibraryItem> items) {
  final counts = <String, int>{};
  for (final item in items) {
    final label = item.bucket.label;
    counts[label] = (counts[label] ?? 0) + 1;
  }
  return counts.entries.map((entry) => '${entry.key} ${entry.value}').join('、');
}
