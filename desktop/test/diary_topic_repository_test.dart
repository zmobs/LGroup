import 'dart:io';

import 'package:dobuilder_app_kit/data/diary_meta_database.dart';
import 'package:dobuilder_app_kit/data/diary_page_index_repository.dart';
import 'package:dobuilder_app_kit/data/diary_segment_markdown.dart';
import 'package:dobuilder_app_kit/data/diary_topic_repository.dart';
import 'package:dobuilder_app_kit/data/diary_topic_variables.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfiNoIsolate;
  });

  late Directory directory;
  late DiaryMetaDatabase metaDb;
  late DiaryTopicRepository topics;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('do_builder_topic_');
    metaDb = DiaryMetaDatabase(directory);
    topics = DiaryTopicRepository(metaDb);
  });

  tearDown(() async {
    await metaDb.close();
    if (await directory.exists()) {
      await directory.delete(recursive: true);
    }
  });

  test('新建主题：去空白、生成 tp_ id、默认空说明与变量', () async {
    final topic = await topics.create(name: '  咖啡记录  ');

    expect(topic.name, '咖啡记录');
    expect(topic.id, startsWith('tp_'));
    expect(topic.id, hasLength(3 + 8));
    expect(topic.description, '');
    expect(topic.archivedAt, isNull);

    final loaded = await topics.byId(topic.id);
    expect(loaded, isNotNull);
    expect(loaded!.name, '咖啡记录');
    expect(await topics.byName('咖啡记录'), isNotNull);
    expect(await topics.byName('  咖啡记录 '), isNotNull);
    expect(await topics.byName(''), isNull);
  });

  test('名称唯一（忽略大小写），空名与重名都拒绝', () async {
    await topics.create(name: 'Coffee');
    await expectLater(topics.create(name: ' coffee '), throwsArgumentError);
    await expectLater(topics.create(name: '   '), throwsArgumentError);
    expect(await topics.list(), hasLength(1));
  });

  test('改名只动记录本身：id 不变，重名拒绝', () async {
    final topic = await topics.create(name: '咖啡记录');
    await topics.create(name: '读书笔记');

    await topics.rename(topic.id, '咖啡与花费');
    final renamed = await topics.byId(topic.id);
    expect(renamed!.name, '咖啡与花费');
    expect(renamed.id, topic.id);
    expect(
      renamed.createdAt.millisecondsSinceEpoch,
      topic.createdAt.millisecondsSinceEpoch,
    );

    await expectLater(topics.rename(topic.id, '读书笔记'), throwsArgumentError);
    // 只改大小写是允许的。
    final ascii = await topics.create(name: 'Reading');
    await topics.rename(ascii.id, 'READING');
    expect((await topics.byId(ascii.id))!.name, 'READING');
  });

  test('变量定义：按写入顺序读回，整体替换生效', () async {
    final topic = await topics.create(
      name: '咖啡记录',
      variables: [
        TopicVariable(name: '杯数', unit: '杯', scale: 0),
        TopicVariable(name: '花费', unit: '元', scale: 2),
        TopicVariable(name: '次数'),
      ],
    );

    final variables = await topics.variablesOf(topic.id);
    expect(variables.map((v) => v.name), ['杯数', '花费', '次数']);
    expect(variables[1].unit, '元');
    expect(variables[1].scale, 2);

    await topics.setVariables(topic.id, [
      TopicVariable(name: '卡路里', unit: 'kcal', scale: 1),
    ]);
    final replaced = await topics.variablesOf(topic.id);
    expect(replaced, hasLength(1));
    expect(replaced.single.name, '卡路里');
    expect(replaced.single.scale, 1);
  });

  test('变量改名不残留旧名字的行，稳定 id 不变', () async {
    final topic = await topics.create(
      name: '咖啡记录',
      variables: [TopicVariable(name: '杯数', unit: '杯', scale: 0)],
    );
    final original = (await topics.variablesOf(topic.id)).single;

    await topics.setVariables(topic.id, [
      TopicVariable(id: original.id, name: '咖啡杯数', unit: '杯', scale: 0),
    ]);

    // 主键是 (topic_id, name)：只按 variable_id 保留旧行会同时留下「杯数」，
    // 汇总端按名字读就会看到一个变量变成两条。
    final renamed = await topics.variablesOf(topic.id);
    expect(renamed, hasLength(1));
    expect(renamed.single.name, '咖啡杯数');
    expect(renamed.single.id, original.id);
  });

  test('非法变量定义拒绝，且不破坏已存变量', () async {
    final topic = await topics.create(
      name: '咖啡记录',
      variables: [TopicVariable(name: '杯数', unit: '杯', scale: 0)],
    );

    await expectLater(
      topics.setVariables(topic.id, [TopicVariable(name: 'a:b', scale: 0)]),
      throwsArgumentError,
    );
    await expectLater(
      topics.setVariables(topic.id, [TopicVariable(name: '花费', scale: 5)]),
      throwsArgumentError,
    );
    await expectLater(
      topics.setVariables(topic.id, [
        TopicVariable(name: '杯数'),
        TopicVariable(name: '杯数'),
      ]),
      throwsArgumentError,
    );
    await expectLater(
      topics.setVariables(topic.id, [
        for (var i = 0; i <= TopicVariables.maxVariables; i++)
          TopicVariable(name: '变量$i'),
      ]),
      throwsArgumentError,
    );

    final variables = await topics.variablesOf(topic.id);
    expect(variables.single.name, '杯数');
  });

  test('归档与恢复：默认列表不含归档，数据不删', () async {
    final topic = await topics.create(name: '咖啡记录');

    await topics.archive(topic.id);
    expect(await topics.list(), isEmpty);
    final archived = await topics.list(includeArchived: true);
    expect(archived.single.isArchived, isTrue);

    await topics.restore(topic.id);
    expect((await topics.list()).single.id, topic.id);
    expect((await topics.byId(topic.id))!.archivedAt, isNull);
  });

  test('清空派生索引不会清掉主题与变量定义', () async {
    final topic = await topics.create(
      name: '咖啡记录',
      variables: [TopicVariable(name: '杯数', unit: '杯', scale: 0)],
    );
    final db = await metaDb.database;
    final now = DateTime.now().millisecondsSinceEpoch;
    await db.insert('page_index', {
      'date_key': '2026-12-07',
      'page_id': 'pg_1',
      'file_name': 'pg_1',
      'title': '一杯',
      'status': '',
      'created_at': now,
      'updated_at': now,
    });
    await db.insert('page_tags', {
      'date_key': '2026-12-07',
      'page_id': 'pg_1',
      'tag': '咖啡',
    });

    await DiaryPageIndexRepository(metaDb).clear();

    expect(await db.query('page_index'), isEmpty);
    expect(await db.query('page_tags'), isEmpty);
    expect(await topics.list(), hasLength(1));
    expect(await topics.variablesOf(topic.id), hasLength(1));
  });

  test('v11 库升级到 v12：补列、建变量表、保留旧主题行', () async {
    final dbPath = p.join(directory.path, 'diary_annotations.db');
    final legacy = await databaseFactory.openDatabase(
      dbPath,
      options: OpenDatabaseOptions(
        version: 11,
        onCreate: (db, version) async {
          await db.execute('''
            CREATE TABLE topics (
              id TEXT PRIMARY KEY,
              name TEXT NOT NULL UNIQUE COLLATE NOCASE,
              created_at INTEGER NOT NULL,
              updated_at INTEGER NOT NULL
            )
          ''');
          await db.execute('''
            CREATE TABLE segment_index (
              date_key TEXT NOT NULL,
              file_name TEXT NOT NULL,
              segment_id TEXT NOT NULL,
              title TEXT NOT NULL DEFAULT '',
              status TEXT NOT NULL DEFAULT '',
              topic TEXT NOT NULL DEFAULT '',
              is_global INTEGER NOT NULL DEFAULT 0,
              created_at INTEGER,
              updated_at INTEGER NOT NULL,
              PRIMARY KEY (date_key, file_name)
            )
          ''');
          await db.insert('topics', {
            'id': 'tp_legacy',
            'name': '历史主题',
            'created_at': 0,
            'updated_at': 0,
          });
        },
      ),
    );
    await legacy.close();

    final db = await metaDb.database;
    expect(await db.getVersion(), DiaryMetaDatabase.schemaVersion);

    final topicColumns = {
      for (final row in await db.rawQuery('PRAGMA table_info(topics)'))
        row['name'] as String,
    };
    expect(topicColumns, containsAll(['description', 'archived_at']));

    final tables = await db.rawQuery(
      "SELECT name FROM sqlite_master WHERE type='table'",
    );
    final tableNames = tables.map((row) => row['name'] as String).toSet();
    expect(tableNames, contains('topic_variables'));
    expect(tableNames, contains('topic_records'));
    expect(tableNames, isNot(contains('segment_index')));

    final indexes = await db.rawQuery(
      "SELECT name FROM sqlite_master WHERE type='index'",
    );
    expect(
      indexes.map((row) => row['name']),
      contains('idx_topic_variables_topic'),
    );

    final rows = await db.query('topics');
    expect(rows.single['name'], '历史主题');
    expect(rows.single['description'], '');
    expect(rows.single['archived_at'], isNull);
  });

  test('碎片头部往返保留 topicName 快照', () {
    final segment = DiarySegmentMarkdown.newSegment(
      title: '下午拿铁',
      topic: 'tp_3f9c1a2b',
      topicName: '咖啡记录',
      deltas: '杯数:2',
    );
    final text = DiarySegmentMarkdown.joinBlocks([segment]);
    expect(text, contains('topic="tp_3f9c1a2b"'));
    expect(text, contains('topicName="咖啡记录"'));

    final blocks = DiarySegmentMarkdown.splitBlocks(text);
    final restored = blocks.whereType<DiarySegmentBlock>().single;
    expect(restored.topic, 'tp_3f9c1a2b');
    expect(restored.topicName, '咖啡记录');
    expect(restored.hasTopicName, isTrue);
  });
}
