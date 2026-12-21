import 'dart:async';
import 'dart:ffi';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:win32/win32.dart';
import 'package:window_manager/window_manager.dart';

import '../core/app_logger.dart';

/// 截图失败：平台不支持、系统没授权，或取屏幕画面失败。
class ScreenCaptureException implements Exception {
  const ScreenCaptureException(this.message);

  /// 直接展示给用户的说明（成句，带句号）。
  final String message;

  @override
  String toString() => message;
}

/// 一次全屏截图会话：窗口已隐藏、画面已抓好，等界面层把选区浮层铺上去。
///
/// 由 [ScreenCaptureService.beginOverlayCapture] 创建；调用方应在窗口仍隐藏时
/// 先推入选区界面，再 [reveal]，结束时务必 [close] 恢复窗口。
abstract class ScreenshotOverlaySession {
  /// 抓到的整屏画面（多显示器为拼起来的虚拟桌面）。
  ui.Image get image;

  /// 把窗口铺成覆盖屏幕的无边框置顶窗口并显示。
  Future<void> reveal();

  /// 恢复截图前的窗口位置、大小、标题栏与置顶状态；重复调用无副作用。
  Future<void> close();
}

/// 屏幕截图。
///
/// Windows 走 GDI（`BitBlt` 整块虚拟桌面），macOS 走系统自带的
/// `screencapture`；两者都返回已解码的 [ui.Image]，裁切、编码由调用方决定。
///
/// 截图前会先把应用窗口隐藏，避免自己挡住要截的内容；拿完画面立即恢复。
/// QQ 风格的整屏选区用 [beginOverlayCapture]（界面见 `screenshot_overlay.dart`）。
class ScreenCaptureService {
  const ScreenCaptureService({this.platformOverride});

  /// 仅测试用：固定平台，避免在测试机上真的去截屏。
  final TargetPlatform? platformOverride;

  TargetPlatform get _platform => platformOverride ?? defaultTargetPlatform;

  /// 当前系统是否支持截图。
  bool get isSupported =>
      _platform == TargetPlatform.windows || _platform == TargetPlatform.macOS;

  /// 阶段耗时埋点。
  ///
  /// 截图链路横跨窗口操作、GDI 抓屏、PNG 编码和资料库入库，
  /// 以前只有「导入完成」一条日志，出问题时无法判断卡在哪一段。
  /// 排查「点了截图很久没反应」时看这组 `ScreenCapture` 日志。
  static void _logStage(String stage, Stopwatch watch) {
    AppLogger.instance.debug(
      'ScreenCapture',
      '阶段 $stage 耗时 ${watch.elapsedMilliseconds} ms',
    );
  }

  /// 截一张整屏（Windows 为所有显示器拼成的虚拟桌面，macOS 为系统默认范围）。
  ///
  /// [hideWindow] 为真时先隐藏本应用窗口，截完再恢复并重新聚焦。
  Future<ui.Image> capture({bool hideWindow = true}) async {
    if (!isSupported) {
      throw const ScreenCaptureException('当前系统还不支持截图。');
    }
    if (hideWindow) {
      final hideWatch = Stopwatch()..start();
      try {
        await windowManager.hide();
      } catch (error) {
        AppLogger.instance.warn('ScreenCapture', '截图前隐藏窗口失败', error: error);
        throw const ScreenCaptureException('隐藏主窗口失败，截图已取消。');
      }
      // 等窗口真的从画面上撤走，否则截进来的还是自己。
      await _waitUntilHidden();
      _logStage('隐藏窗口', hideWatch);
    }
    final captureWatch = Stopwatch()..start();
    try {
      final image = await switch (_platform) {
        TargetPlatform.windows => _captureWindows(),
        TargetPlatform.macOS => _captureMacos(),
        _ => throw const ScreenCaptureException('当前系统还不支持截图。'),
      };
      _logStage('抓屏并解码', captureWatch);
      return image;
    } finally {
      if (hideWindow) {
        final restoreWatch = Stopwatch()..start();
        await _restoreWindow();
        _logStage('恢复窗口', restoreWatch);
      }
    }
  }

  /// 等窗口真的从画面上撤走，否则截进来的还是自己。
  ///
  /// 以前是固定等 280ms，多数机器上窗口几十毫秒就没了，剩下的是净等待；
  /// 这里改成轮询可见性，窗口一隐藏就继续，最多等 [timeout]。
  Future<void> _waitUntilHidden({
    Duration timeout = const Duration(milliseconds: 280),
  }) async {
    final start = DateTime.now();
    final deadline = start.add(timeout);
    while (true) {
      try {
        if (!await windowManager.isVisible()) {
          break;
        }
      } catch (_) {
        // 读不到可见性就当已经隐藏，别因为探测失败把截图卡死。
        break;
      }
      if (!DateTime.now().isBefore(deadline)) {
        break;
      }
      await Future<void>.delayed(const Duration(milliseconds: 16));
    }
    // 给系统的隐藏动画留一点时间，避免截到窗口残影。
    final elapsed = DateTime.now().difference(start);
    const minimum = Duration(milliseconds: 60);
    if (elapsed < minimum) {
      await Future<void>.delayed(minimum - elapsed);
    }
  }

  /// 开始一次 QQ 风格的整屏截图：隐藏窗口 → 抓屏 → 把窗口铺满虚拟桌面。
  ///
  /// 此时窗口仍保持隐藏，调用方应先把选区浮层推上界面，再
  /// [ScreenshotOverlaySession.reveal]；结束后 [ScreenshotOverlaySession.close]。
  Future<ScreenshotOverlaySession> beginOverlayCapture() async {
    if (!isSupported) {
      throw const ScreenCaptureException('当前系统还不支持截图。');
    }
    final hideWatch = Stopwatch()..start();
    final restore = await _hideForOverlay();
    _logStage('隐藏窗口并记住状态', hideWatch);
    try {
      final image = await capture(hideWindow: false);
      final overlayWatch = Stopwatch()..start();
      await _enterOverlayWindow();
      _logStage('铺满虚拟桌面', overlayWatch);
      return _WindowScreenshotOverlaySession(image: image, restore: restore);
    } catch (_) {
      await restore.restore();
      rethrow;
    }
  }

  /// 隐藏窗口并记住原始状态；失败时尽量把窗口恢复回去。
  Future<_WindowRestoreState> _hideForOverlay() async {
    late final ui.Rect bounds;
    late final bool maximized;
    late final bool fullScreen;
    late final bool alwaysOnTop;
    try {
      bounds = await windowManager.getBounds();
      maximized = await windowManager.isMaximized();
      fullScreen = await windowManager.isFullScreen();
      alwaysOnTop = await windowManager.isAlwaysOnTop();
      await windowManager.hide();
      if (maximized) {
        await windowManager.unmaximize();
      }
      if (fullScreen) {
        await windowManager.setFullScreen(false);
      }
    } catch (error) {
      AppLogger.instance.warn('ScreenCapture', '截图前隐藏窗口失败', error: error);
      try {
        await windowManager.show();
      } catch (_) {
        // 窗口都显示不出来时只能把原始错误抛给用户。
      }
      throw const ScreenCaptureException('隐藏主窗口失败，截图已取消。');
    }
    // 等窗口真的从画面上撤走，否则截进来的还是自己。
    await _waitUntilHidden();
    return _WindowRestoreState(
      bounds: bounds,
      maximized: maximized,
      fullScreen: fullScreen,
      alwaysOnTop: alwaysOnTop,
    );
  }

  /// 把隐藏中的窗口铺成覆盖整个虚拟桌面的无边框置顶窗口。
  Future<void> _enterOverlayWindow() async {
    try {
      await windowManager.setAsFrameless();
      await windowManager.setAlwaysOnTop(true);
      if (_platform == TargetPlatform.windows) {
        final x = GetSystemMetrics(SM_XVIRTUALSCREEN);
        final y = GetSystemMetrics(SM_YVIRTUALSCREEN);
        final width = GetSystemMetrics(SM_CXVIRTUALSCREEN);
        final height = GetSystemMetrics(SM_CYVIRTUALSCREEN);
        if (width <= 0 || height <= 0) {
          throw const ScreenCaptureException('读不到屏幕尺寸，截图失败。');
        }
        // 直接用物理像素铺满，绕开逻辑像素换算，混合 DPI 的多屏也不会差 1 像素。
        //
        // 这里刻意不带 SWP_SHOWWINDOW：窗口保持隐藏，等选区浮层画好再显示，
        // 否则会先闪出一屏铺满全屏的资料库页面（那一帧的整屏重排重绘很贵）。
        final hwnd = await windowManager.getId();
        final placed = SetWindowPos(hwnd, HWND_TOPMOST, x, y, width, height, 0);
        if (placed == 0) {
          throw const ScreenCaptureException('调整截图窗口失败。');
        }
        return;
      }
      final dpr = windowManager.getDevicePixelRatio();
      if (dpr <= 0) {
        throw const ScreenCaptureException('读不到屏幕缩放比例，截图失败。');
      }
      final displays = ui.PlatformDispatcher.instance.displays;
      if (displays.isEmpty) {
        throw const ScreenCaptureException('读不到屏幕尺寸，截图失败。');
      }
      await windowManager.setBounds(
        ui.Rect.fromLTWH(
          0,
          0,
          displays.first.size.width / dpr,
          displays.first.size.height / dpr,
        ),
      );
    } on ScreenCaptureException {
      rethrow;
    } catch (error) {
      AppLogger.instance.warn('ScreenCapture', '进入截图模式失败', error: error);
      throw const ScreenCaptureException('进入截图模式失败，请重试。');
    }
  }

  /// 恢复窗口失败不能盖掉真正的截图错误（例如应用正在退出）。
  Future<void> _restoreWindow() async {
    try {
      await windowManager.show();
      await windowManager.focus();
    } catch (error) {
      AppLogger.instance.warn('ScreenCapture', '截图后恢复窗口失败', error: error);
    }
  }

  // ---------------------------------------------------------------------------
  // Windows：GDI 抓虚拟桌面
  // ---------------------------------------------------------------------------

  Future<ui.Image> _captureWindows() async {
    final x = GetSystemMetrics(SM_XVIRTUALSCREEN);
    final y = GetSystemMetrics(SM_YVIRTUALSCREEN);
    final width = GetSystemMetrics(SM_CXVIRTUALSCREEN);
    final height = GetSystemMetrics(SM_CYVIRTUALSCREEN);
    if (width <= 0 || height <= 0) {
      throw const ScreenCaptureException('读不到屏幕尺寸，截图失败。');
    }

    final screenDc = GetDC(0);
    if (screenDc == 0) {
      throw const ScreenCaptureException('拿不到屏幕句柄，截图失败。');
    }
    final memoryDc = CreateCompatibleDC(screenDc);
    final header = calloc<BITMAPINFO>();
    final bits = calloc<Pointer>();
    var bitmap = 0;
    var previous = 0;
    try {
      if (memoryDc == 0) {
        throw const ScreenCaptureException('创建截图画布失败。');
      }
      // 负高度表示自上而下的 DIB，取到的像素序直接是 BGRA，不用再翻转。
      header.ref.bmiHeader
        ..biSize = sizeOf<BITMAPINFOHEADER>()
        ..biWidth = width
        ..biHeight = -height
        ..biPlanes = 1
        ..biBitCount = 32
        ..biCompression = _biRgb
        ..biSizeImage = width * height * 4;
      bitmap = CreateDIBSection(screenDc, header, DIB_RGB_COLORS, bits, 0, 0);
      if (bitmap == 0) {
        throw const ScreenCaptureException('创建截图位图失败。');
      }
      previous = SelectObject(memoryDc, bitmap);
      // CAPTUREBLT 一起带上分层窗口，否则部分弹窗会漏掉。
      final copied = BitBlt(
        memoryDc,
        0,
        0,
        width,
        height,
        screenDc,
        x,
        y,
        SRCCOPY | CAPTUREBLT,
      );
      if (copied == 0) {
        throw const ScreenCaptureException('拷贝屏幕画面失败。');
      }
      final pixels = bits.value.cast<Uint8>();
      final bytes = Uint8List.fromList(pixels.asTypedList(width * height * 4));
      return await _decodeBgra(bytes, width, height);
    } finally {
      if (memoryDc != 0) {
        if (previous != 0) {
          SelectObject(memoryDc, previous);
        }
        DeleteDC(memoryDc);
      }
      if (bitmap != 0) {
        DeleteObject(bitmap);
      }
      ReleaseDC(0, screenDc);
      calloc.free(header);
      calloc.free(bits);
    }
  }

  // ---------------------------------------------------------------------------
  // macOS：系统 screencapture
  // ---------------------------------------------------------------------------

  Future<ui.Image> _captureMacos() async {
    _ensureMacosPermission();
    final directory = await Directory.systemTemp.createTemp('dobuilder-shot-');
    final file = File(p.join(directory.path, 'screen.png'));
    try {
      final result = await Process.run('/usr/sbin/screencapture', [
        '-x',
        '-t',
        'png',
        file.path,
      ]);
      if (result.exitCode != 0 || !await file.exists()) {
        final stderr = result.stderr.toString().trim();
        throw ScreenCaptureException(
          stderr.isEmpty ? '系统截图命令执行失败。' : '系统截图命令执行失败：$stderr',
        );
      }
      final bytes = await file.readAsBytes();
      if (bytes.isEmpty) {
        throw const ScreenCaptureException('系统截图命令没有产出画面。');
      }
      return await _decodePng(bytes);
    } finally {
      if (await directory.exists()) {
        await directory.delete(recursive: true);
      }
    }
  }

  /// 没授权时 macOS 会静默截出黑屏，所以先查一次，并把系统授权弹窗调起来。
  void _ensureMacosPermission() {
    try {
      final coreGraphics = DynamicLibrary.open(
        '/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics',
      );
      final preflight = coreGraphics
          .lookupFunction<Int32 Function(), int Function()>(
            'CGPreflightScreenCaptureAccess',
          );
      if (preflight() != 0) {
        return;
      }
      coreGraphics.lookupFunction<Int32 Function(), int Function()>(
        'CGRequestScreenCaptureAccess',
      )();
      throw const ScreenCaptureException(
        '截图需要「屏幕录制」权限：到系统设置 → 隐私与安全性 → 屏幕录制里勾选 DoBuilder Agent，然后重试。',
      );
    } on ScreenCaptureException {
      rethrow;
    } catch (error) {
      // 老系统没有这两个符号，交给 screencapture 自己弹授权。
      AppLogger.instance.warn(
        'ScreenCapture',
        '读取屏幕录制权限失败，按已授权继续',
        error: error,
      );
    }
  }

  // ---------------------------------------------------------------------------
  // 解码
  // ---------------------------------------------------------------------------

  Future<ui.Image> _decodeBgra(Uint8List bytes, int width, int height) async {
    final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
    final descriptor = ui.ImageDescriptor.raw(
      buffer,
      width: width,
      height: height,
      pixelFormat: ui.PixelFormat.bgra8888,
      rowBytes: width * 4,
    );
    final codec = await descriptor.instantiateCodec();
    try {
      final frame = await codec.getNextFrame();
      return frame.image;
    } finally {
      codec.dispose();
      descriptor.dispose();
      buffer.dispose();
    }
  }

  Future<ui.Image> _decodePng(Uint8List bytes) async {
    final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
    final descriptor = await ui.ImageDescriptor.encoded(buffer);
    final codec = await descriptor.instantiateCodec();
    try {
      final frame = await codec.getNextFrame();
      return frame.image;
    } finally {
      codec.dispose();
      descriptor.dispose();
      buffer.dispose();
    }
  }

  // ---------------------------------------------------------------------------
  // 复制到剪贴板
  // ---------------------------------------------------------------------------

  /// 把 PNG 图片放进系统剪贴板。
  ///
  /// Windows 同时写 `PNG` 和 `CF_DIB` 两种格式，聊天软件、Office、画图都能粘贴；
  /// macOS 交给系统脚本写剪贴板。
  Future<void> copyPngToClipboard(Uint8List png) async {
    switch (_platform) {
      case TargetPlatform.windows:
        final image = await _decodePng(png);
        try {
          final data = await image.toByteData(
            format: ui.ImageByteFormat.rawRgba,
          );
          if (data == null) {
            throw const ScreenCaptureException('读取截图像素失败。');
          }
          _copyToWindowsClipboard(
            rgba: data.buffer.asUint8List(
              data.offsetInBytes,
              data.lengthInBytes,
            ),
            png: png,
            width: image.width,
            height: image.height,
          );
        } finally {
          image.dispose();
        }
      case TargetPlatform.macOS:
        await _copyToMacosClipboard(png);
      default:
        throw const ScreenCaptureException('当前系统还不支持复制截图。');
    }
  }
}

// -----------------------------------------------------------------------------
// 全屏截图会话
// -----------------------------------------------------------------------------

/// 截图前的窗口状态，结束后原样恢复。
class _WindowRestoreState {
  const _WindowRestoreState({
    required this.bounds,
    required this.maximized,
    required this.fullScreen,
    required this.alwaysOnTop,
  });

  final ui.Rect bounds;
  final bool maximized;
  final bool fullScreen;
  final bool alwaysOnTop;

  Future<void> restore() async {
    try {
      await windowManager.setAlwaysOnTop(alwaysOnTop);
      await windowManager.setTitleBarStyle(TitleBarStyle.normal);
      await windowManager.setBounds(bounds);
      if (fullScreen) {
        await windowManager.setFullScreen(true);
      }
      if (maximized) {
        await windowManager.maximize();
      }
      await windowManager.show();
      await windowManager.focus();
    } catch (error) {
      // 恢复失败不能盖掉真正的截图结果（例如应用正在退出）。
      AppLogger.instance.warn('ScreenCapture', '截图后恢复窗口失败', error: error);
    }
  }
}

class _WindowScreenshotOverlaySession implements ScreenshotOverlaySession {
  _WindowScreenshotOverlaySession({required this.image, required this.restore});

  @override
  final ui.Image image;

  final _WindowRestoreState restore;
  bool _closed = false;

  @override
  Future<void> reveal() async {
    final watch = Stopwatch()..start();
    try {
      await windowManager.show();
      await windowManager.focus();
    } catch (error) {
      AppLogger.instance.warn('ScreenCapture', '显示截图浮层失败', error: error);
    }
    ScreenCaptureService._logStage('显示浮层窗口', watch);
  }

  @override
  Future<void> close() async {
    if (_closed) {
      return;
    }
    _closed = true;
    final watch = Stopwatch()..start();
    await restore.restore();
    ScreenCaptureService._logStage('恢复原窗口', watch);
  }
}

// -----------------------------------------------------------------------------
// Windows / macOS 剪贴板
// -----------------------------------------------------------------------------

void _copyToWindowsClipboard({
  required Uint8List rgba,
  required Uint8List png,
  required int width,
  required int height,
}) {
  if (OpenClipboard(0) == 0) {
    throw const ScreenCaptureException('打开剪贴板失败，请重试。');
  }
  try {
    if (EmptyClipboard() == 0) {
      throw const ScreenCaptureException('清空剪贴板失败，请重试。');
    }
    _setClipboardBytes(CF_DIB, _buildDib(rgba, width, height));
    final formatName = 'PNG'.toNativeUtf16();
    try {
      final pngFormat = RegisterClipboardFormat(formatName);
      if (pngFormat != 0) {
        _setClipboardBytes(pngFormat, png);
      }
    } finally {
      calloc.free(formatName);
    }
  } finally {
    CloseClipboard();
  }
}

/// 往剪贴板写一段字节；成功后内存归系统所有，不再由我们释放。
void _setClipboardBytes(int format, Uint8List bytes) {
  final handle = GlobalAlloc(GMEM_MOVEABLE, bytes.length);
  if (handle == nullptr) {
    throw const ScreenCaptureException('申请剪贴板内存失败。');
  }
  final pointer = GlobalLock(handle);
  if (pointer == nullptr) {
    GlobalFree(handle);
    throw const ScreenCaptureException('锁定剪贴板内存失败。');
  }
  pointer.cast<Uint8>().asTypedList(bytes.length).setAll(0, bytes);
  GlobalUnlock(handle);
  if (SetClipboardData(format, handle.address) == 0) {
    GlobalFree(handle);
    throw const ScreenCaptureException('写入剪贴板失败。');
  }
}

/// 把 RGBA 像素打包成 32 位 `CF_DIB`（BITMAPINFOHEADER + 自下而上的 BGRA）。
Uint8List _buildDib(Uint8List rgba, int width, int height) {
  const headerSize = 40;
  final stride = width * 4;
  final bytes = Uint8List(headerSize + stride * height);
  final data = ByteData.sublistView(bytes);
  data.setUint32(0, headerSize, Endian.little); // biSize
  data.setInt32(4, width, Endian.little); // biWidth
  data.setInt32(8, height, Endian.little); // biHeight：正数表示自下而上
  data.setUint16(12, 1, Endian.little); // biPlanes
  data.setUint16(14, 32, Endian.little); // biBitCount
  data.setUint32(16, 0, Endian.little); // biCompression = BI_RGB
  data.setUint32(20, stride * height, Endian.little); // biSizeImage
  // 按 32 位整块读写：比逐字节循环快一个量级，整屏 2560×1440 约 12ms。
  final sourceBytes = rgba.offsetInBytes % 4 == 0
      ? rgba
      : Uint8List.fromList(rgba);
  final source = sourceBytes.buffer.asUint32List(
    sourceBytes.offsetInBytes,
    width * height,
  );
  final target = bytes.buffer.asUint32List(
    bytes.offsetInBytes + headerSize,
    width * height,
  );
  for (var y = 0; y < height; y++) {
    final sourceRow = (height - 1 - y) * width;
    final targetRow = y * width;
    for (var x = 0; x < width; x++) {
      final pixel = source[sourceRow + x];
      // 小端序下 R 在最低字节、B 在第三字节；交换 R/B 并把 alpha 写满
      // （截图不透明）。
      target[targetRow + x] =
          (pixel & 0xFF00FF00) |
          ((pixel & 0x00FF) << 16) |
          ((pixel >> 16) & 0x00FF) |
          0xFF000000;
    }
  }
  return bytes;
}

Future<void> _copyToMacosClipboard(Uint8List png) async {
  final directory = await Directory.systemTemp.createTemp('dobuilder-clip-');
  final file = File(p.join(directory.path, 'screenshot.png'));
  try {
    await file.writeAsBytes(png, flush: true);
    final escaped = file.path.replaceAll(r'\', r'\\').replaceAll('"', r'\"');
    final result = await Process.run('osascript', [
      '-e',
      'set the clipboard to (read (POSIX file "$escaped") as «class PNGf»)',
    ]);
    if (result.exitCode != 0) {
      final stderr = result.stderr.toString().trim();
      throw ScreenCaptureException(
        stderr.isEmpty ? '复制到剪贴板失败。' : '复制到剪贴板失败：$stderr',
      );
    }
  } finally {
    if (await directory.exists()) {
      await directory.delete(recursive: true);
    }
  }
}

/// 截图落盘时用的文件名：`截图 2026-12-12 09.05.03.png`。
///
/// 用 `:` 在 Windows 上是非法字符，所以时间用点分隔。
String screenshotFileName(DateTime at) {
  String two(int value) => value.toString().padLeft(2, '0');
  final date = '${at.year}-${two(at.month)}-${two(at.day)}';
  final time = '${two(at.hour)}.${two(at.minute)}.${two(at.second)}';
  return '截图 $date $time.png';
}

/// 把整屏图裁成 [crop]（原图像素坐标）并编码成 PNG；不给 [crop] 就整张。
Future<Uint8List> encodeScreenshotPng(ui.Image image, {ui.Rect? crop}) async {
  final source =
      crop ??
      ui.Rect.fromLTWH(0, 0, image.width.toDouble(), image.height.toDouble());
  final width = math.max(1, math.min(image.width, source.width.round()));
  final height = math.max(1, math.min(image.height, source.height.round()));
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder);
  canvas.drawImageRect(
    image,
    source,
    ui.Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
    ui.Paint(),
  );
  final picture = recorder.endRecording();
  final cropped = await picture.toImage(width, height);
  picture.dispose();
  try {
    final data = await cropped.toByteData(format: ui.ImageByteFormat.png);
    if (data == null) {
      throw const ScreenCaptureException('生成截图文件失败。');
    }
    return data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
  } finally {
    cropped.dispose();
  }
}

/// `BI_RGB`：win32 里没有导出这个常量名，值固定为 0。
const int _biRgb = 0;
