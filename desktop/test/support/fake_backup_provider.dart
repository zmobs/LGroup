import 'dart:typed_data';

import 'package:dobuilder_app_kit/models/backup_models.dart';
import 'package:dobuilder_app_kit/services/backup/backup_provider.dart';

/// 内存版的云盘，用来在测试中验证镜像同步与回收站逻辑。
class FakeBackupProvider implements BackupProvider {
  FakeBackupProvider({this.root = '/apps/DoBuilder/DoBuilder'});

  final String root;

  /// 远端路径 -> 文件内容。
  final Map<String, Uint8List> files = {};

  /// 远端路径 -> 修改时间。
  final Map<String, DateTime> modified = {};

  /// 显式创建的目录，避免空目录在列表里消失。
  final Set<String> directories = {};

  /// 所有上传过的路径（按上传顺序）。
  final List<String> uploadedPaths = [];

  int uploadCount = 0;

  /// 打开后，向已存在的路径上传会抛「云端已存在同名文件」，
  /// 用来复现百度网盘 precreate rtype=0 的行为。
  bool strictNoOverwrite = false;

  @override
  String get remoteRoot => root;

  @override
  String get diaryRoot => '$root/diary';

  @override
  String get trashRoot => '$root/trash';

  @override
  Future<void> ensureFolders() async {
    for (final path in [
      root,
      diaryRoot,
      '$diaryRoot/attachments',
      '$root/db',
      trashRoot,
    ]) {
      directories.add(path);
    }
  }

  @override
  Future<void> ensureDirectory(String path) async {
    directories.add(path);
  }

  @override
  Future<String> uploadBytes({
    required Uint8List bytes,
    required String remotePath,
  }) async {
    if (strictNoOverwrite && files.containsKey(remotePath)) {
      throw const BackupException('云端已存在同名文件');
    }
    files[remotePath] = Uint8List.fromList(bytes);
    modified[remotePath] = DateTime.now();
    uploadedPaths.add(remotePath);
    uploadCount++;
    return remotePath;
  }

  @override
  Future<BaiduDriveQuota?> fetchQuota() async => null;

  @override
  Future<List<RemoteBackupFile>> listFiles(String directoryPath) async {
    final prefix = directoryPath.endsWith('/')
        ? directoryPath
        : '$directoryPath/';
    final entries = <String, RemoteBackupFile>{};

    for (final path in files.keys) {
      if (!path.startsWith(prefix)) {
        continue;
      }
      final rest = path.substring(prefix.length);
      final name = rest.split('/').first;
      final childPath = '$prefix$name';
      if (rest.contains('/')) {
        entries[name] = RemoteBackupFile(
          name: name,
          path: childPath,
          size: 0,
          modifiedAt: DateTime.now(),
          isDirectory: true,
        );
      } else {
        entries[name] = RemoteBackupFile(
          name: name,
          path: childPath,
          size: files[path]!.length,
          modifiedAt: modified[path] ?? DateTime.now(),
        );
      }
    }

    for (final directory in directories) {
      if (!directory.startsWith(prefix)) {
        continue;
      }
      final rest = directory.substring(prefix.length);
      if (rest.isEmpty) {
        continue;
      }
      final name = rest.split('/').first;
      entries.putIfAbsent(
        name,
        () => RemoteBackupFile(
          name: name,
          path: '$prefix$name',
          size: 0,
          modifiedAt: DateTime.now(),
          isDirectory: true,
        ),
      );
    }

    return entries.values.toList();
  }

  @override
  Future<List<RemoteBackupFile>> listTree(String directoryPath) async {
    final prefix = directoryPath.endsWith('/')
        ? directoryPath
        : '$directoryPath/';
    return [
      for (final entry in files.entries)
        if (entry.key.startsWith(prefix))
          RemoteBackupFile(
            name: entry.key.split('/').last,
            path: entry.key,
            size: entry.value.length,
            modifiedAt: modified[entry.key] ?? DateTime.now(),
          ),
    ];
  }

  @override
  Future<Uint8List> downloadBackup(RemoteBackupFile file) async {
    final bytes = files[file.path];
    if (bytes == null) {
      throw StateError('远端文件不存在：${file.path}');
    }
    return bytes;
  }

  @override
  Future<void> movePath({required String from, required String to}) async {
    final prefix = '$from/';
    final matches = files.keys.where((path) => path == from).toList();
    matches.addAll(files.keys.where((path) => path.startsWith(prefix)));
    if (matches.isEmpty) {
      throw StateError('远端文件不存在：$from');
    }
    for (final path in matches) {
      final suffix = path.substring(from.length);
      final target = '$to$suffix';
      files[target] = files.remove(path)!;
      final time = modified.remove(path);
      if (time != null) {
        modified[target] = time;
      }
    }
  }

  @override
  Future<void> deletePaths(List<String> paths) async {
    for (final path in paths) {
      files.remove(path);
      modified.remove(path);
      final prefix = '$path/';
      files.removeWhere((key, _) => key.startsWith(prefix));
      modified.removeWhere((key, _) => key.startsWith(prefix));
      directories.removeWhere(
        (directory) => directory == path || directory.startsWith(prefix),
      );
    }
  }
}
