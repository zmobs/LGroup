import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../models/album_asset.dart';
import 'workspace_database.dart';

/// 相册元数据：落在宿主明文工作库 `workspace.db` 的 `assets` / `asset_groups` 表。
class AlbumDatabase {
  AlbumDatabase(this._directory);

  final Directory _directory;
  Database? _db;
  WorkspaceLease? _lease;

  Future<Database> get database async {
    final existing = _db;
    if (existing != null) {
      return existing;
    }
    await _directory.create(recursive: true);
    final lease = await WorkspaceDatabase.instance.acquire(
      WorkspaceDomainRequest(
        directory: _directory,
        domain: 'album',
        version: 1,
        onCreate: _createSchema,
        onUpgrade: (db, oldVersion, newVersion) async {},
        legacyFile: File(p.join(_directory.path, 'album.db')),
        openLegacy: _openLegacy,
      ),
    );
    _lease = lease;
    _db = lease.database;
    return lease.database;
  }

  Future<void> close() async {
    final lease = _lease;
    _lease = null;
    _db = null;
    await lease?.close();
  }

  static Future<void> _createSchema(DatabaseExecutor db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS assets (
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
      'CREATE INDEX IF NOT EXISTS idx_assets_taken ON assets(taken_at DESC)',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_assets_source ON assets(source_path)',
    );
    await db.execute('''
      CREATE TABLE IF NOT EXISTS asset_groups (
        id         TEXT PRIMARY KEY,
        kind       TEXT NOT NULL,
        cover_id   TEXT NOT NULL,
        created_at INTEGER NOT NULL
      )
    ''');
  }

  static Future<Database?> _openLegacy(File legacyFile) async {
    if (!await legacyFile.exists()) {
      return null;
    }
    return openDatabase(
      legacyFile.path,
      version: 1,
      onCreate: (db, version) async {
        await _createSchema(db);
      },
    );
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
