import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter/widgets.dart' show AssetImage, FileImage, ImageProvider;
import 'package:path/path.dart' as p;

import '../../core/app_logger.dart';

/// 一个插件包的资源读取器：内置包走 asset，已安装包走数据目录。
///
/// 所有路径都是包内相对路径，统一拒绝绝对路径、盘符与 `..`，避免插件借
/// `card` / `settings` / 图片声明读到包外文件。
final class PluginPackageAssets {
  const PluginPackageAssets._({this.assetRoot, this.directory});

  /// 内置包根目录，例如 `assets/plugins/com.dobuilder.system_info`。
  factory PluginPackageAssets.asset(String root) {
    var normalized = root.replaceAll('\\', '/');
    while (normalized.length > 1 && normalized.endsWith('/')) {
      normalized = normalized.substring(0, normalized.length - 1);
    }
    return PluginPackageAssets._(assetRoot: normalized);
  }

  /// 已安装包目录，例如 `<数据目录>/plugins/<id>/<version>`。
  factory PluginPackageAssets.directory(Directory root) {
    return PluginPackageAssets._(directory: root);
  }

  final String? assetRoot;
  final Directory? directory;

  bool get isAvailable => assetRoot != null || directory != null;

  String get description => assetRoot ?? directory?.path ?? '';

  /// 读取文本；文件不存在或路径非法返回 null。
  Future<String?> readText(String relativePath) async {
    final normalized = normalize(relativePath);
    if (normalized == null) {
      return null;
    }
    try {
      final root = directory;
      if (root != null) {
        final file = File(p.join(root.path, normalized));
        if (!await file.exists()) {
          return null;
        }
        return await file.readAsString();
      }
      final asset = assetRoot;
      if (asset == null) {
        return null;
      }
      return await rootBundle.loadString('$asset/$normalized');
    } catch (error) {
      AppLogger.instance.debug(
        'PluginAssets',
        '读取插件资源失败 $description/$relativePath：$error',
      );
      return null;
    }
  }

  /// 解析成已安装包里的实际文件；asset 包或路径非法时返回 null。
  ///
  /// 原生 sidecar 只能来自已安装目录，不能被内置 asset 路径启动。
  File? resolveFile(String relativePath) {
    final root = directory;
    if (root == null) {
      return null;
    }
    final normalized = normalize(relativePath);
    if (normalized == null) {
      return null;
    }
    return File(p.join(root.path, normalized));
  }

  /// 读取二进制；文件不存在或路径非法返回 null。
  Future<Uint8List?> readBytes(String relativePath) async {
    final normalized = normalize(relativePath);
    if (normalized == null) {
      return null;
    }
    try {
      final root = directory;
      if (root != null) {
        final file = File(p.join(root.path, normalized));
        if (!await file.exists()) {
          return null;
        }
        return await file.readAsBytes();
      }
      final asset = assetRoot;
      if (asset == null) {
        return null;
      }
      final data = await rootBundle.load('$asset/$normalized');
      return data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
    } catch (error) {
      AppLogger.instance.debug(
        'PluginAssets',
        '读取插件资源失败 $description/$relativePath：$error',
      );
      return null;
    }
  }

  /// DSL `image` 组件的路径解析器；非法路径返回 null，由渲染器显示占位。
  ImageProvider? imageProvider(String relativePath) {
    final normalized = normalize(relativePath);
    if (normalized == null) {
      return null;
    }
    final root = directory;
    if (root != null) {
      return FileImage(File(p.join(root.path, normalized)));
    }
    final asset = assetRoot;
    return asset == null ? null : AssetImage('$asset/$normalized');
  }

  /// 包内相对路径归一化；绝对路径、盘符与 `..` 一律拒绝。
  static String? normalize(String relativePath) {
    final value = relativePath.trim().replaceAll('\\', '/');
    if (value.isEmpty || value.startsWith('/')) {
      return null;
    }
    if (RegExp(r'^[A-Za-z]:').hasMatch(value)) {
      return null;
    }
    final segments = value.split('/');
    for (final segment in segments) {
      if (segment.isEmpty || segment == '.' || segment == '..') {
        return null;
      }
    }
    return value;
  }
}
