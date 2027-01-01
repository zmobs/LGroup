import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../../core/app_logger.dart';
import '../../data/library_database.dart';
import '../../data/library_media_types.dart';
import '../../data/library_type_rules.dart';
import '../../models/library_bucket.dart';
import '../../models/library_item.dart';

/// 把旧相册 `album/album.db` + `album/originals/` 一次性迁移到资料库。
///
/// 迁移是「全有或全无」：所有文件先复制并校验，临时库写完后才 rename 成
/// `library.db`；任何一步失败都不写正式库，旧相册保持可用。
class LibraryMigrator {
  LibraryMigrator._();

  static const String _migratedMetaKey = 'album_migrated_at';

  /// 相册与资料库共处 workspace.db 后，把旧相册遗留的 `assets` 表迁入
  /// `items`（文件从 album/originals 搬到 library/objects）。
  static Future<void> ensureWorkspaceAlbum(
    Directory dataDirectory,
    Database database,
  ) async {
    final albumDirectory = Directory(p.join(dataDirectory.path, 'album'));
    final libraryDirectory = Directory(p.join(dataDirectory.path, 'library'));
    final tables = await database.rawQuery(
      "SELECT name FROM sqlite_master WHERE type = 'table' AND name = 'assets'",
    );
    if (tables.isEmpty) {
      return;
    }
    final rows = await database.query(
      'assets',
      orderBy: 'taken_at ASC, imported_at ASC',
    );
    if (rows.isEmpty) {
      return;
    }
    final migrated = await database.query(
      'library_meta',
      where: 'key = ?',
      whereArgs: <Object?>[_migratedMetaKey],
      limit: 1,
    );
    if (migrated.isNotEmpty) {
      return;
    }
    final objectsDirectory = Directory(
      p.join(libraryDirectory.path, 'objects'),
    );
    await objectsDirectory.create(recursive: true);
    final batch = database.batch();
    for (final row in rows) {
      final item = await _migrateRow(
        row: row,
        albumDirectory: albumDirectory,
        libraryDirectory: libraryDirectory,
      );
      batch.insert(
        'items',
        item.toMap(),
        conflictAlgorithm: ConflictAlgorithm.ignore,
      );
    }
    batch.insert('library_meta', <String, Object?>{
      'key': _migratedMetaKey,
      'value': DateTime.now().millisecondsSinceEpoch.toString(),
    }, conflictAlgorithm: ConflictAlgorithm.replace);
    await batch.commit(noResult: true);
    try {
      final originals = Directory(p.join(albumDirectory.path, 'originals'));
      if (await originals.exists()) {
        await originals.delete(recursive: true);
      }
    } catch (error, stackTrace) {
      AppLogger.instance.warn(
        'LibraryMigrate',
        '资料库迁移完成，但清理旧相册目录失败',
        error: error,
        stackTrace: stackTrace,
      );
    }
    AppLogger.instance.info(
      'LibraryMigrate',
      '工作库内旧相册已迁入资料库：${rows.length} 个条目',
    );
  }

  static Future<void> ensure(Directory dataDirectory) async {
    final libraryDirectory = Directory(p.join(dataDirectory.path, 'library'));
    final libraryDb = File(p.join(libraryDirectory.path, 'library.db'));
    if (await libraryDb.exists()) {
      return;
    }
    final albumDirectory = Directory(p.join(dataDirectory.path, 'album'));
    final albumDb = File(p.join(albumDirectory.path, 'album.db'));
    if (!await albumDb.exists()) {
      return;
    }
    await _migrate(
      libraryDirectory: libraryDirectory,
      libraryDb: libraryDb,
      albumDirectory: albumDirectory,
      albumDb: albumDb,
    );
  }

  static Future<void> _migrate({
    required Directory libraryDirectory,
    required File libraryDb,
    required Directory albumDirectory,
    required File albumDb,
  }) async {
    final objectsDirectory = Directory(
      p.join(libraryDirectory.path, 'objects'),
    );
    await objectsDirectory.create(recursive: true);
    final tempDb = File(p.join(libraryDirectory.path, 'library.db.tmp'));
    await _deleteQuietly(tempDb);
    await _deleteSidecars(tempDb.path);

    Database? oldDatabase;
    Database? newDatabase;
    try {
      oldDatabase = await openDatabase(
        albumDb.path,
        readOnly: true,
        singleInstance: false,
      );
      final rows = await oldDatabase.query(
        'assets',
        orderBy: 'taken_at ASC, imported_at ASC',
      );
      newDatabase = await openDatabase(tempDb.path);
      await LibraryDatabase.createSchema(newDatabase);
      await LibraryDatabase.ensureTypeRules(newDatabase);

      for (final row in rows) {
        final item = await _migrateRow(
          row: row,
          albumDirectory: albumDirectory,
          libraryDirectory: libraryDirectory,
        );
        await newDatabase.insert('items', item.toMap());
      }
      await newDatabase.insert('library_meta', <String, Object?>{
        'key': _migratedMetaKey,
        'value': DateTime.now().millisecondsSinceEpoch.toString(),
      });
      await newDatabase.close();
      newDatabase = null;
      await oldDatabase.close();
      oldDatabase = null;

      if (await libraryDb.exists()) {
        await _deleteQuietly(tempDb);
        return;
      }
      await tempDb.rename(libraryDb.path);
      await _deleteSidecars(tempDb.path);

      // 正式库已就位，再清旧相册。删除失败只记日志，不影响新库。
      try {
        final originals = Directory(p.join(albumDirectory.path, 'originals'));
        if (await originals.exists()) {
          await originals.delete(recursive: true);
        }
        final migratedDb = File(
          p.join(albumDirectory.path, 'album.db.migrated'),
        );
        if (await migratedDb.exists()) {
          await migratedDb.delete();
        }
        await albumDb.rename(migratedDb.path);
        await _deleteSidecars(albumDb.path);
      } catch (error, stackTrace) {
        AppLogger.instance.warn(
          'LibraryMigrate',
          '资料库迁移完成，但清理旧相册失败',
          error: error,
          stackTrace: stackTrace,
        );
      }

      AppLogger.instance.info('LibraryMigrate', '旧相册已迁入资料库：${rows.length} 个条目');
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'LibraryMigrate',
        '旧相册迁移失败，保留原数据',
        error: error,
        stackTrace: stackTrace,
      );
      try {
        await newDatabase?.close();
      } catch (_) {}
      await _deleteQuietly(tempDb);
      await _deleteSidecars(tempDb.path);
      rethrow;
    } finally {
      try {
        await oldDatabase?.close();
      } catch (_) {}
    }
  }

  static Future<LibraryItem> _migrateRow({
    required Map<String, Object?> row,
    required Directory albumDirectory,
    required Directory libraryDirectory,
  }) async {
    final sha256 = (row['sha256']! as String).toLowerCase();
    final sourceRelative = row['relative_path']! as String;
    final source = File(
      p.joinAll([albumDirectory.path, ...sourceRelative.split('/')]),
    );
    if (!await source.exists()) {
      throw StateError('相册原文件不存在：${source.path}');
    }
    final stat = await source.stat();
    final actualSha = await _sha256File(source);
    if (actualSha != sha256) {
      throw StateError('相册文件哈希不一致：${source.path}');
    }

    final extension = LibraryMediaTypes.extensionForSave(
      (row['file_name'] as String?) ?? source.path,
    );
    final relativePath = p.posix.join(
      'objects',
      sha256.substring(0, 2),
      sha256.substring(2, 4),
      '$sha256$extension',
    );
    final target = File(
      p.joinAll([libraryDirectory.path, ...relativePath.split('/')]),
    );
    await target.parent.create(recursive: true);
    if (!await target.exists()) {
      final temp = File(
        p.join(
          libraryDirectory.path,
          'objects',
          '.tmp-${DateTime.now().microsecondsSinceEpoch}',
        ),
      );
      try {
        await source.copy(temp.path);
        await temp.rename(target.path);
      } catch (error, stackTrace) {
        await _deleteQuietly(temp);
        AppLogger.instance.error(
          'LibraryMigrate',
          '复制相册文件失败：${source.path}',
          error: error,
          stackTrace: stackTrace,
        );
        rethrow;
      }
    }
    final targetSize = await target.length();
    if (targetSize != stat.size) {
      throw StateError('相册文件复制后大小不一致：${target.path}');
    }

    final kind = (row['kind'] as String? ?? 'image') == 'video'
        ? LibraryMediaKind.video
        : LibraryMediaKind.image;
    final fileName = (row['file_name'] as String? ?? p.basename(source.path));
    return LibraryItem(
      id: row['id']! as String,
      bucket: kind == LibraryMediaKind.video
          ? LibraryBucket.video
          : LibraryBucket.photo,
      extension: LibraryTypeRules.extensionOfFileName(fileName),
      mediaKind: kind,
      sha256: sha256,
      fileName: fileName,
      relativePath: relativePath,
      mime: (row['mime'] as String? ?? ''),
      sizeBytes: (row['size_bytes'] as int? ?? stat.size),
      width: row['width'] as int? ?? 0,
      height: row['height'] as int? ?? 0,
      durationMs: row['duration_ms'] as int? ?? 0,
      takenAt: row['taken_at'] as int? ?? stat.modified.millisecondsSinceEpoch,
      importedAt:
          row['imported_at'] as int? ?? stat.modified.millisecondsSinceEpoch,
      sourcePath: row['source_path'] as String? ?? '',
      sourceKind: (row['source_kind'] as String?)?.isNotEmpty == true
          ? row['source_kind']! as String
          : 'album',
      note: row['note'] as String? ?? '',
      favorite: (row['favorite'] as int? ?? 0) != 0,
    );
  }

  static Future<String> _sha256File(File file) async {
    final digest = await sha256.bind(file.openRead()).first;
    return digest.toString();
  }

  static Future<void> _deleteQuietly(File file) async {
    try {
      if (await file.exists()) {
        await file.delete();
      }
    } catch (_) {}
  }

  static Future<void> _deleteSidecars(String dbPath) async {
    for (final suffix in const ['-wal', '-shm', '-journal']) {
      await _deleteQuietly(File('$dbPath$suffix'));
    }
  }
}
