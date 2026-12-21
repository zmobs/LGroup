import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../models/music_playlist.dart';
import '../models/music_track.dart';

/// 音乐插件的 SQLite 连接：曲目、播放状态与歌单都存在 music_data/music.db。
class MusicDatabase {
  MusicDatabase(this._directory);

  final Directory _directory;
  Database? _db;

  Future<Database> get database async {
    final existing = _db;
    if (existing != null) {
      return existing;
    }
    await _directory.create(recursive: true);
    final dbPath = p.join(_directory.path, 'music.db');
    _db = await openDatabase(
      dbPath,
      version: 3,
      onCreate: (db, version) async {
        await _createTracks(db);
        await _createPlayerState(db);
        await _createPlaylists(db);
        await _createPlaylistItems(db);
      },
      onUpgrade: (db, oldVersion, newVersion) async {
        if (oldVersion < 2) {
          await db.execute(
            "ALTER TABLE tracks ADD COLUMN fingerprint TEXT NOT NULL DEFAULT ''",
          );
        }
      },
    );
    return _db!;
  }

  Future<void> close() async {
    await _db?.close();
    _db = null;
  }

  Future<List<MusicTrack>> allTracks() async {
    final db = await database;
    final rows = await db.query(
      'tracks',
      orderBy:
          'artist COLLATE NOCASE, album COLLATE NOCASE, title COLLATE NOCASE',
    );
    return [for (final row in rows) MusicTrack.fromMap(row)];
  }

  Future<MusicTrack?> trackByPath(String filePath) async {
    final db = await database;
    final rows = await db.query(
      'tracks',
      where: 'file_path = ?',
      whereArgs: [filePath],
      limit: 1,
    );
    return rows.isEmpty ? null : MusicTrack.fromMap(rows.first);
  }

  /// 按主键 id 读单曲。只读查询用，避免先 allTracks 再在内存里筛。
  Future<MusicTrack?> trackById(String id) async {
    final db = await database;
    final rows = await db.query(
      'tracks',
      where: 'id = ?',
      whereArgs: [id],
      limit: 1,
    );
    return rows.isEmpty ? null : MusicTrack.fromMap(rows.first);
  }

  /// 按主键 id 读单个歌单（带曲目数）。只读查询用。
  Future<MusicPlaylist?> playlistById(String id) async {
    final db = await database;
    final rows = await db.rawQuery(
      '''
      SELECT p.id, p.name, p.created_at, COUNT(i.track_id) AS track_count
      FROM playlists p
      LEFT JOIN playlist_items i ON i.playlist_id = p.id
      WHERE p.id = ?
      GROUP BY p.id, p.name, p.created_at
      LIMIT 1
    ''',
      [id],
    );
    return rows.isEmpty ? null : MusicPlaylist.fromMap(rows.first);
  }

  Future<void> upsertTracks(List<MusicTrack> tracks) async {
    if (tracks.isEmpty) {
      return;
    }
    final db = await database;
    final batch = db.batch();
    for (final track in tracks) {
      batch.insert(
        'tracks',
        track.toMap(),
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    }
    await batch.commit(noResult: true);
  }

  Future<void> removeTracks(List<String> ids) async {
    if (ids.isEmpty) {
      return;
    }
    final db = await database;
    final placeholders = List.filled(ids.length, '?').join(',');
    await db.transaction((txn) async {
      // 分组里只存曲目 id，删除曲目时必须同步清掉引用，避免留下死记录。
      await txn.delete(
        'playlist_items',
        where: 'track_id IN ($placeholders)',
        whereArgs: ids,
      );
      await txn.delete(
        'tracks',
        where: 'id IN ($placeholders)',
        whereArgs: ids,
      );
    });
  }

  Future<List<MusicPlaylist>> allPlaylists() async {
    final db = await database;
    final rows = await db.rawQuery('''
      SELECT p.id, p.name, p.created_at, COUNT(i.track_id) AS track_count
      FROM playlists p
      LEFT JOIN playlist_items i ON i.playlist_id = p.id
      GROUP BY p.id, p.name, p.created_at
      ORDER BY p.created_at ASC, p.name COLLATE NOCASE ASC
    ''');
    return [for (final row in rows) MusicPlaylist.fromMap(row)];
  }

  /// 按分组内的顺序读取曲目；文件已被删掉的曲目会被联表查询自动跳过。
  Future<List<MusicTrack>> playlistTracks(String playlistId) async {
    final db = await database;
    final rows = await db.rawQuery(
      '''
      SELECT t.id, t.file_path, t.title, t.artist, t.album,
             t.duration_ms, t.file_size, t.added_at
      FROM playlist_items i
      JOIN tracks t ON t.id = i.track_id
      WHERE i.playlist_id = ?
      ORDER BY i.position ASC
    ''',
      [playlistId],
    );
    return [for (final row in rows) MusicTrack.fromMap(row)];
  }

  /// 未被加入任何分组的曲目，排序与全部音乐一致。
  Future<List<MusicTrack>> ungroupedTracks() async {
    final db = await database;
    final rows = await db.rawQuery('''
      SELECT t.id, t.file_path, t.title, t.artist, t.album,
             t.duration_ms, t.file_size, t.added_at, t.fingerprint
      FROM tracks t
      WHERE NOT EXISTS (
        SELECT 1 FROM playlist_items i WHERE i.track_id = t.id
      )
      ORDER BY t.artist COLLATE NOCASE, t.album COLLATE NOCASE,
               t.title COLLATE NOCASE
    ''');
    return [for (final row in rows) MusicTrack.fromMap(row)];
  }

  /// 一次性读出「曲目 → 所属分组」关系，曲目行展示已加入的分组时用。
  Future<Map<String, Set<String>>> trackPlaylistIds() async {
    final db = await database;
    final rows = await db.query(
      'playlist_items',
      columns: ['track_id', 'playlist_id'],
    );
    final result = <String, Set<String>>{};
    for (final row in rows) {
      final trackId = row['track_id'] as String;
      result
          .putIfAbsent(trackId, () => <String>{})
          .add(row['playlist_id'] as String);
    }
    return result;
  }

  Future<MusicPlaylist> createPlaylist(String name) async {
    final db = await database;
    final playlist = MusicPlaylist(
      id: MusicPlaylist.newId(),
      name: name,
      createdAt: DateTime.now().millisecondsSinceEpoch,
    );
    await db.insert('playlists', playlist.toMap());
    return playlist;
  }

  Future<void> renamePlaylist(String id, String name) async {
    final db = await database;
    await db.update(
      'playlists',
      {'name': name},
      where: 'id = ?',
      whereArgs: [id],
    );
  }

  Future<void> deletePlaylist(String id) async {
    final db = await database;
    await db.transaction((txn) async {
      await txn.delete(
        'playlist_items',
        where: 'playlist_id = ?',
        whereArgs: [id],
      );
      await txn.delete('playlists', where: 'id = ?', whereArgs: [id]);
    });
  }

  /// 把曲目追加到分组末尾；已在分组里的曲目会被跳过。
  Future<void> addTracksToPlaylist(
    String playlistId,
    List<String> trackIds,
  ) async {
    if (trackIds.isEmpty) {
      return;
    }
    final db = await database;
    await db.transaction((txn) async {
      final rows = await txn.query(
        'playlist_items',
        columns: ['track_id'],
        where: 'playlist_id = ?',
        whereArgs: [playlistId],
      );
      final known = <String>{for (final row in rows) row['track_id'] as String};
      // 删除会留下位置空洞，所以从 MAX(position) 往后追加，不能用行数。
      final maxRows = await txn.rawQuery(
        'SELECT COALESCE(MAX(position), -1) + 1 AS next '
        'FROM playlist_items WHERE playlist_id = ?',
        [playlistId],
      );
      var position = (maxRows.first['next'] as num).toInt();
      for (final trackId in trackIds) {
        if (!known.add(trackId)) {
          continue;
        }
        await txn.insert('playlist_items', {
          'playlist_id': playlistId,
          'track_id': trackId,
          'position': position++,
        });
      }
    });
  }

  Future<void> removeTrackFromPlaylist(
    String playlistId,
    String trackId,
  ) async {
    final db = await database;
    await db.delete(
      'playlist_items',
      where: 'playlist_id = ? AND track_id = ?',
      whereArgs: [playlistId, trackId],
    );
  }

  /// 清掉指向已不存在曲目的分组记录（如曲目主键被替换后留下的孤儿引用）。
  Future<void> removeOrphanPlaylistItems() async {
    final db = await database;
    await db.delete(
      'playlist_items',
      where: 'track_id NOT IN (SELECT id FROM tracks)',
    );
  }

  Future<String?> readState(String key) async {
    final db = await database;
    final rows = await db.query(
      'player_state',
      where: 'key = ?',
      whereArgs: [key],
      limit: 1,
    );
    if (rows.isEmpty) {
      return null;
    }
    return rows.first['value'] as String?;
  }

  Future<void> writeState(String key, String value) async {
    final db = await database;
    await db.insert('player_state', {
      'key': key,
      'value': value,
    }, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  static Future<void> _createTracks(Database db) async {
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
    await db.execute(
      'CREATE INDEX idx_tracks_artist ON tracks(artist COLLATE NOCASE)',
    );
    await db.execute(
      'CREATE INDEX idx_tracks_title ON tracks(title COLLATE NOCASE)',
    );
  }

  static Future<void> _createPlayerState(Database db) async {
    await db.execute('''
      CREATE TABLE player_state (
        key TEXT PRIMARY KEY,
        value TEXT NOT NULL
      )
    ''');
  }

  static Future<void> _createPlaylists(Database db) async {
    await db.execute('''
      CREATE TABLE playlists (
        id TEXT PRIMARY KEY,
        name TEXT NOT NULL UNIQUE COLLATE NOCASE,
        created_at INTEGER NOT NULL
      )
    ''');
  }

  static Future<void> _createPlaylistItems(Database db) async {
    await db.execute('''
      CREATE TABLE playlist_items (
        playlist_id TEXT NOT NULL,
        track_id TEXT NOT NULL,
        position INTEGER NOT NULL,
        PRIMARY KEY (playlist_id, position)
      )
    ''');
  }
}
