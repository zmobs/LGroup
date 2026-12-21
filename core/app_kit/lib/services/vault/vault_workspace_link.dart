import 'dart:io';

import 'package:path/path.dart' as p;

import '../../core/app_logger.dart';

/// 为托管文件夹建立稳定的可发现路径。
///
/// `<vault_workspaces>/by-name/<名称>` 指向真实工作目录
/// `<vault_workspaces>/<folderId>`：id 每次导入都会变，名称不会，所以交给
/// agent / CLI 的路径应该是前者。
///
/// Windows 用目录联接（junction，普通用户即可创建，不需要管理员权限或
/// 开发者模式），其他平台用符号链接。任何失败都只记日志并返回 null，
/// 绝不阻断导入或挂载——最差退化成按 id 的路径。
class VaultWorkspaceLink {
  const VaultWorkspaceLink._();

  static const String byNameDirectoryName = 'by-name';

  /// Windows 文件名禁用字符 + 控制字符。
  static final RegExp _invalidChars = RegExp(r'[<>:"/\\|?*\x00-\x1F]');

  /// 保留设备名，作为目录名会创建失败或行为诡异。
  static final RegExp _reservedName = RegExp(
    r'^(con|prn|aux|nul|com[1-9]|lpt[1-9])$',
    caseSensitive: false,
  );

  /// 把用户可见名称转成各平台都接受的目录名。
  ///
  /// 只用于「给人看的稳定路径」，不参与加密、不进入密文存储，因此
  /// 不需要考虑名称泄露问题（名称本来也只在解锁后可见）。
  static String sanitize(String name) {
    var value = name.replaceAll(_invalidChars, '-');
    value = value.replaceAll(RegExp(r'-{2,}'), '-');
    value = value.replaceAll(RegExp(r'^[.\s]+|[.\s]+$'), '');
    if (value.isEmpty) {
      return 'folder';
    }
    if (_reservedName.hasMatch(value)) {
      value = '_$value';
    }
    if (value.length > 60) {
      value = value.substring(0, 60).trim();
    }
    return value.isEmpty ? 'folder' : value;
  }

  /// 创建别名，成功返回别名绝对路径。
  ///
  /// 目标已存在（同名别名或同名文件）时直接返回 null，由调用方换名字重试。
  static Future<String?> create({
    required Directory byNameDirectory,
    required Directory target,
    required String aliasName,
  }) async {
    final alias = p.join(byNameDirectory.path, aliasName);
    if (await FileSystemEntity.type(alias) != FileSystemEntityType.notFound) {
      return null;
    }
    try {
      await byNameDirectory.create(recursive: true);
      if (Platform.isWindows) {
        final result = await Process.run('cmd', [
          '/c',
          'mklink',
          '/J',
          alias,
          target.path,
        ]);
        if (result.exitCode != 0) {
          AppLogger.instance.warn(
            'VaultFolder',
            '创建稳定路径失败：$alias ← ${target.path}；${result.stderr}',
          );
          return null;
        }
        return alias;
      }
      await Link(alias).create(target.path);
      return alias;
    } catch (error, stackTrace) {
      AppLogger.instance.warn(
        'VaultFolder',
        '创建稳定路径异常：$alias',
        error: error,
        stackTrace: stackTrace,
      );
      return null;
    }
  }

  /// 删除单个别名。只删链接本身，不触碰它指向的工作目录。
  static Future<void> remove(String aliasPath) async {
    try {
      if (await FileSystemEntity.type(aliasPath) ==
          FileSystemEntityType.notFound) {
        return;
      }
      if (Platform.isWindows) {
        // rmdir 对目录联接只删链接，不会递归进目标。
        final result = await Process.run('cmd', ['/c', 'rmdir', aliasPath]);
        if (result.exitCode == 0) {
          return;
        }
      }
      if (FileSystemEntity.isLinkSync(aliasPath)) {
        await Link(aliasPath).delete();
        return;
      }
      await Directory(aliasPath).delete();
    } catch (error, stackTrace) {
      AppLogger.instance.warn(
        'VaultFolder',
        '删除稳定路径失败：$aliasPath',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }

  /// 清空整个别名目录，用于挂载前重建。
  static Future<void> removeAll(Directory byNameDirectory) async {
    if (!await byNameDirectory.exists()) {
      return;
    }
    try {
      await for (final entity in byNameDirectory.list(followLinks: false)) {
        await remove(entity.path);
      }
    } catch (error, stackTrace) {
      AppLogger.instance.warn(
        'VaultFolder',
        '清理稳定路径失败',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }
}
