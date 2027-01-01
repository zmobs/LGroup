import 'dart:io';

import 'package:lgroup_app_kit/models/library_bucket.dart';
import 'package:lgroup_app_kit/services/library_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// v2 建表语句（与 v3 之前的版本保持一致），用于构造升级夹具。
Future<void> _createV2Schema(Database db) async {
  await db.execute('''
    CREATE TABLE items (
      id            TEXT PRIMARY KEY,
      sha256        TEXT NOT NULL UNIQUE,
      space         TEXT NOT NULL CHECK (space IN ('album', 'drive')),
      media_kind    TEXT NOT NULL,
      file_name     TEXT NOT NULL,
      relative_path TEXT NOT NULL,
      mime          TEXT NOT NULL DEFAULT '',
      size_bytes    INTEGER NOT NULL DEFAULT 0,
      width         INTEGER NOT NULL DEFAULT 0,
      height        INTEGER NOT NULL DEFAULT 0,
      duration_ms   INTEGER NOT NULL DEFAULT 0,
      taken_at      INTEGER NOT NULL DEFAULT 0,
      imported_at   INTEGER NOT NULL,
      source_path   TEXT NOT NULL DEFAULT '',
      source_kind   TEXT NOT NULL DEFAULT '',
      note          TEXT NOT NULL DEFAULT '',
      favorite      INTEGER NOT NULL DEFAULT 0,
      folder_id     TEXT
    )
  ''');
  await db.execute('''
    CREATE TABLE groups (
      id            TEXT PRIMARY KEY,
      space         TEXT NOT NULL,
      name          TEXT NOT NULL,
      note          TEXT NOT NULL DEFAULT '',
      cover_item_id TEXT,
      sort_order    INTEGER NOT NULL DEFAULT 0,
      system_key    TEXT,
      parent_id     TEXT,
      folder_type   TEXT NOT NULL DEFAULT 'any',
      created_at    INTEGER NOT NULL,
      updated_at    INTEGER NOT NULL
    )
  ''');
  await db.execute('''
    CREATE TABLE group_items (
      group_id   TEXT NOT NULL,
      item_id    TEXT NOT NULL,
      sort_order INTEGER NOT NULL DEFAULT 0,
      added_at   INTEGER NOT NULL,
      PRIMARY KEY (group_id, item_id)
    )
  ''');
  await db.execute('''
    CREATE TABLE library_meta (
      key   TEXT PRIMARY KEY,
      value TEXT NOT NULL
    )
  ''');
  await db.execute('PRAGMA user_version = 2');
}

Map<String, Object?> _item({
  required String id,
  required String sha,
  required String space,
  required String kind,
  required String name,
  String? folderId,
}) {
  return <String, Object?>{
    'id': id,
    'sha256': sha,
    'space': space,
    'media_kind': kind,
    'file_name': name,
    'relative_path': 'objects/aa/bb/$sha.$name',
    'mime': '',
    'size_bytes': 1,
    'width': 0,
    'height': 0,
    'duration_ms': 0,
    'taken_at': 0,
    'imported_at': 1,
    'source_path': '',
    'source_kind': 'file',
    'note': '',
    'favorite': 0,
    'folder_id': folderId,
  };
}

Map<String, Object?> _group({
  required String id,
  required String space,
  required String name,
  String? systemKey,
  String? parentId,
  String folderType = 'any',
  int createdAt = 0,
}) {
  return <String, Object?>{
    'id': id,
    'space': space,
    'name': name,
    'note': '',
    'cover_item_id': null,
    'sort_order': 0,
    'system_key': systemKey,
    'parent_id': parentId,
    'folder_type': folderType,
    'created_at': createdAt,
    'updated_at': createdAt,
  };
}

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfiNoIsolate;
  });

  test('v2 升 v3：按后缀重分四桶、折叠多对多、删系统行', () async {
    final dataDir = await Directory.systemTemp.createTemp('do_builder_v3_');
    final libraryDir = Directory(p.join(dataDir.path, 'library'))
      ..createSync(recursive: true);
    final dbPath = p.join(libraryDir.path, 'library.db');
    final v2 = await openDatabase(
      dbPath,
      version: 2,
      onCreate: (db, version) => _createV2Schema(db),
    );
    await v2.insert(
      'groups',
      _group(
        id: 'sys_folder_album',
        space: 'album',
        name: '相册',
        systemKey: 'builtin_album',
        folderType: 'media',
      ),
    );
    await v2.insert(
      'groups',
      _group(
        id: 'sys_folder_drive',
        space: 'drive',
        name: '云盘',
        systemKey: 'builtin_drive',
      ),
    );
    await v2.insert(
      'groups',
      _group(
        id: 'sys_album_diary_attachments',
        space: 'album',
        name: '日记附件',
        systemKey: 'diary_attachments',
      ),
    );
    await v2.insert(
      'groups',
      _group(
        id: 'sys_drive_diary_attachments',
        space: 'drive',
        name: '日记附件',
        systemKey: 'diary_attachments',
      ),
    );
    await v2.insert(
      'groups',
      _group(
        id: 'g_drive_project',
        space: 'drive',
        name: '项目',
        parentId: 'sys_folder_drive',
        createdAt: 1,
      ),
    );
    await v2.insert(
      'groups',
      _group(
        id: 'g_album_project',
        space: 'album',
        name: '项目',
        parentId: 'sys_folder_album',
        folderType: 'media',
        createdAt: 2,
      ),
    );
    await v2.insert(
      'items',
      _item(
        id: 'i_photo',
        sha: 'a1',
        space: 'album',
        kind: 'image',
        name: 'photo.jpg',
      ),
    );
    await v2.insert(
      'items',
      _item(
        id: 'i_video',
        sha: 'a2',
        space: 'album',
        kind: 'video',
        name: 'clip.mp4',
      ),
    );
    await v2.insert(
      'items',
      _item(
        id: 'i_pdf',
        sha: 'a3',
        space: 'drive',
        kind: 'document',
        name: 'spec.pdf',
      ),
    );
    await v2.insert(
      'items',
      _item(
        id: 'i_docx',
        sha: 'a4',
        space: 'drive',
        kind: 'document',
        name: 'report.pdf.bak',
      ),
    );
    await v2.insert(
      'items',
      _item(
        id: 'i_zip',
        sha: 'a5',
        space: 'drive',
        kind: 'archive',
        name: 'pack.zip',
      ),
    );
    await v2.insert('group_items', <String, Object?>{
      'group_id': 'sys_album_diary_attachments',
      'item_id': 'i_photo',
      'sort_order': 0,
      'added_at': 1,
    });
    await v2.insert('group_items', <String, Object?>{
      'group_id': 'g_drive_project',
      'item_id': 'i_pdf',
      'sort_order': 0,
      'added_at': 1,
    });
    await v2.close();

    final service = LibraryService(dataDirectory: dataDir);
    final items = await service.allItems();
    final byId = {for (final item in items) item.id: item};
    expect(byId['i_photo']!.bucket, LibraryBucket.photo);
    expect(byId['i_video']!.bucket, LibraryBucket.video);
    expect(byId['i_pdf']!.bucket, LibraryBucket.document);
    expect(byId['i_docx']!.bucket, LibraryBucket.attachment);
    expect(byId['i_zip']!.bucket, LibraryBucket.attachment);
    expect(byId['i_photo']!.extension, 'jpg');
    expect(byId['i_pdf']!.folderId, 'g_drive_project');

    final folders = await service.folders();
    expect(folders, hasLength(2));
    expect(folders.every((folder) => folder.parentId == null), isTrue);
    expect(folders.map((folder) => folder.name).toSet(), <String>{
      '项目',
      '项目 (2)',
    });
    expect(
      folders.any(
        (folder) => const <String>['相册', '云盘', '日记附件'].contains(folder.name),
      ),
      isFalse,
    );

    final rules = await service.typeRules();
    expect(rules.bucketForExtension('jpg'), LibraryBucket.photo);
    expect(rules.isLocked('mp4'), isTrue);
    expect(rules.bucketForExtension('md'), LibraryBucket.document);

    await service.close();

    final raw = await openDatabase(dbPath, readOnly: true);
    final tables = await raw.query('sqlite_master', where: "type = 'table'");
    final names = <String>{for (final row in tables) row['name']! as String};
    expect(names, isNot(contains('group_items')));
    expect(names, contains('type_rules'));
    final meta = await raw.query('library_meta');
    expect(meta.any((row) => row['key'] == 'v3_migrated_at'), isTrue);
    await raw.close();

    await dataDir.delete(recursive: true);
  });
}
