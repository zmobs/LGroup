import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../core/app_logger.dart';
import '../data/album_database.dart';
import '../models/album_asset.dart';

/// 一次相册导入的结果。
class AlbumImportResult {
  const AlbumImportResult({
    this.added = 0,
    this.duplicates = 0,
    this.failed = 0,
    this.skipped = 0,
  });

  final int added;
  final int duplicates;
  final int failed;
  final int skipped;

  String get summaryText {
    final parts = <String>[];
    if (added > 0) {
      parts.add('已加入 $added 个');
    }
    if (duplicates > 0) {
      parts.add('跳过重复 $duplicates 个');
    }
    if (failed > 0) {
      parts.add('失败 $failed 个');
    }
    if (skipped > 0) {
      parts.add('忽略 $skipped 个（格式不支持或超过 200 MB）');
    }
    return parts.isEmpty ? '没有可导入的图片或视频' : parts.join('，');
  }
}

/// 相册服务：负责 `album/` 目录、导入去重与元数据库。
///
/// 导入一律把文件复制进 `album/originals/`，不引用原路径：手机导出的照片
/// 常在临时目录或 U 盘里，引用式管理很快就会全部失效。
class AlbumLibraryService extends ChangeNotifier {
  AlbumLibraryService({required this.dataDirectory});

  static const List<String> supportedImageExtensions = [
    'jpg',
    'jpeg',
    'png',
    'gif',
    'webp',
    'bmp',
    'heic',
    'heif',
  ];

  static const List<String> supportedVideoExtensions = [
    'mp4',
    'mov',
    'm4v',
    'avi',
    'mkv',
  ];

  /// 单文件上限，超过时跳过并提示，不做截断。
  static const int maxFileBytes = 200 * 1024 * 1024;

  static final Map<String, String> _mimeByExtension = <String, String>{
    'jpg': 'image/jpeg',
    'jpeg': 'image/jpeg',
    'png': 'image/png',
    'gif': 'image/gif',
    'webp': 'image/webp',
    'bmp': 'image/bmp',
    'heic': 'image/heic',
    'heif': 'image/heif',
    'mp4': 'video/mp4',
    'mov': 'video/quicktime',
    'm4v': 'video/x-m4v',
    'avi': 'video/x-msvideo',
    'mkv': 'video/x-matroska',
  };

  static AlbumLibraryService? _shared;
  static int _idSeed = 0;

  /// 全应用共享的相册服务；数据目录变化时重建。
  static AlbumLibraryService sharedFor(Directory dataDirectory) {
    final existing = _shared;
    if (existing != null &&
        p.equals(existing.dataDirectory.path, dataDirectory.path)) {
      return existing;
    }
    if (existing != null) {
      unawaited(existing.close());
    }
    _shared = AlbumLibraryService(dataDirectory: dataDirectory);
    return _shared!;
  }

  final Directory dataDirectory;

  AlbumDatabase? _database;

  AlbumDatabase get database => _database ??= AlbumDatabase(albumDirectory);

  Directory get albumDirectory =>
      Directory(p.join(dataDirectory.path, 'album'));

  Directory get originalsDirectory =>
      Directory(p.join(albumDirectory.path, 'originals'));

  static bool isSupportedMediaFile(String path) {
    final extension = p.extension(path).toLowerCase();
    if (extension.isEmpty) {
      return false;
    }
    final name = extension.substring(1);
    return supportedImageExtensions.contains(name) ||
        supportedVideoExtensions.contains(name);
  }

  static bool isVideoFile(String path) {
    final extension = p.extension(path).toLowerCase();
    return extension.isNotEmpty &&
        supportedVideoExtensions.contains(extension.substring(1));
  }

  Future<List<AlbumAsset>> loadAssets() => database.allAssets();

  Future<AlbumAsset?> assetForSourcePath(String path) {
    return database.bySourcePath(p.normalize(p.absolute(path)));
  }

  /// 判断一个路径是否已经在相册原图目录里。
  bool isInsideLibrary(String path) {
    final normalized = p.normalize(p.absolute(path));
    return p.isWithin(originalsDirectory.path, normalized) ||
        p.equals(originalsDirectory.path, normalized);
  }

  /// 导入一批文件或文件夹（可混合），文件夹会递归扫描。
  Future<AlbumImportResult> importPaths(Iterable<String> paths) async {
    await originalsDirectory.create(recursive: true);
    var added = 0;
    var duplicates = 0;
    var failed = 0;
    var skipped = 0;

    for (final path in paths) {
      try {
        final type = await FileSystemEntity.type(path, followLinks: false);
        if (type == FileSystemEntityType.directory) {
          await for (final entity in Directory(
            path,
          ).list(recursive: true, followLinks: false)) {
            if (entity is! File) {
              continue;
            }
            final outcome = await _importFile(entity.path);
            switch (outcome) {
              case _ImportOutcome.added:
                added++;
              case _ImportOutcome.duplicate:
                duplicates++;
              case _ImportOutcome.skipped:
                skipped++;
              case _ImportOutcome.failed:
                failed++;
            }
          }
        } else if (type == FileSystemEntityType.file) {
          final outcome = await _importFile(path);
          switch (outcome) {
            case _ImportOutcome.added:
              added++;
            case _ImportOutcome.duplicate:
              duplicates++;
            case _ImportOutcome.skipped:
              skipped++;
            case _ImportOutcome.failed:
              failed++;
          }
        } else {
          skipped++;
        }
      } catch (error, stackTrace) {
        failed++;
        AppLogger.instance.warn(
          'Album',
          '跳过无法读取的路径：$path',
          error: error,
          stackTrace: stackTrace,
        );
      }
    }

    final result = AlbumImportResult(
      added: added,
      duplicates: duplicates,
      failed: failed,
      skipped: skipped,
    );
    AppLogger.instance.info(
      'Album',
      '导入完成：新增 $added 个，跳过重复 $duplicates 个，'
          '失败 $failed 个，忽略 $skipped 个',
    );
    if (added > 0) {
      notifyListeners();
    }
    return result;
  }

  Future<_ImportOutcome> _importFile(String path) async {
    if (!isSupportedMediaFile(path)) {
      return _ImportOutcome.skipped;
    }
    final source = File(path);
    final stat = await source.stat();
    if (stat.size <= 0 || stat.size > maxFileBytes) {
      AppLogger.instance.warn('Album', '跳过超过限制的文件：$path（${stat.size} 字节）');
      return _ImportOutcome.skipped;
    }

    final normalized = p.normalize(p.absolute(path));
    if (isInsideLibrary(normalized)) {
      return _ImportOutcome.duplicate;
    }
    if (await database.bySourcePath(normalized) != null) {
      return _ImportOutcome.duplicate;
    }

    final digest = await sha256.bind(source.openRead()).first;
    final hash = digest.toString();
    if (await database.bySha256(hash) != null) {
      return _ImportOutcome.duplicate;
    }

    final extension = p.extension(normalized).toLowerCase();
    final takenAt = stat.modified;
    final relativeDirectory = p.posix.join(
      'originals',
      takenAt.year.toString(),
      takenAt.month.toString().padLeft(2, '0'),
    );
    final shortHash = hash.substring(0, 12);
    final target = File(
      p.join(
        albumDirectory.path,
        p.joinAll(relativeDirectory.split('/')),
        '$shortHash$extension',
      ),
    );
    try {
      await target.parent.create(recursive: true);
      if (!await target.exists()) {
        await source.copy(target.path);
      }
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Album',
        '复制文件到相册失败：$normalized',
        error: error,
        stackTrace: stackTrace,
      );
      return _ImportOutcome.failed;
    }

    final asset = AlbumAsset(
      id: _newId(),
      kind: isVideoFile(normalized) ? 'video' : 'image',
      sha256: hash,
      fileName: p.basename(normalized),
      relativePath: p.posix.join(relativeDirectory, '$shortHash$extension'),
      mime: _mimeByExtension[extension.substring(1)] ?? '',
      sizeBytes: stat.size,
      takenAt: takenAt.millisecondsSinceEpoch,
      importedAt: DateTime.now().millisecondsSinceEpoch,
      sourcePath: normalized,
      sourceKind: 'file',
    );
    try {
      await database.insertAsset(asset);
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Album',
        '写入相册元数据失败：$normalized',
        error: error,
        stackTrace: stackTrace,
      );
      return _ImportOutcome.failed;
    }
    return _ImportOutcome.added;
  }

  /// 删除相册资产：同时删除副本与数据库记录，原文件不动。
  Future<void> deleteAsset(AlbumAsset asset) async {
    final file = File(
      p.join(albumDirectory.path, p.joinAll(asset.relativePath.split('/'))),
    );
    if (await file.exists()) {
      await file.delete();
    }
    await database.deleteAsset(asset.id);
    notifyListeners();
  }

  String absolutePathOf(AlbumAsset asset) {
    return p.join(
      albumDirectory.path,
      p.joinAll(asset.relativePath.split('/')),
    );
  }

  Future<void> close() async {
    await _database?.close();
    _database = null;
  }

  static String _newId() {
    final seed = _idSeed++;
    final random = math.Random().nextInt(0xFFFFFF);
    return '${DateTime.now().microsecondsSinceEpoch.toRadixString(16)}'
        '${seed.toRadixString(16)}'
        '${random.toRadixString(16).padLeft(6, '0')}';
  }
}

enum _ImportOutcome { added, duplicate, skipped, failed }
