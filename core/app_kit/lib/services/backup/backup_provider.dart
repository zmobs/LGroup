import 'dart:typed_data';

import '../../models/backup_models.dart';

class RemoteBackupFile {
  const RemoteBackupFile({
    required this.name,
    required this.path,
    required this.size,
    required this.modifiedAt,
    this.id,
    this.isDirectory = false,
  });

  final String name;
  final String path;
  final int size;
  final DateTime modifiedAt;
  final int? id;
  final bool isDirectory;
}

abstract class BackupProvider {
  String get remoteRoot;

  String get diaryRoot;

  String get trashRoot;

  Future<void> ensureFolders();

  Future<void> ensureDirectory(String path);

  Future<String> uploadBytes({
    required Uint8List bytes,
    required String remotePath,
  });

  Future<List<RemoteBackupFile>> listFiles(String directoryPath);

  /// 递归列出目录下的所有文件（不含目录本身）。
  Future<List<RemoteBackupFile>> listTree(String directoryPath);

  Future<Uint8List> downloadBackup(RemoteBackupFile file);

  Future<void> movePath({required String from, required String to});

  Future<void> deletePaths(List<String> paths);

  /// 查询网盘容量；不支持这种能力的备份位置返回 null。
  Future<BaiduDriveQuota?> fetchQuota();
}
