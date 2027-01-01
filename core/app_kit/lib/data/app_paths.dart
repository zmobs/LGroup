import 'dart:io';

import 'package:path/path.dart' as p;

import '../core/app_logger.dart';
import 'app_config.dart';

class AppPaths {
  AppPaths({Directory? dataDirectory, this.migrateLegacy = true})
    : dataDirectory = dataDirectory ?? AppConfig.instance.defaultDataDirectory;

  static const String webBookmarksFileName = 'web_bookmarks.json';
  static const String bookmarkIconsDirectoryName = 'bookmark_icons';

  final Directory dataDirectory;
  final bool migrateLegacy;

  File get databaseFile => File(p.join(dataDirectory.path, 'do_builder.db'));

  /// 宿主明文工作库：日记索引、资料库、相册、任务与网络 IP 历史。
  File get workspaceDatabaseFile =>
      File(p.join(dataDirectory.path, 'workspace.db'));

  /// 网址收藏插件的书签文件，与日记、曲库、密码库一起参与备份。
  File get webBookmarksFile =>
      File(p.join(dataDirectory.path, webBookmarksFileName));

  /// 网址收藏的站点图标缓存：抓到的 favicon 统一转成 PNG 存在这里。
  ///
  /// 只是缓存，不进备份；恢复备份后图标文件缺失时会重新抓取。
  Directory get bookmarkIconsDirectory =>
      Directory(p.join(dataDirectory.path, bookmarkIconsDirectoryName));

  Directory get diaryDirectory =>
      Directory(p.join(dataDirectory.path, 'diary'));

  /// 相册根目录：原图与元数据库都在这里，随备份加密上传。
  Directory get albumDirectory =>
      Directory(p.join(dataDirectory.path, 'album'));

  /// 相册原图按年月分目录存放。
  Directory get albumOriginalsDirectory =>
      Directory(p.join(albumDirectory.path, 'originals'));

  File get albumDatabaseFile => File(p.join(albumDirectory.path, 'album.db'));

  /// 资料库根目录：相册与云盘共用的对象库与元数据库。
  Directory get libraryDirectory =>
      Directory(p.join(dataDirectory.path, 'library'));

  Directory get libraryObjectsDirectory =>
      Directory(p.join(libraryDirectory.path, 'objects'));

  File get libraryDatabaseFile =>
      File(p.join(libraryDirectory.path, 'library.db'));

  /// 第三方应用安装包仓库：`apps/installers/<应用id>/<平台键>/<文件名>`。
  ///
  /// 安装包由 LGroup 复制入库而不是记录外部路径，这样换设备或恢复备份后
  /// 路径仍然有效；`apps/config.json` 里保存的是相对数据目录的路径。
  Directory get appsInstallersDirectory =>
      Directory(p.join(dataDirectory.path, 'apps', 'installers'));

  /// 保险箱托管文件夹的密文存储，是唯一备份源。
  Directory get vaultFoldersDirectory =>
      Directory(p.join(dataDirectory.path, 'vault_folders'));

  /// 解锁期间供 agent / CLI 直接读写的明文工作视图，锁定后删除。
  Directory get vaultWorkspacesDirectory =>
      Directory(p.join(dataDirectory.path, 'vault_workspaces'));

  static Future<AppPaths> resolve({AppConfig? config}) async {
    final appConfig = config ?? AppConfig.instance;
    final configured = await appConfig.readDataDirectory();
    if (configured != null) {
      return AppPaths(
        dataDirectory: Directory(configured),
        migrateLegacy: false,
      );
    }

    final target = appConfig.defaultDataDirectory;
    final legacy = await _findLegacyDataDirectory();
    if (legacy != null &&
        !isSameDirectory(legacy, target) &&
        !await directoryHasData(target)) {
      try {
        await copyDirectory(legacy, target);
      } catch (error, stackTrace) {
        AppLogger.instance.warn(
          'AppPaths',
          '迁移旧数据目录失败，继续使用旧目录：${legacy.path}',
          error: error,
          stackTrace: stackTrace,
        );
        return AppPaths(dataDirectory: legacy);
      }
    }
    return AppPaths(dataDirectory: target);
  }

  static Future<Directory?> _findLegacyDataDirectory() async {
    final candidates = <String>{
      p.join(Directory.current.path, 'data'),
      p.join(File(Platform.resolvedExecutable).parent.path, 'data'),
    };
    for (final candidate in candidates) {
      final directory = Directory(candidate);
      if (await directoryHasData(directory)) {
        return directory;
      }
    }
    return null;
  }

  static Future<bool> directoryHasData(Directory directory) async {
    if (!await directory.exists()) {
      return false;
    }
    if (await File(p.join(directory.path, 'do_builder.db')).exists()) {
      return true;
    }

    // 资料库可能先于密码库存在（用户只导入过照片/文件），不能把它当成空目录。
    if (await File(p.join(directory.path, 'library', 'library.db')).exists()) {
      return true;
    }
    if (await File(p.join(directory.path, 'workspace.db')).exists()) {
      return true;
    }

    final diary = Directory(p.join(directory.path, 'diary'));
    if (await diary.exists()) {
      await for (final entity in diary.list()) {
        if (entity is! File) {
          continue;
        }
        // 日记元数据库会在启动时自动创建，它本身不代表用户数据；否则空目录
        // 一旦启动过就会被判定为「有数据」，恢复流程永远无法执行。
        if (isInternalDiaryFile(entity.path)) {
          continue;
        }
        return true;
      }
    }
    return false;
  }

  /// 日记目录中由应用自动维护、不应视为用户内容的文件。
  static bool isInternalDiaryFile(String path) {
    final name = p.basename(path).toLowerCase();
    return name == 'diary_annotations.db' ||
        name == 'diary_annotations.db-wal' ||
        name == 'diary_annotations.db-shm' ||
        name.startsWith('diary_annotations.db.');
  }

  static Future<void> copyDirectory(Directory source, Directory target) async {
    if (isSameDirectory(source, target)) {
      throw ArgumentError('Source and target directories must differ.');
    }
    if (!await source.exists()) {
      throw FileSystemException('Source directory does not exist', source.path);
    }

    await target.create(recursive: true);
    await for (final entity in source.list(
      recursive: true,
      followLinks: false,
    )) {
      final relative = p.relative(entity.path, from: source.path);
      final destination = p.join(target.path, relative);
      if (entity is Directory) {
        await Directory(destination).create(recursive: true);
      } else if (entity is File) {
        await File(destination).parent.create(recursive: true);
        await entity.copy(destination);
      }
    }
  }

  static bool isSameDirectory(Directory a, Directory b) {
    return p.equals(
      p.normalize(p.absolute(a.path)),
      p.normalize(p.absolute(b.path)),
    );
  }
}
