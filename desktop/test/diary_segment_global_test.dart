import 'dart:io';

import 'package:dobuilder_app_kit/data/diary_meta_database.dart';
import 'package:dobuilder_app_kit/data/diary_segment_index_repository.dart';
import 'package:dobuilder_app_kit/data/diary_segment_markdown.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  group('旧模型兼容（已下线）', skip: 'segment_index 已在 schema v14 删除', () {
    setUpAll(() {
      sqfliteFfiInit();
      databaseFactory = databaseFactoryFfiNoIsolate;
    });

    test('旧标记里的 continues 属性被忽略，重写后不会残留', () {
      const legacy =
          '<!-- segment:start id="seg_1" title="写方案" topic="投资" '
          'continues="2026-11-18/seg_old" -->\n'
          '正文\n'
          '<!-- segment:end -->';

      final blocks = DiarySegmentMarkdown.splitBlocks(legacy);
      expect(blocks, hasLength(1));
      final segment = blocks.single as DiarySegmentBlock;
      expect(segment.topic, '投资');

      final rewritten = DiarySegmentMarkdown.joinBlocks(blocks);
      expect(rewritten, isNot(contains('continues')));
    });

    test('只有声明话题的 Segment 才进入跨日期时间线', () async {
      final directory = await Directory.systemTemp.createTemp(
        'do_builder_global_',
      );
      final metaDb = DiaryMetaDatabase(directory);
      final index = DiarySegmentIndexRepository(metaDb);
      addTearDown(() async {
        await metaDb.close();
        if (await directory.exists()) {
          await directory.delete(recursive: true);
        }
      });

      await index.replaceDay('2026-11-18', {
        'seg_a.md': DiarySegmentBlock(id: 'seg_a', title: '跨天记录一', topic: '投资'),
        'seg_b.md': DiarySegmentBlock(id: 'seg_b', title: '当天私事'),
      });
      await index.replaceDay('2026-11-19', {
        'seg_c.md': DiarySegmentBlock(id: 'seg_c', title: '跨天记录二', topic: '投资'),
      });

      final rows = await index.byTopic('投资');
      expect(rows.map((row) => row.segmentId), ['seg_c', 'seg_a']);
    });

    test('v8 库升级到 v9 后去掉 continues 列，数据保留', () async {
      final directory = await Directory.systemTemp.createTemp(
        'do_builder_meta_v9_',
      );
      final dbPath = p.join(directory.path, 'diary_annotations.db');

      final legacy = await databaseFactory.openDatabase(
        dbPath,
        options: OpenDatabaseOptions(
          version: 8,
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
              continues TEXT NOT NULL DEFAULT '',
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
            await db.execute(
              'CREATE INDEX idx_segment_index_continues '
              'ON segment_index(continues)',
            );
            await db.insert('segment_index', {
              'date_key': '2026-11-19',
              'file_name': 'seg_1.md',
              'segment_id': 'seg_1',
              'title': '写方案',
              'status': '',
              'topic': '投资',
              'created_at': 1773853440000,
              'updated_at': 1773853440000,
              'continues': '2026-11-18/seg_old',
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

      expect(await db.getVersion(), DiaryMetaDatabase.schemaVersion);
      final columns = await db.rawQuery('PRAGMA table_info(segment_index)');
      expect(columns.map((row) => row['name']), isNot(contains('continues')));
      final indexes = await db.rawQuery(
        "SELECT name FROM sqlite_master WHERE type='index'",
      );
      expect(
        indexes.map((row) => row['name']),
        isNot(contains('idx_segment_index_continues')),
      );
      final rows = await db.query('segment_index');
      expect(rows, hasLength(1));
      expect(rows.single['topic'], '投资');
    });
  });
}
