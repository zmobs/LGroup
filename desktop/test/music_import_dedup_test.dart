import 'dart:io';
import 'dart:typed_data';

import 'package:dobuilder_app_kit/models/music_track.dart';
import 'package:dobuilder_app_kit/services/music_library_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// 生成内容可复现的伪音频字节（约 100KB，覆盖指纹的首尾双窗口）。
Uint8List _audioBytes(int seed) {
  final bytes = Uint8List(100 * 1024);
  for (var i = 0; i < bytes.length; i++) {
    bytes[i] = (i * 31 + seed) & 0xff;
  }
  return bytes;
}

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfiNoIsolate;
  });

  late Directory dataDir;
  late Directory sourceA;
  late Directory sourceB;
  late MusicLibraryService service;

  setUp(() async {
    dataDir = await Directory.systemTemp.createTemp('do_builder_music_dedup_');
    sourceA = Directory(p.join(dataDir.path, 'src_a'))..createSync();
    sourceB = Directory(p.join(dataDir.path, 'src_b'))..createSync();
    service = MusicLibraryService(dataDirectory: dataDir);
  });

  tearDown(() async {
    await service.database.close();
    if (await dataDir.exists()) {
      await dataDir.delete(recursive: true);
    }
  });

  test('引用模式：同内容不同文件名的歌曲只入库一次', () async {
    await File(p.join(sourceA.path, 'song_a.mp3')).writeAsBytes(_audioBytes(1));
    await File(p.join(sourceB.path, 'song_b.mp3')).writeAsBytes(_audioBytes(1));

    final first = await service.importPaths([
      sourceA.path,
      sourceB.path,
    ], copyIntoLibrary: false);
    expect(first.added, 1);
    expect(first.duplicates, 1);
    expect(await service.loadLibrary(), hasLength(1));

    // 再次导入同样的文件：全部按重复跳过。
    final second = await service.importPaths([
      sourceA.path,
      sourceB.path,
    ], copyIntoLibrary: false);
    expect(second.added, 0);
    expect(second.duplicates, 2);
    expect(await service.loadLibrary(), hasLength(1));
  });

  test('拷贝模式：重复歌曲不产生副本文件', () async {
    await File(p.join(sourceA.path, 'song.mp3')).writeAsBytes(_audioBytes(2));
    await File(p.join(sourceB.path, 'song.mp3')).writeAsBytes(_audioBytes(2));

    final result = await service.importPaths([
      sourceA.path,
      sourceB.path,
    ], copyIntoLibrary: true);
    expect(result.added, 1);
    expect(result.duplicates, 1);
    final mp3Files = service.libraryDirectory
        .listSync()
        .whereType<File>()
        .where((f) => p.extension(f.path) == '.mp3')
        .toList();
    expect(mp3Files, hasLength(1));
    expect(await service.loadLibrary(), hasLength(1));
  });

  test('曲库内历史遗留的重复曲目会在导入时被清理', () async {
    final bytes = _audioBytes(3);
    final oldFile = File(p.join(sourceA.path, 'old.mp3'));
    final newFile = File(p.join(sourceB.path, 'new.mp3'));
    await oldFile.writeAsBytes(bytes);
    await newFile.writeAsBytes(bytes);
    final fingerprint = await MusicLibraryService.fingerprintOf(oldFile);
    final now = DateTime.now().millisecondsSinceEpoch;
    await service.database.upsertTracks([
      MusicTrack(
        id: 'a',
        filePath: oldFile.path,
        title: 'old',
        artist: '',
        album: '',
        durationMs: 0,
        fileSize: bytes.length,
        addedAt: now,
        fingerprint: fingerprint!,
      ),
      MusicTrack(
        id: 'b',
        filePath: newFile.path,
        title: 'new',
        artist: '',
        album: '',
        durationMs: 0,
        fileSize: bytes.length,
        addedAt: now + 1,
        fingerprint: fingerprint,
      ),
    ]);

    final result = await service.importPaths([
      sourceA.path,
    ], copyIntoLibrary: false);
    expect(result.added, 0);
    expect(result.duplicates, 1);
    final tracks = await service.loadLibrary();
    expect(tracks, hasLength(1));
    // 保留最早入库的那首。
    expect(tracks.single.title, 'old');
  });

  test('引用与拷贝混用不会重复入库同一首歌', () async {
    final file = File(p.join(sourceA.path, 'song.mp3'));
    await file.writeAsBytes(_audioBytes(4));

    await service.importPaths([sourceA.path], copyIntoLibrary: false);
    final result = await service.importPaths([
      sourceA.path,
    ], copyIntoLibrary: true);
    expect(result.added, 0);
    expect(result.duplicates, 1);
    expect(await service.loadLibrary(), hasLength(1));
  });

  test('内容不同但同名的文件都会入库', () async {
    await File(p.join(sourceA.path, 'song.mp3')).writeAsBytes(_audioBytes(5));
    await File(p.join(sourceB.path, 'song.mp3')).writeAsBytes(_audioBytes(6));

    final result = await service.importPaths([
      sourceA.path,
      sourceB.path,
    ], copyIntoLibrary: true);
    expect(result.added, 2);
    expect(result.duplicates, 0);
    expect(await service.loadLibrary(), hasLength(2));
  });
}
