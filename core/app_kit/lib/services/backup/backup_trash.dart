import '../../models/backup_models.dart';
import 'backup_provider.dart';
import 'backup_support.dart';

/// 一个备份位置的回收站操作。
///
/// 只负责远端文件移动、列举与保留策略；配置、通知和界面状态仍由
/// `BackupService` 统一编排。
class BackupTrashManager {
  const BackupTrashManager({
    required this.client,
    required this.destinationId,
    required this.destinationName,
    required this.databaseRemotePath,
  });

  final BackupProvider client;
  final String destinationId;
  final String destinationName;
  final String databaseRemotePath;

  Future<List<BackupTrashEntry>> collect() async {
    final entries = <BackupTrashEntry>[];
    final batches = await client.listFiles(client.trashRoot);
    for (final batch in batches) {
      if (!batch.isDirectory) {
        continue;
      }
      final deletedAt = parseBackupStamp(batch.name);
      final prefix = '${batch.path}/';
      for (final file in await client.listTree(batch.path)) {
        if (!file.path.startsWith(prefix)) {
          continue;
        }
        final relative = file.path.substring(prefix.length);
        entries.add(
          BackupTrashEntry(
            remotePath: file.path,
            relativePath: relative,
            name: displayName(relative),
            size: file.size,
            deletedAt: deletedAt ?? file.modifiedAt,
            batch: batch.name,
            isDatabase: relative == databaseRemotePath,
            destinationId: destinationId,
            destinationName: destinationName,
          ),
        );
      }
    }
    entries.sort(_compareEntries);
    return entries;
  }

  /// 按删除时间倒序保留最近的文件与密码库副本，并清理空批次目录。
  Future<void> enforceRetention({
    required int fileLimit,
    required int databaseLimit,
  }) async {
    final batches = await collectBatches();
    final candidates = <BackupTrashCandidate>[
      for (final batch in batches)
        for (final file in batch.files)
          BackupTrashCandidate(
            file: file,
            batchPath: batch.path,
            deletedAt: batch.deletedAt,
          ),
    ];

    // 必须按删除时间倒序，skip(limit) 才是「保留最近 N 份」。目录枚举顺序
    // 通常是时间戳升序，直接 skip 会保留最旧、删掉最新。
    candidates.sort((a, b) {
      final byTime = b.deletedAt.compareTo(a.deletedAt);
      return byTime != 0 ? byTime : a.file.path.compareTo(b.file.path);
    });

    bool isDatabase(BackupTrashCandidate item) =>
        item.file.path.endsWith('/$databaseRemotePath');
    final removals = <String>{
      for (final item in candidates.where(isDatabase).skip(databaseLimit))
        item.file.path,
      for (final item
          in candidates.where((item) => !isDatabase(item)).skip(fileLimit))
        item.file.path,
    }.toList();

    // 文件被清空后的批次目录（含本来就是空的）一并删掉，避免留下空壳批次。
    final keptBatches = <String>{
      for (final item in candidates)
        if (!removals.contains(item.file.path)) item.batchPath,
    };
    final paths = <String>[
      ...removals,
      for (final batch in batches)
        if (!keptBatches.contains(batch.path)) batch.path,
    ];
    if (paths.isNotEmpty) {
      await client.deletePaths(paths);
    }
  }

  Future<List<BackupTrashBatch>> collectBatches() async {
    final batches = <BackupTrashBatch>[];
    for (final batch in await client.listFiles(client.trashRoot)) {
      if (!batch.isDirectory) {
        continue;
      }
      final prefix = '${batch.path}/';
      batches.add(
        BackupTrashBatch(
          path: batch.path,
          deletedAt: parseBackupStamp(batch.name) ?? batch.modifiedAt,
          files: [
            for (final file in await client.listTree(batch.path))
              if (file.path.startsWith(prefix)) file,
          ],
        ),
      );
    }
    return batches;
  }

  /// 某个文件在回收站批次里的最终路径。
  ///
  /// 备份替换旧文件时需要先记下这个路径，上传失败时据此把旧版移回原位。
  String pathFor({required String batch, required String relative}) {
    return '${client.trashRoot}/$batch/$relative';
  }

  Future<void> moveToTrash({
    required String source,
    required String relative,
    required String batch,
  }) async {
    final target = pathFor(batch: batch, relative: relative);
    try {
      await client.movePath(from: source, to: target);
    } catch (error) {
      // 源文件已经不存在时忽略；其它失败必须让整次备份失败，
      // 否则旧文件会留在原路径，接下来上传同名文件只会得到「已存在同名文件」。
      if (await remoteExists(source)) {
        throw BackupException(
          '移动旧文件到回收站失败，本次备份已停止：${describeBackupError(error)}',
        );
      }
    }
  }

  Future<void> deleteRemote(String path, {bool tolerateMissing = false}) async {
    // 旧文件必须真正删除，否则重新上传同名文件会被拒绝。
    // 这里不吞异常：删除失败就停止备份，避免留下旧文件后报出误导性的「同名文件」。
    // 搬迁场景下旧文件可能已被手工清掉，才允许容忍「不存在」。
    try {
      await client.deletePaths([path]);
    } catch (error) {
      if (tolerateMissing && !await remoteExists(path)) {
        return;
      }
      throw BackupException('删除旧备份文件失败，本次备份已停止：${describeBackupError(error)}');
    }
  }

  Future<bool> remoteExists(String path) async {
    try {
      for (final file in await client.listFiles(posixDirname(path))) {
        if (file.path == path) {
          return true;
        }
      }
      return false;
    } catch (_) {
      // 无法确认文件是否还在时按失败处理，避免静默留下旧文件。
      return true;
    }
  }

  static int _compareEntries(BackupTrashEntry a, BackupTrashEntry b) {
    final byTime = b.deletedAt.compareTo(a.deletedAt);
    return byTime != 0 ? byTime : a.relativePath.compareTo(b.relativePath);
  }
}

class BackupTrashBatch {
  const BackupTrashBatch({
    required this.path,
    required this.deletedAt,
    required this.files,
  });

  final String path;
  final DateTime deletedAt;
  final List<RemoteBackupFile> files;
}

class BackupTrashCandidate {
  const BackupTrashCandidate({
    required this.file,
    required this.batchPath,
    required this.deletedAt,
  });

  final RemoteBackupFile file;
  final String batchPath;
  final DateTime deletedAt;
}
