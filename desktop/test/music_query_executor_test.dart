import 'dart:io';

import 'package:lgroup_app_kit/data/music_database.dart';
import 'package:lgroup_app_kit/models/music_track.dart';
import 'package:lgroup_app_kit/services/data_query/music_query_executor.dart';
import 'package:lgroup_app_kit/services/library_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

Future<Directory> _tempDirectory() =>
    Directory.systemTemp.createTemp('do_builder_music_query_');

MusicTrack _track(String id, {required String path, int addedAt = 1}) =>
    MusicTrack(
      id: id,
      filePath: path,
      title: 'Title-$id',
      artist: 'Artist',
      album: 'Album',
      durationMs: 1234,
      fileSize: 42,
      addedAt: addedAt,
    );

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfiNoIsolate;
  });

  late Directory directory;
  late MusicDatabase database;
  late MusicQueryExecutor executor;

  setUp(() async {
    directory = await _tempDirectory();
    database = MusicDatabase(directory);
    executor = MusicQueryExecutor(
      database: database,
      authorize: (requester) async => requester == 'trusted',
      maxEntries: 3,
    );
  });

  tearDown(() async {
    await database.close();
    if (await directory.exists()) {
      await directory.delete(recursive: true);
    }
  });

  test('list tracks：默认/限流/截断，结果不含 file_path', () async {
    await database.upsertTracks([
      for (var i = 1; i <= 5; i++)
        _track('$i' * 40, path: '/secret/music/$i.mp3'),
    ]);

    final defaultResult = await executor.query(
      op: 'list',
      requesterTerminalId: 'trusted',
    );
    expect(defaultResult['ok'], true);
    expect(defaultResult['kind'], 'tracks');
    expect(defaultResult['count'], 3);
    expect(defaultResult['truncated'], true);

    final entries = defaultResult['entries'] as List<Object?>;
    for (final entry in entries) {
      final map = entry as Map<String, Object?>;
      expect(map.containsKey('file_path'), isFalse);
      expect(map.containsKey('fingerprint'), isFalse);
      expect(map['title'], startsWith('Title-'));
    }

    final limited = await executor.query(
      op: 'list',
      requesterTerminalId: 'trusted',
      args: <String, dynamic>{'limit': 99},
    );
    expect(limited['count'], 3);
  });

  test('list playlists：投影歌单元信息', () async {
    await database.createPlaylist('通勤');
    final result = await executor.query(
      op: 'list',
      requesterTerminalId: 'trusted',
      args: <String, dynamic>{'kind': 'playlists'},
    );
    expect(result['ok'], true);
    expect(result['kind'], 'playlists');
    final entries = result['entries'] as List<Object?>;
    expect(entries, hasLength(1));
    expect((entries.single as Map<String, Object?>)['name'], '通勤');
  });

  test('get 曲目：按 40 位 hex id 命中，不回传路径；坏 id 收敛 not_found', () async {
    final id = 'a' * 40;
    await database.upsertTracks([_track(id, path: '/private/root/song.mp3')]);

    final found = await executor.query(
      op: 'get',
      requesterTerminalId: 'trusted',
      args: <String, dynamic>{'id': id},
    );
    expect(found['ok'], true);
    expect(found['kind'], 'track');
    expect(found['title'], 'Title-$id');
    expect(found.containsKey('file_path'), isFalse);

    for (final bad in <String>['../secret', 'z' * 40, 'pl_missing']) {
      final result = await executor.query(
        op: 'get',
        requesterTerminalId: 'trusted',
        args: <String, dynamic>{'id': bad},
      );
      expect(result['ok'], false);
      expect(result['code'], 'not_found');
    }
  });

  test('get 歌单：带曲目元数据，不含路径', () async {
    final playlist = await database.createPlaylist('路上');
    final id = 'a' * 40;
    await database.upsertTracks([_track(id, path: '/private/song.mp3')]);
    await database.addTracksToPlaylist(playlist.id, [id]);

    final result = await executor.query(
      op: 'get',
      requesterTerminalId: 'trusted',
      args: <String, dynamic>{'id': playlist.id},
    );
    expect(result['ok'], true);
    expect(result['kind'], 'playlist');
    expect(result['name'], '路上');
    final tracks = result['tracks'] as List<Object?>;
    expect(tracks, hasLength(1));
    expect(
      (tracks.single as Map<String, Object?>).containsKey('file_path'),
      isFalse,
    );
  });

  test('授权拒绝与非法 op / kind 收敛稳定错误码', () async {
    final denied = await executor.query(
      op: 'list',
      requesterTerminalId: 'stranger',
    );
    expect(denied['ok'], false);
    expect(denied['code'], 'denied');

    final badOp = await executor.query(
      op: 'backup',
      requesterTerminalId: 'trusted',
    );
    expect(badOp['code'], 'invalid_op');

    final badKind = await executor.query(
      op: 'list',
      requesterTerminalId: 'trusted',
      args: <String, dynamic>{'kind': 'secret'},
    );
    expect(badKind['code'], 'invalid_op');
  });

  test('接入资料库后 list / get 同时覆盖资料库音频与旧曲库且不暴露路径', () async {
    final libraryDir = await _tempDirectory();
    final sourceDir = await _tempDirectory();
    final library = LibraryService(dataDirectory: libraryDir);
    try {
      final sourceFile = File(p.join(sourceDir.path, 'library_song.mp3'));
      await sourceFile.writeAsString('audio-bytes');
      final imported = await library.importPaths(<String>[
        sourceFile.path,
      ], sourceKind: 'plugin:com.dobuilder.music');
      final libraryItem = imported.items.single;
      final legacyId = 'b' * 40;
      await database.upsertTracks([
        _track(legacyId, path: '/private/legacy.mp3'),
      ]);

      final combined = MusicQueryExecutor(
        database: database,
        library: library,
        authorize: (requester) async => requester == 'trusted',
        maxEntries: 10,
      );
      final listed = await combined.query(
        op: 'list',
        requesterTerminalId: 'trusted',
      );
      expect(listed['ok'], true);
      expect(listed['count'], 2);
      final entries = (listed['entries'] as List<Object?>).cast<Map>();
      final titles = entries.map((entry) => entry['title']).toSet();
      expect(titles, containsAll(<String>['library_song', 'Title-$legacyId']));
      for (final entry in entries) {
        expect(entry.containsKey('file_path'), isFalse);
        expect(entry.containsKey('relative_path'), isFalse);
      }

      final fromLibrary = await combined.query(
        op: 'get',
        requesterTerminalId: 'trusted',
        args: <String, dynamic>{'id': libraryItem.id},
      );
      expect(fromLibrary['ok'], true);
      expect(fromLibrary['kind'], 'track');
      expect(fromLibrary['title'], 'library_song');

      final fromLegacy = await combined.query(
        op: 'get',
        requesterTerminalId: 'trusted',
        args: <String, dynamic>{'id': legacyId},
      );
      expect(fromLegacy['ok'], true);
      expect(fromLegacy['title'], 'Title-$legacyId');
    } finally {
      await library.close();
      if (await libraryDir.exists()) {
        await libraryDir.delete(recursive: true);
      }
      if (await sourceDir.exists()) {
        await sourceDir.delete(recursive: true);
      }
    }
  });
}
