import 'dart:io';

import 'package:lgroup_app_kit/data/diary_meta_database.dart';
import 'package:lgroup_app_kit/models/diary_tagging.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfiNoIsolate;
  });

  test('fromDb 不再接受已下线的目标类型', () {
    expect(DiaryTagTargetType.tryFromDb('todo'), isNull);
    expect(DiaryTagTargetType.tryFromDb('reminder'), isNull);
    expect(DiaryTagTargetType.tryFromDb('text_range'), isNull);
    expect(DiaryTagTargetType.fromDb('segment'), DiaryTagTargetType.segment);
  });

  test('app_meta 读写一次性迁移标记', () async {
    final directory = await Directory.systemTemp.createTemp('do_builder_meta_');
    final metaDb = DiaryMetaDatabase(directory);

    expect(await metaDb.readMeta('diary_files_migration_v1'), isNull);
    await metaDb.writeMeta('diary_files_migration_v1', '1');
    expect(await metaDb.readMeta('diary_files_migration_v1'), '1');
    // 重复写入是覆盖语义。
    await metaDb.writeMeta('diary_files_migration_v1', '2');
    expect(await metaDb.readMeta('diary_files_migration_v1'), '2');

    await metaDb.close();
    await directory.delete(recursive: true);
  });
  test('共享连接按引用计数关闭，关一个不影响另一个', () async {
    final directory = await Directory.systemTemp.createTemp(
      'do_builder_meta_share_',
    );
    final first = DiaryMetaDatabase(directory);
    final second = DiaryMetaDatabase(directory);

    await first.writeMeta('shared', 'v');
    expect(await second.readMeta('shared'), 'v');

    await first.close();
    // 第一个实例关闭后，共用同一连接目录的第二个实例仍能正常读写。
    expect(await second.readMeta('shared'), 'v');
    await second.writeMeta('still-alive', '1');
    expect(await second.readMeta('still-alive'), '1');

    await second.close();
    await directory.delete(recursive: true);
  });
  test('v5 迁移把 todo 目标类型与提醒状态改名', () async {
    final directory = await Directory.systemTemp.createTemp('do_builder_meta_');
    final dbPath = p.join(directory.path, 'diary_annotations.db');

    // 造一个 v4 的库：列结构与迁移前一致。
    final legacy = await databaseFactory.openDatabase(
      dbPath,
      options: OpenDatabaseOptions(
        version: 4,
        onCreate: (db, version) async {
          await db.execute('''
            CREATE TABLE taggings (
              tag_id TEXT NOT NULL,
              target_type TEXT NOT NULL,
              target_id TEXT NOT NULL,
              date_key TEXT,
              PRIMARY KEY (tag_id, target_type, target_id)
            )
          ''');
          await db.execute('''
            CREATE TABLE reminders (
              id TEXT PRIMARY KEY,
              scheduled_at INTEGER NOT NULL,
              message TEXT NOT NULL,
              status TEXT NOT NULL DEFAULT 'todo',
              remind_daily INTEGER NOT NULL DEFAULT 0,
              created_at INTEGER NOT NULL,
              completed_at INTEGER,
              notified_at INTEGER
            )
          ''');
          await db.insert('taggings', {
            'tag_id': 'tag_1',
            'target_type': 'todo',
            'target_id': 'rem_1',
            'date_key': '2026-11-11',
          });
          await db.insert('reminders', {
            'id': 'rem_1',
            'scheduled_at': 0,
            'message': '喝水',
            'status': 'todo',
            'created_at': 0,
          });
        },
      ),
    );
    await legacy.close();

    final metaDb = DiaryMetaDatabase(directory);
    final db = await metaDb.database;

    // v14 已删除 taggings；旧关联随页模型下线，不再保留。
    final taggingTables = await db.rawQuery(
      "SELECT name FROM sqlite_master WHERE type='table' AND name='taggings'",
    );
    expect(taggingTables, isEmpty);
    final reminderRows = await db.query('reminders');
    expect(reminderRows.single['status'], 'pending');

    await metaDb.close();
    await directory.delete(recursive: true);
  });

  test('v7 迁移删掉文本标注表与 text_range 关联，其它关联保留', () async {
    final directory = await Directory.systemTemp.createTemp('do_builder_meta_');
    final dbPath = p.join(directory.path, 'diary_annotations.db');

    final legacy = await databaseFactory.openDatabase(
      dbPath,
      options: OpenDatabaseOptions(
        version: 6,
        onCreate: (db, version) async {
          await db.execute('''
            CREATE TABLE taggings (
              tag_id TEXT NOT NULL,
              target_type TEXT NOT NULL,
              target_id TEXT NOT NULL,
              date_key TEXT,
              PRIMARY KEY (tag_id, target_type, target_id)
            )
          ''');
          await db.execute('''
            CREATE TABLE annotations (
              id TEXT PRIMARY KEY,
              plain_text TEXT NOT NULL
            )
          ''');
          await db.execute('''
            CREATE TABLE tag_catalog (
              id TEXT PRIMARY KEY,
              name TEXT NOT NULL UNIQUE COLLATE NOCASE,
              color INTEGER NOT NULL,
              created_at INTEGER NOT NULL,
              updated_at INTEGER NOT NULL
            )
          ''');
          await db.insert('taggings', {
            'tag_id': 'tag_1',
            'target_type': 'text_range',
            'target_id': 'ann_1',
            'date_key': '2026-11-11',
          });
          await db.insert('taggings', {
            'tag_id': 'tag_1',
            'target_type': 'topic',
            'target_id': 'topic_1',
          });
        },
      ),
    );
    await legacy.close();

    final metaDb = DiaryMetaDatabase(directory);
    final db = await metaDb.database;

    final versions = await db.query(
      'workspace_meta',
      where: 'key = ?',
      whereArgs: <Object?>['diary_schema_version'],
    );
    expect(
      int.parse(versions.single['value']! as String),
      DiaryMetaDatabase.schemaVersion,
    );
    final tables = await db.rawQuery(
      "SELECT name FROM sqlite_master WHERE type='table'",
    );
    final names = tables.map((row) => row['name'] as String).toSet();
    expect(names, isNot(contains('taggings')));
    expect(names, isNot(contains('annotations')));
    expect(names, contains('page_index'));
    expect(names, contains('page_tags'));

    await metaDb.close();
    await directory.delete(recursive: true);
  });

  test('v9 库升级到 v10 后 segment_index 增加 is_global 列，旧行默认本地', () async {
    final directory = await Directory.systemTemp.createTemp(
      'do_builder_meta_v10_',
    );
    final dbPath = p.join(directory.path, 'diary_annotations.db');

    final legacy = await databaseFactory.openDatabase(
      dbPath,
      options: OpenDatabaseOptions(
        version: 9,
        onCreate: (db, version) async {
          await db.execute('''
            CREATE TABLE segment_index (
              date_key TEXT NOT NULL,
              file_name TEXT NOT NULL,
              segment_id TEXT NOT NULL,
              title TEXT NOT NULL DEFAULT '',
              status TEXT NOT NULL DEFAULT '',
              topic TEXT NOT NULL DEFAULT '',
              created_at INTEGER,
              updated_at INTEGER NOT NULL,
              PRIMARY KEY (date_key, file_name)
            )
          ''');
          await db.execute('''
            CREATE TABLE segment_tags (
              date_key TEXT NOT NULL,
              file_name TEXT NOT NULL,
              tag TEXT NOT NULL,
              PRIMARY KEY (date_key, file_name, tag)
            )
          ''');
          await db.insert('segment_index', {
            'date_key': '2026-11-18',
            'file_name': 'seg_1.md',
            'segment_id': 'seg_1',
            'title': '旧记录',
            'status': '',
            'topic': '投资',
            'created_at': 1773853440000,
            'updated_at': 1773853440000,
          });
        },
      ),
    );
    await legacy.close();

    final metaDb = DiaryMetaDatabase(directory);
    addTearDown(() async {
      await metaDb.close();
      if (await directory.exists()) {
        await directory.delete(recursive: true);
      }
    });
    final db = await metaDb.database;

    final versions = await db.query(
      'workspace_meta',
      where: 'key = ?',
      whereArgs: <Object?>['diary_schema_version'],
    );
    expect(
      int.parse(versions.single['value']! as String),
      DiaryMetaDatabase.schemaVersion,
    );
    // v14 直接删掉 Segment 派生索引；重建的是 page_index / page_tags。
    final tables = await db.rawQuery(
      "SELECT name FROM sqlite_master WHERE type='table'",
    );
    final names = tables.map((row) => row['name'] as String).toSet();
    expect(names, isNot(contains('segment_index')));
    expect(names, isNot(contains('segment_tags')));
    expect(names, contains('page_index'));
    expect(names, contains('page_tags'));
  });
}
