import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:ffi/ffi.dart';
import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;
import 'package:win32/win32.dart';

import '../../core/app_logger.dart';

/// 资料库的缩略图来源。
///
/// 图片由 Flutter 自己解码（网格里直接 `Image.file`），这里只负责视频等
/// 容器格式：Windows 走资源管理器同款的 Shell 缩略图（`IShellItemImageFactory`），
/// macOS 走 QuickLook（`qlmanage`），其它平台返回 null，由界面回退成类型图标。
///
/// 结果按「绝对路径 + 修改时间 + 尺寸」做磁盘缓存，存在
/// `<数据目录>/library/thumbs/`，同一条目只生成一次；内存里再缓存一份，
/// 滚动时不会反复请求系统。
class LibraryThumbnailService {
  LibraryThumbnailService({required this.dataDirectory, this.size = 512});

  final Directory dataDirectory;

  /// 请求的缩略图边长（像素）。
  final int size;

  static const String _tag = 'LibraryThumb';

  final Map<String, Future<Uint8List?>> _inflight =
      <String, Future<Uint8List?>>{};
  final Map<String, Uint8List?> _memory = <String, Uint8List?>{};

  Directory get _cacheDir =>
      Directory(p.join(dataDirectory.path, 'library', 'thumbs'));

  String _cacheKeyFor(String path, FileStat stat) {
    final stamp = stat.modified.millisecondsSinceEpoch;
    return sha256.convert(utf8.encode('$path|$stamp|$size')).toString();
  }

  /// 取某个文件的系统缩略图；没有可用缩略图时返回 null。
  Future<Uint8List?> thumbnailFor(String path) async {
    if (!Platform.isWindows && !Platform.isMacOS) {
      return null;
    }
    final stat = await File(path).stat();
    if (stat.type == FileSystemEntityType.notFound) {
      return null;
    }
    final key = _cacheKeyFor(path, stat);
    if (_memory.containsKey(key)) {
      return _memory[key];
    }
    final pending = _inflight[key];
    if (pending != null) {
      return pending;
    }
    final future = _loadOrCreate(key, path);
    _inflight[key] = future;
    try {
      final bytes = await future;
      _memory[key] = bytes;
      return bytes;
    } finally {
      unawaited(_inflight.remove(key));
    }
  }

  Future<Uint8List?> _loadOrCreate(String key, String path) async {
    final cacheFile = File(
      p.join(_cacheDir.path, key.substring(0, 2), '$key.png'),
    );
    try {
      if (await cacheFile.exists()) {
        final cached = await cacheFile.readAsBytes();
        if (cached.isNotEmpty) {
          return cached;
        }
      }
    } catch (error) {
      AppLogger.instance.debug(_tag, '读取缩略图缓存失败：$error');
    }
    final bytes = await _generate(path);
    if (bytes == null || bytes.isEmpty) {
      return null;
    }
    try {
      await cacheFile.parent.create(recursive: true);
      final temp = File('${cacheFile.path}.tmp');
      await temp.writeAsBytes(bytes, flush: true);
      await temp.rename(cacheFile.path);
    } catch (error) {
      AppLogger.instance.debug(_tag, '写入缩略图缓存失败：$error');
    }
    return bytes;
  }

  Future<Uint8List?> _generate(String path) async {
    final targetPath = path;
    final targetSize = size;
    try {
      if (Platform.isWindows) {
        return await Isolate.run(
          () => _windowsThumbnail(targetPath, targetSize),
        );
      }
      if (Platform.isMacOS) {
        return await _macThumbnail(targetPath, targetSize);
      }
    } catch (error, stackTrace) {
      AppLogger.instance.warn(
        _tag,
        '生成缩略图失败：$error',
        error: error,
        stackTrace: stackTrace,
      );
    }
    return null;
  }
}

/// macOS 用 QuickLook 生成缩略图；产物是 `<临时目录>/<文件名>.png`。
Future<Uint8List?> _macThumbnail(String path, int size) async {
  final tempDir = await Directory.systemTemp.createTemp('lgroup_thumb_');
  try {
    final result = await Process.run('/usr/bin/qlmanage', <String>[
      '-t',
      '-s',
      '$size',
      '-o',
      tempDir.path,
      path,
    ]);
    if (result.exitCode != 0) {
      return null;
    }
    final output = File(p.join(tempDir.path, '${p.basename(path)}.png'));
    if (!await output.exists()) {
      return null;
    }
    return await output.readAsBytes();
  } finally {
    try {
      await tempDir.delete(recursive: true);
    } catch (_) {
      // 临时目录清理失败不影响缩略图本身。
    }
  }
}

/// Windows Shell 缩略图：HBITMAP → 32 位 BGRA → PNG。
///
/// 必须在支持 COM 的线程上执行；这里每次调用自行初始化/反初始化，
/// 由调用方放进独立 isolate，避免阻塞界面。
Uint8List? _windowsThumbnail(String path, int size) {
  final initResult = CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);
  final shouldUninitialize = initResult >= 0;
  final pathPtr = path.toNativeUtf16();
  final riidPtr = Guid.parse(IID_IShellItemImageFactory).toNativeGUID();
  final factoryPtr = calloc<Pointer<COMObject>>();
  final hbmPtr = calloc<IntPtr>();
  Pointer<BITMAPINFO>? info;
  Pointer<Uint8>? pixels;
  int hdc = 0;
  int hbm = 0;
  try {
    final createResult = SHCreateItemFromParsingName(
      pathPtr,
      nullptr,
      riidPtr,
      factoryPtr.cast(),
    );
    if (FAILED(createResult)) {
      return null;
    }
    final imageResult = _shellGetImage(factoryPtr.value, size, hbmPtr);
    if (FAILED(imageResult)) {
      return null;
    }
    hbm = hbmPtr.value;
    if (hbm == 0) {
      return null;
    }
    final bitmap = calloc<BITMAP>();
    try {
      if (GetObject(hbm, sizeOf<BITMAP>(), bitmap.cast()) == 0) {
        return null;
      }
      final width = bitmap.ref.bmWidth;
      final height = bitmap.ref.bmHeight;
      if (width <= 0 || height <= 0) {
        return null;
      }
      final stride = width * 4;
      info = calloc<BITMAPINFO>();
      info.ref.bmiHeader
        ..biSize = sizeOf<BITMAPINFOHEADER>()
        ..biWidth = width
        ..biHeight = -height
        ..biPlanes = 1
        ..biBitCount = 32
        ..biCompression = BI_RGB
        ..biSizeImage = stride * height;
      pixels = calloc<Uint8>(stride * height);
      hdc = CreateCompatibleDC(0);
      if (hdc == 0) {
        return null;
      }
      final lines = GetDIBits(
        hdc,
        hbm,
        0,
        height,
        pixels.cast(),
        info,
        DIB_RGB_COLORS,
      );
      if (lines == 0) {
        return null;
      }
      final image = img.Image.fromBytes(
        width: width,
        height: height,
        bytes: pixels.asTypedList(stride * height).buffer,
        order: img.ChannelOrder.bgra,
      );
      return Uint8List.fromList(img.encodePng(image));
    } finally {
      free(bitmap);
    }
  } finally {
    if (hdc != 0) {
      DeleteDC(hdc);
    }
    if (hbm != 0) {
      DeleteObject(hbm);
    }
    if (factoryPtr.value.address != 0) {
      _comRelease(factoryPtr.value);
    }
    free(factoryPtr);
    free(hbmPtr);
    free(riidPtr);
    free(pathPtr);
    if (info != null) {
      free(info);
    }
    if (pixels != null) {
      free(pixels);
    }
    if (shouldUninitialize) {
      CoUninitialize();
    }
  }
}

/// 调用 `IShellItemImageFactory::GetImage`。
///
/// win32 5.x 生成的 `getImage(SIZE, ...)` 按值传结构体，x64 上会直接崩在
/// FFI 调用里；`SIZE` 只有两个 int32，x64 传参等价于一个 64 位整数
/// （低 32 位 cx、高 32 位 cy），这里按手写 vtable 调用绕开它。
int _shellGetImage(Pointer<COMObject> factory, int size, Pointer<IntPtr> hbm) {
  final vtable = Pointer<IntPtr>.fromAddress(factory.ref.lpVtbl.address);
  final getImage =
      Pointer<
            NativeFunction<
              Int32 Function(Pointer, Int64, Int32, Pointer<IntPtr>)
            >
          >.fromAddress((vtable + 3).value)
          .asFunction<int Function(Pointer, int, int, Pointer<IntPtr>)>();
  final packedSize = (size << 32) | (size & 0xFFFFFFFF);
  return getImage(
    factory.cast(),
    packedSize,
    SIIGBF_THUMBNAILONLY | SIIGBF_BIGGERSIZEOK,
    hbm,
  );
}

/// 手动释放 COM 接口：`IShellItemImageFactory` 的 vtable 第 2 项是 Release。
void _comRelease(Pointer<COMObject> factory) {
  final vtable = Pointer<IntPtr>.fromAddress(factory.ref.lpVtbl.address);
  final release = Pointer<NativeFunction<Uint32 Function(Pointer)>>.fromAddress(
    (vtable + 2).value,
  ).asFunction<int Function(Pointer)>();
  release(factory.cast());
}
