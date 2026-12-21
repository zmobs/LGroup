import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

import '../../models/backup_models.dart';
import 'backup_provider.dart';

/// 把加密后的备份文件镜像到本地磁盘目录。
///
/// 目录结构与百度网盘一致：
///
/// ```
/// <目标目录>/
///   diary/...       加密后的日记与附件
///   db/...          SQLCipher 密码库
///   trash/...       回收站
/// ```
class LocalDirectoryBackupProvider implements BackupProvider {
  LocalDirectoryBackupProvider(String rootPath)
    : _root = p.normalize(p.absolute(rootPath));

  final String _root;

  @override
  String get remoteRoot => _toPosix(_root);

  @override
  String get diaryRoot => '$remoteRoot/diary';

  @override
  String get trashRoot => '$remoteRoot/trash';

  String get databaseRoot => '$remoteRoot/db';

  @override
  Future<void> ensureFolders() async {
    for (final path in [
      remoteRoot,
      diaryRoot,
      '$diaryRoot/attachments',
      databaseRoot,
      trashRoot,
    ]) {
      try {
        await ensureDirectory(path);
      } on FileSystemException catch (error) {
        throw BackupException('本地备份目录不可用：$_root（请检查磁盘或移动硬盘是否已连接）\n$error');
      }
    }
  }

  @override
  Future<void> ensureDirectory(String path) async {
    await Directory(_toNative(path)).create(recursive: true);
  }

  @override
  Future<String> uploadBytes({
    required Uint8List bytes,
    required String remotePath,
  }) async {
    final target = File(_toNative(remotePath));
    final temp = File('${target.path}.tmp');
    try {
      await target.parent.create(recursive: true);
      await temp.writeAsBytes(bytes, flush: true);
      // File.rename 在目标已存在时会直接替换，先 delete 会留下"旧备份已删、
      // 新备份还没就位"的窗口；失败时保留旧文件才安全。
      await temp.rename(target.path);
    } on FileSystemException catch (error) {
      try {
        if (await temp.exists()) {
          await temp.delete();
        }
      } catch (_) {
        // 清理临时文件失败不影响错误上报。
      }
      throw BackupException('写入本地备份目录失败：$_root\n$error');
    }
    return remotePath;
  }

  @override
  Future<List<RemoteBackupFile>> listFiles(String directoryPath) async {
    final directory = Directory(_toNative(directoryPath));
    if (!await directory.exists()) {
      return const [];
    }
    final entries = <RemoteBackupFile>[];
    await for (final entity in directory.list(followLinks: false)) {
      final stat = await entity.stat();
      final name = p.basename(entity.path);
      if (entity is Directory) {
        entries.add(
          RemoteBackupFile(
            name: name,
            path: _toPosix(entity.path),
            size: 0,
            modifiedAt: stat.modified,
            isDirectory: true,
          ),
        );
      } else if (entity is File) {
        entries.add(
          RemoteBackupFile(
            name: name,
            path: _toPosix(entity.path),
            size: stat.size,
            modifiedAt: stat.modified,
          ),
        );
      }
    }
    return entries;
  }

  @override
  Future<List<RemoteBackupFile>> listTree(String directoryPath) async {
    final directory = Directory(_toNative(directoryPath));
    if (!await directory.exists()) {
      return const [];
    }
    final files = <RemoteBackupFile>[];
    await for (final entity in directory.list(
      recursive: true,
      followLinks: false,
    )) {
      if (entity is! File) {
        continue;
      }
      final stat = await entity.stat();
      files.add(
        RemoteBackupFile(
          name: p.basename(entity.path),
          path: _toPosix(entity.path),
          size: stat.size,
          modifiedAt: stat.modified,
        ),
      );
    }
    files.sort((a, b) => a.path.compareTo(b.path));
    return files;
  }

  @override
  Future<Uint8List> downloadBackup(RemoteBackupFile file) async {
    final source = File(_toNative(file.path));
    if (!await source.exists()) {
      throw BackupException('本地备份文件不存在：${file.path}');
    }
    return source.readAsBytes();
  }

  @override
  Future<void> movePath({required String from, required String to}) async {
    final source = File(_toNative(from));
    final target = File(_toNative(to));
    await target.parent.create(recursive: true);
    if (await target.exists()) {
      await target.delete(recursive: true);
    }

    try {
      await source.rename(target.path);
      return;
    } on FileSystemException {
      // 跨磁盘无法直接 rename，退化为复制后删除。
    }

    if (!await source.exists()) {
      throw BackupException('备份文件不存在：$from');
    }
    await source.copy(target.path);
    await source.delete();
  }

  @override
  Future<void> deletePaths(List<String> paths) async {
    for (final path in paths) {
      final native = _toNative(path);
      final file = File(native);
      if (await file.exists()) {
        await file.delete();
        continue;
      }
      final directory = Directory(native);
      if (await directory.exists()) {
        await directory.delete(recursive: true);
      }
    }
  }

  @override
  Future<BaiduDriveQuota?> fetchQuota() async => null;

  String _toNative(String path) => p.normalize(path);

  String _toPosix(String path) => p.split(p.normalize(path)).join('/');
}
