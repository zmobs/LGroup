import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../models/album_asset.dart';

/// 相册元数据库：独立于保险箱的 `do_builder.db`，未解锁时也能浏览相册。
class AlbumDatabase {
  AlbumDatabase(this._directory);

  final Directory _directory;
  Database? _db;

  Future<Database> get database async {
    final existing = _db;
    if (existing != null) {
      return existing;
    }
    await _directory.create(recursive: true);
    _db = await openDatabase(
      p.join(_directory.path, 'album.db'),
      version: 1,
      onCreate: (db, version) async {
        await db.execute('''
          CREATE TABLE assets (
            id            TEXT PRIMARY KEY,
            kind          TEXT NOT NULL,
            sha256        TEXT NOT NULL UNIQUE,
            file_name     TEXT NOT NULL,
            relative_path TEXT NOT NULL,
            mime          TEXT NOT NULL DEFAULT '',
            width         INTEGER NOT NULL DEFAULT 0,
            height        INTEGER NOT NULL DEFAULT 0,
            size_bytes    INTEGER NOT NULL DEFAULT 0,
            duration_ms   INTEGER NOT NULL DEFAULT 0,
            taken_at      INTEGER NOT NULL,
            imported_at   INTEGER NOT NULL,
            group_id      TEXT,
            is_cover      INTEGER NOT NULL DEFAULT 0,
            favorite      INTEGER NOT NULL DEFAULT 0,
            note          TEXT NOT NULL DEFAULT '',
            source_path   TEXT NOT NULL DEFAULT '',
            source_kind   TEXT NOT NULL DEFAULT ''
          )
        ''');
        await db.execute(
          'CREATE INDEX idx_assets_taken ON assets(taken_at DESC)',
        );
        await db.execute(
          'CREATE INDEX idx_assets_source ON assets(source_path)',
        );
        await db.execute('''
          CREATE TABLE asset_groups (
            id         TEXT PRIMARY KEY,
            kind       TEXT NOT NULL,
            cover_id   TEXT NOT NULL,
            created_at INTEGER NOT NULL
          )
        ''');
      },
    );
    return _db!;
  }

  Future<void> close() async {
    await _db?.close();
    _db = null;
  }

  Future<List<AlbumAsset>> allAssets() async {
    final db = await database;
    final rows = await db.query(
      'assets',
      orderBy: 'taken_at DESC, imported_at DESC',
    );
    return [for (final row in rows) AlbumAsset.fromMap(row)];
  }

  Future<AlbumAsset?> bySha256(String sha256) async {
    final db = await database;
    final rows = await db.query(
      'assets',
      where: 'sha256 = ?',
      whereArgs: [sha256],
      limit: 1,
    );
    return rows.isEmpty ? null : AlbumAsset.fromMap(rows.first);
  }

  Future<AlbumAsset?> bySourcePath(String path) async {
    final db = await database;
    final rows = await db.query(
      'assets',
      where: 'source_path = ?',
      whereArgs: [path],
      limit: 1,
    );
    return rows.isEmpty ? null : AlbumAsset.fromMap(rows.first);
  }

  Future<void> insertAsset(AlbumAsset asset) async {
    final db = await database;
    await db.insert(
      'assets',
      asset.toMap(),
      conflictAlgorithm: ConflictAlgorithm.ignore,
    );
  }

  Future<void> deleteAsset(String id) async {
    final db = await database;
    await db.delete('assets', where: 'id = ?', whereArgs: [id]);
  }
}
