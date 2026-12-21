import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:audio_metadata_reader/audio_metadata_reader.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../core/app_logger.dart';
import '../data/music_database.dart';
import '../models/music_playlist.dart';
import '../models/music_track.dart';
import 'ncm_decoder.dart';

/// 一次扫描的结果。
class LibraryScanResult {
  const LibraryScanResult({
    required this.added,
    required this.removed,
    this.duplicates = 0,
  });

  final int added;
  final int removed;

  /// 因已在曲库中（路径或内容指纹相同）而跳过的文件数。
  final int duplicates;
}

/// 单个文件的导入结果。
enum _ImportOutcome { added, duplicate, failed }

/// 曲库内已有曲目的指纹索引。
class _FingerprintIndex {
  _FingerprintIndex(this.byFingerprint, this.knownPaths);

  /// 指纹 → 代表曲目（重复组中最早入库的那首）。
  final Map<String, MusicTrack> byFingerprint;

  /// 曲库中现存的全部文件路径。
  final Set<String> knownPaths;
}

/// 曲库服务：负责 music_data 目录、音频文件扫描与曲库数据库。
///
/// 支持两种导入方式：
/// - 引用原文件：只记录路径，适合歌曲已经在固定目录管理的用户；
/// - 拷贝导入：把文件复制进 music_data，音乐跟随应用数据目录走。
class MusicLibraryService extends ChangeNotifier {
  MusicLibraryService({required this.dataDirectory});

  static MusicLibraryService? _shared;

  /// 全应用共享的曲库服务实例。
  ///
  /// 曲库变化通过 notifyListeners 广播，拖放进来的音频与页面看到的
  /// 必须是同一份实例；数据目录变更时重建。
  static MusicLibraryService sharedFor(Directory dataDirectory) {
    final existing = _shared;
    if (existing != null &&
        p.equals(existing.dataDirectory.path, dataDirectory.path)) {
      return existing;
    }
    if (existing != null) {
      unawaitedClose(existing);
    }
    _shared = MusicLibraryService(dataDirectory: dataDirectory);
    return _shared!;
  }

  static void unawaitedClose(MusicLibraryService service) {
    unawaited(service.database.close().catchError((_) {}));
  }

  /// 关闭并丢弃共享实例；下次 [sharedFor] 会按新目录重新创建。
  ///
  /// 切换/复制数据目录前调用，避免 `music.db` 的文件句柄占住旧目录。
  static Future<void> closeShared() async {
    final existing = _shared;
    _shared = null;
    if (existing == null) {
      return;
    }
    final database = existing._database;
    existing._database = null;
    if (database != null) {
      await database.close();
    }
  }

  final Directory dataDirectory;

  /// 音频文件与 music.db 共同存放的曲库目录。
  Directory get libraryDirectory =>
      Directory(p.join(dataDirectory.path, 'music_data'));

  MusicDatabase? _database;

  MusicDatabase get database => _database ??= MusicDatabase(libraryDirectory);

  static const List<String> supportedExtensions = [
    'mp3',
    'flac',
    'wav',
    'ogg',
    'oga',
    'm4a',
    'aac',
    'opus',
  ];

  static bool isSupportedFile(String path) {
    final ext = p.extension(path).toLowerCase();
    if (ext.isEmpty) {
      return false;
    }
    return supportedExtensions.contains(ext.substring(1));
  }

  static bool isNcmFile(String path) =>
      p.extension(path).toLowerCase() == '.ncm';

  /// 可导入的文件：可直接播放的音频，或需解密转换的 ncm。
  static bool isImportableFile(String path) =>
      isSupportedFile(path) || isNcmFile(path);

  Future<List<MusicTrack>> loadLibrary() => database.allTracks();

  Future<List<MusicPlaylist>> loadPlaylists() => database.allPlaylists();

  Future<List<MusicTrack>> playlistTracks(String playlistId) =>
      database.playlistTracks(playlistId);

  /// 未加入任何分组的曲目。
  Future<List<MusicTrack>> ungroupedTracks() => database.ungroupedTracks();

  /// 曲目 → 所属分组的 id 集合，曲目行展示已加入的分组时用。
  Future<Map<String, Set<String>>> loadTrackPlaylistIds() =>
      database.trackPlaylistIds();

  /// 分组名在库里大小写不敏感唯一，重复时由 SQLite 抛出冲突异常。
  Future<MusicPlaylist> createPlaylist(String name) async {
    final trimmed = name.trim();
    if (trimmed.isEmpty) {
      throw ArgumentError.value(name, 'name', '分组名不能为空');
    }
    final playlist = await database.createPlaylist(trimmed);
    notifyListeners();
    return playlist;
  }

  Future<void> renamePlaylist(String id, String name) async {
    final trimmed = name.trim();
    if (trimmed.isEmpty) {
      throw ArgumentError.value(name, 'name', '分组名不能为空');
    }
    await database.renamePlaylist(id, trimmed);
    notifyListeners();
  }

  Future<void> deletePlaylist(String id) async {
    await database.deletePlaylist(id);
    notifyListeners();
  }

  Future<void> addToPlaylist(String playlistId, List<String> trackIds) async {
    if (trackIds.isEmpty) {
      return;
    }
    await database.addTracksToPlaylist(playlistId, trackIds);
    notifyListeners();
  }

  Future<void> removeFromPlaylist(String playlistId, String trackId) async {
    await database.removeTrackFromPlaylist(playlistId, trackId);
    notifyListeners();
  }

  /// 扫描 [source]（递归）里的音频文件并写入曲库。
  ///
  /// [copyIntoLibrary] 为 true 时把文件拷贝进 music_data 再入库。
  /// 通过内容指纹判定同一首歌，重复文件（含改名、换目录的副本）跳过不导入。
  Future<LibraryScanResult> importFromDirectory(
    Directory source, {
    required bool copyIntoLibrary,
  }) {
    return importPaths([source.path], copyIntoLibrary: copyIntoLibrary);
  }

  /// 导入一批路径（音频文件或文件夹，可混合），拖放场景使用。
  ///
  /// 文件夹会递归扫描；音频文件按原格式读取元数据入库。
  /// 通过内容指纹（文件大小 + 首尾内容哈希）判定同一首歌：无论引用、
  /// 拷贝还是 NCM 解密导入，重复的歌曲都只入库一次。
  Future<LibraryScanResult> importPaths(
    List<String> paths, {
    required bool copyIntoLibrary,
  }) async {
    await libraryDirectory.create(recursive: true);
    final index = await _buildFingerprintIndex();
    final knownPaths = index.knownPaths;
    final fingerprintIndex = index.byFingerprint;
    final imported = <MusicTrack>[];
    var added = 0;
    var duplicates = 0;

    for (final path in paths) {
      try {
        final type = await FileSystemEntity.type(path, followLinks: false);
        if (type == FileSystemEntityType.directory) {
          await for (final entity in Directory(
            path,
          ).list(recursive: true, followLinks: false)) {
            if (entity is! File || !isImportableFile(entity.path)) {
              continue;
            }
            final outcome = await _tryImport(
              entity.path,
              copyIntoLibrary: copyIntoLibrary,
              knownPaths: knownPaths,
              fingerprintIndex: fingerprintIndex,
              imported: imported,
            );
            if (outcome == _ImportOutcome.added) {
              added++;
            } else if (outcome == _ImportOutcome.duplicate) {
              duplicates++;
            }
          }
        } else if (type == FileSystemEntityType.file &&
            isImportableFile(path)) {
          final outcome = await _tryImport(
            path,
            copyIntoLibrary: copyIntoLibrary,
            knownPaths: knownPaths,
            fingerprintIndex: fingerprintIndex,
            imported: imported,
          );
          if (outcome == _ImportOutcome.added) {
            added++;
          } else if (outcome == _ImportOutcome.duplicate) {
            duplicates++;
          }
        }
      } catch (error, stackTrace) {
        AppLogger.instance.warn(
          'Music',
          '跳过无法导入的路径：$path',
          error: error,
          stackTrace: stackTrace,
        );
      }
    }

    if (imported.isNotEmpty) {
      await database.upsertTracks(imported);
    }
    final removed = await _removeMissingFiles();
    AppLogger.instance.info(
      'Music',
      '导入完成：新增 $added 首，跳过重复 $duplicates 首，移除缺失 $removed 首'
          '${copyIntoLibrary ? '（已拷贝进曲库）' : '（引用原文件）'}',
    );
    notifyListeners();
    return LibraryScanResult(
      added: added,
      removed: removed,
      duplicates: duplicates,
    );
  }

  /// 为曲库内所有曲目建立指纹索引。
  ///
  /// 旧数据的指纹为空，这里按需补算并持久化；同一指纹对应多首曲目时
  /// 保留最早入库的，其余连同分组引用一并清掉（历史遗留的重复曲目）。
  Future<_FingerprintIndex> _buildFingerprintIndex() async {
    final tracks = await database.allTracks();
    final byFingerprint = <String, List<MusicTrack>>{};
    final refreshed = <MusicTrack>[];
    for (final track in tracks) {
      var current = track;
      if (current.fingerprint.isEmpty) {
        final fingerprint = await fingerprintOf(File(current.filePath));
        if (fingerprint == null) {
          // 文件缺失或不可读，指纹无从计算，交给缺失清理流程处理。
          continue;
        }
        current = current.withFingerprint(fingerprint);
        refreshed.add(current);
      }
      byFingerprint.putIfAbsent(current.fingerprint, () => []).add(current);
    }
    if (refreshed.isNotEmpty) {
      await database.upsertTracks(refreshed);
    }

    final index = <String, MusicTrack>{};
    final duplicateIds = <String>[];
    final duplicatePaths = <String>{};
    for (final group in byFingerprint.values) {
      final keeper = group.reduce((a, b) {
        if (a.addedAt != b.addedAt) {
          return a.addedAt <= b.addedAt ? a : b;
        }
        return a.id.compareTo(b.id) <= 0 ? a : b;
      });
      index[keeper.fingerprint] = keeper;
      for (final extra in group) {
        if (extra.id != keeper.id) {
          duplicateIds.add(extra.id);
          duplicatePaths.add(extra.filePath);
        }
      }
    }
    if (duplicateIds.isNotEmpty) {
      await database.removeTracks(duplicateIds);
      AppLogger.instance.info('Music', '清理曲库内重复曲目 ${duplicateIds.length} 首');
    }
    final knownPaths = <String>{for (final track in tracks) track.filePath}
      ..removeAll(duplicatePaths);
    return _FingerprintIndex(index, knownPaths);
  }

  /// 计算文件内容指纹：文件大小 + 首尾各 64KB 的 MD5。
  ///
  /// 只读首尾而非全文件，大文件开销可控；指纹与路径无关，可作为
  /// 「同一首歌」判定依据。文件不可读时返回 null（调用方退化为路径去重）。
  static Future<String?> fingerprintOf(File file) async {
    try {
      const windowSize = 64 * 1024;
      final stat = await file.stat();
      final raf = await file.open();
      try {
        final head = await raf.read(windowSize);
        final tailSize = stat.size - head.length;
        final tail = <int>[];
        if (tailSize > 0) {
          await raf.setPosition(stat.size - tailSize);
          tail.addAll(
            await raf.read(tailSize > windowSize ? windowSize : tailSize),
          );
        }
        final digest = md5.convert([...head, ...tail]);
        return '${stat.size}:$digest';
      } finally {
        await raf.close();
      }
    } catch (error) {
      AppLogger.instance.debug('Music', '内容指纹计算失败：${file.path}（$error）');
      return null;
    }
  }

  /// 导入单个音频文件；已在曲库中（路径或内容指纹相同）时返回 duplicate。
  Future<_ImportOutcome> _tryImport(
    String sourcePath, {
    required bool copyIntoLibrary,
    required Set<String> knownPaths,
    required Map<String, MusicTrack> fingerprintIndex,
    required List<MusicTrack> imported,
  }) async {
    Directory? tempDir;
    try {
      File candidate;
      final isNcm = isNcmFile(sourcePath);
      if (isNcm) {
        // ncm 是加密容器，just_audio 无法播放，无论何种模式都解密拷贝进曲库。
        final (file, dir) = await _decryptNcmToTemp(sourcePath);
        candidate = file;
        tempDir = dir;
      } else {
        candidate = File(sourcePath);
      }
      // 内容指纹去重：与路径无关，改名或换目录的同一首歌只入库一次。
      final fingerprint = await fingerprintOf(candidate);
      if (fingerprint != null && fingerprintIndex.containsKey(fingerprint)) {
        return _ImportOutcome.duplicate;
      }
      final String filePath;
      if (isNcm || copyIntoLibrary) {
        filePath = await _copyIntoLibrary(candidate);
      } else {
        filePath = sourcePath;
      }
      if (knownPaths.contains(filePath)) {
        return _ImportOutcome.duplicate;
      }
      final stat = await File(filePath).stat();
      final track = _readTrack(filePath, stat.size, fingerprint);
      imported.add(track);
      knownPaths.add(filePath);
      if (fingerprint != null) {
        fingerprintIndex[fingerprint] = track;
      }
      return _ImportOutcome.added;
    } catch (error, stackTrace) {
      AppLogger.instance.warn(
        'Music',
        '跳过无法解析的音频：$sourcePath',
        error: error,
        stackTrace: stackTrace,
      );
      return _ImportOutcome.failed;
    } finally {
      if (tempDir != null) {
        try {
          await tempDir.delete(recursive: true);
        } catch (_) {}
      }
    }
  }

  /// 把 .ncm 解密为 mp3/flac 写入系统临时目录，返回临时文件与其所在目录，
  /// 由调用方在拷贝进曲库后清理临时目录。
  Future<(File, Directory)> _decryptNcmToTemp(String sourcePath) async {
    final bytes = await File(sourcePath).readAsBytes();
    final result = await Isolate.run(() => NcmDecoder.decode(bytes));
    final tempDir = await Directory.systemTemp.createTemp('dobuilder_ncm_');
    final tempFile = File(
      p.join(
        tempDir.path,
        '${p.basenameWithoutExtension(sourcePath)}.${result.format}',
      ),
    );
    await tempFile.writeAsBytes(result.audio, flush: true);
    return (tempFile, tempDir);
  }

  /// 拷贝单个文件进曲库，遇到重名时自动追加序号。
  ///
  /// 内容是否重复已由调用方通过指纹判定，这里不做同名同大小的复用，
  /// 避免把两首恰好同名同大小的不同歌曲合并成一条记录。
  Future<String> _copyIntoLibrary(File source) async {
    var counter = 1;
    var target = File(p.join(libraryDirectory.path, p.basename(source.path)));
    while (await target.exists()) {
      final name = p.basenameWithoutExtension(source.path);
      final ext = p.extension(source.path);
      target = File(p.join(libraryDirectory.path, '$name (${counter++})$ext'));
    }
    await source.copy(target.path);
    return target.path;
  }

  MusicTrack _readTrack(String filePath, int fileSize, String? fingerprint) {
    var title = p.basenameWithoutExtension(filePath);
    var artist = '';
    var album = '';
    var durationMs = 0;
    try {
      final metadata = readMetadata(File(filePath), getImage: false);
      title = metadata.title ?? title;
      artist = metadata.artist ?? '';
      album = metadata.album ?? '';
      durationMs = metadata.duration?.inMilliseconds ?? 0;
    } catch (error, stackTrace) {
      AppLogger.instance.warn(
        'Music',
        '元数据解析失败，按文件名入库：$filePath',
        error: error,
        stackTrace: stackTrace,
      );
    }
    return MusicTrack(
      id: MusicTrack.idForPath(filePath),
      filePath: filePath,
      title: title,
      artist: artist,
      album: album,
      durationMs: durationMs,
      fileSize: fileSize,
      addedAt: DateTime.now().millisecondsSinceEpoch,
      fingerprint: fingerprint ?? '',
    );
  }

  /// 清掉磁盘上已经不存在的曲目，避免曲库积累死记录。
  Future<int> _removeMissingFiles() async {
    final tracks = await database.allTracks();
    final missing = <String>[];
    for (final track in tracks) {
      if (!await File(track.filePath).exists()) {
        missing.add(track.id);
      }
    }
    await database.removeTracks(missing);
    // 顺带清理指向已不存在曲目的分组引用（如主键被替换后留下的孤儿记录）。
    await database.removeOrphanPlaylistItems();
    return missing.length;
  }
}
