import 'dart:io';

import 'package:dobuilder_app_kit/data/music_database.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

Future<Directory> _tempDirectory() =>
    Directory.systemTemp.createTemp('do_builder_music_migration_');

Future<void> _clean(Directory directory) async {
  if (await directory.exists()) {
    await directory.delete(recursive: true);
  }
}

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfiNoIsolate;
  });

  test('v2 曲库升级到 v3 后保留曲目与歌单', () async {
    final directory = await _tempDirectory();
    final dbPath = p.join(directory.path, 'music.db');
    final legacy = await databaseFactory.openDatabase(
      dbPath,
      options: OpenDatabaseOptions(
        version: 2,
        onCreate: (db, version) async {
          await db.execute('''
            CREATE TABLE tracks (
              id TEXT PRIMARY KEY,
              file_path TEXT NOT NULL UNIQUE,
              title TEXT NOT NULL DEFAULT '',
              artist TEXT NOT NULL DEFAULT '',
              album TEXT NOT NULL DEFAULT '',
              duration_ms INTEGER NOT NULL DEFAULT 0,
              file_size INTEGER NOT NULL DEFAULT 0,
              added_at INTEGER NOT NULL,
              fingerprint TEXT NOT NULL DEFAULT ''
            )
          ''');
          await db.execute('''
            CREATE TABLE player_state (
              key TEXT PRIMARY KEY,
              value TEXT NOT NULL
            )
          ''');
          await db.execute('''
            CREATE TABLE playlists (
              id TEXT PRIMARY KEY,
              name TEXT NOT NULL UNIQUE COLLATE NOCASE,
              created_at INTEGER NOT NULL
            )
          ''');
          await db.execute('''
            CREATE TABLE playlist_items (
              playlist_id TEXT NOT NULL,
              track_id TEXT NOT NULL,
              position INTEGER NOT NULL,
              PRIMARY KEY (playlist_id, position)
            )
          ''');
        },
      ),
    );
    await legacy.insert('tracks', {
      'id': 'a',
      'file_path': 'C:/music/a.mp3',
      'title': '旧歌',
      'artist': '旧歌手',
      'album': '旧专辑',
      'duration_ms': 1000,
      'file_size': 1,
      'added_at': 1,
      'fingerprint': '1:abc',
    });
    await legacy.insert('playlists', {
      'id': 'p1',
      'name': '通勤',
      'created_at': 1,
    });
    await legacy.insert('playlist_items', {
      'playlist_id': 'p1',
      'track_id': 'a',
      'position': 0,
    });
    await legacy.close();

    final database = MusicDatabase(directory);
    addTearDown(() async {
      await database.close();
      await _clean(directory);
    });

    // 升级后旧数据完整。
    final tracks = await database.allTracks();
    expect(tracks.single.title, '旧歌');
    expect(tracks.single.fingerprint, '1:abc');
    final playlists = await database.allPlaylists();
    expect(playlists.single.name, '通勤');
    expect(playlists.single.trackCount, 1);
  });
}
