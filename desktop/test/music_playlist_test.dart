import 'dart:io';

import 'package:dobuilder_app_kit/data/music_database.dart';
import 'package:dobuilder_app_kit/models/music_track.dart';
import 'package:dobuilder_app_kit/services/music_library_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

Future<Directory> _tempDirectory() =>
    Directory.systemTemp.createTemp('do_builder_music_playlist_');

Future<void> _clean(Directory directory) async {
  if (await directory.exists()) {
    await directory.delete(recursive: true);
  }
}

MusicTrack _track(String id) => MusicTrack(
  id: id,
  filePath: 'C:/music/$id.mp3',
  title: id,
  artist: '测试歌手',
  album: '测试专辑',
  durationMs: 1000,
  fileSize: 1,
  addedAt: 1,
);

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfiNoIsolate;
  });

  test('creates, renames and deletes playlists', () async {
    final directory = await _tempDirectory();
    final database = MusicDatabase(directory);
    addTearDown(() async {
      await database.close();
      await _clean(directory);
    });

    final first = await database.createPlaylist('通勤');
    await database.createPlaylist('睡前');
    expect(first.name, '通勤');
    expect(first.createdAt, greaterThan(0));

    var playlists = await database.allPlaylists();
    expect(playlists.map((playlist) => playlist.name), ['通勤', '睡前']);
    expect(playlists.every((playlist) => playlist.trackCount == 0), isTrue);

    await database.renamePlaylist(first.id, '路上');
    playlists = await database.allPlaylists();
    expect(playlists.map((playlist) => playlist.name), contains('路上'));

    await database.deletePlaylist(first.id);
    playlists = await database.allPlaylists();
    expect(playlists.map((playlist) => playlist.name), ['睡前']);
  });

  test('rejects duplicate playlist names case-insensitively', () async {
    final directory = await _tempDirectory();
    final database = MusicDatabase(directory);
    addTearDown(() async {
      await database.close();
      await _clean(directory);
    });

    await database.createPlaylist('Rock');
    await expectLater(database.createPlaylist('ROCK'), throwsA(anything));
    expect((await database.allPlaylists()).length, 1);
  });

  test(
    'keeps group order, skips duplicates and cleans removed tracks',
    () async {
      final directory = await _tempDirectory();
      final database = MusicDatabase(directory);
      addTearDown(() async {
        await database.close();
        await _clean(directory);
      });

      await database.upsertTracks([_track('a'), _track('b'), _track('c')]);
      final playlist = await database.createPlaylist('摇滚');

      await database.addTracksToPlaylist(playlist.id, ['a', 'b', 'a']);
      await database.addTracksToPlaylist(playlist.id, ['c']);
      expect(
        (await database.playlistTracks(playlist.id)).map((track) => track.id),
        ['a', 'b', 'c'],
      );

      await database.removeTrackFromPlaylist(playlist.id, 'b');
      expect(
        (await database.playlistTracks(playlist.id)).map((track) => track.id),
        ['a', 'c'],
      );

      // 移除会留下位置空洞，继续追加不能撞上已有 position。
      await database.addTracksToPlaylist(playlist.id, ['b']);
      expect(
        (await database.playlistTracks(playlist.id)).map((track) => track.id),
        ['a', 'c', 'b'],
      );
      expect((await database.allPlaylists()).single.trackCount, 3);

      await database.removeTracks(['a']);
      expect(
        (await database.playlistTracks(playlist.id)).map((track) => track.id),
        ['c', 'b'],
      );
      expect((await database.allPlaylists()).single.trackCount, 2);
    },
  );

  test('ungrouped tracks and group membership mapping', () async {
    final directory = await _tempDirectory();
    final database = MusicDatabase(directory);
    addTearDown(() async {
      await database.close();
      await _clean(directory);
    });

    await database.upsertTracks([_track('a'), _track('b'), _track('c')]);
    expect((await database.ungroupedTracks()).map((track) => track.id), [
      'a',
      'b',
      'c',
    ]);

    final work = await database.createPlaylist('工作');
    final chill = await database.createPlaylist('休闲');
    await database.addTracksToPlaylist(work.id, ['a', 'b']);
    await database.addTracksToPlaylist(chill.id, ['b']);

    expect((await database.ungroupedTracks()).map((track) => track.id), ['c']);
    expect(await database.trackPlaylistIds(), {
      'a': {work.id},
      'b': {work.id, chill.id},
    });

    await database.removeTrackFromPlaylist(work.id, 'a');
    expect((await database.ungroupedTracks()).map((track) => track.id), [
      'a',
      'c',
    ]);
    await database.deletePlaylist(work.id);
    expect(await database.trackPlaylistIds(), {
      'b': {chill.id},
    });
  });

  test('library service broadcasts playlist changes', () async {
    final directory = await _tempDirectory();
    final service = MusicLibraryService(dataDirectory: directory);
    addTearDown(() async {
      await service.database.close();
      service.dispose();
      await _clean(directory);
    });

    var notifications = 0;
    service.addListener(() => notifications++);

    final playlist = await service.createPlaylist('专注');
    expect(notifications, 1);
    await service.renamePlaylist(playlist.id, '深度专注');
    await service.addToPlaylist(playlist.id, const ['x']);
    await service.removeFromPlaylist(playlist.id, 'x');
    expect(notifications, 4);
    expect((await service.loadPlaylists()).single.name, '深度专注');

    await service.deletePlaylist(playlist.id);
    expect(notifications, 5);
    expect(await service.loadPlaylists(), isEmpty);
  });
}
