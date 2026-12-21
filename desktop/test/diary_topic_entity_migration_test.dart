import 'dart:io';

import 'package:dobuilder_app_kit/data/diary_meta_database.dart';
import 'package:dobuilder_app_kit/data/diary_repository.dart';
import 'package:dobuilder_app_kit/data/diary_segment_markdown.dart';
import 'package:dobuilder_app_kit/data/diary_topic_entity_migration.dart';
import 'package:dobuilder_app_kit/data/diary_topic_repository.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  group('旧模型兼容（已下线）', skip: '已由 pages_unified_v1 取代', () {
    late Directory directory;
    late DiaryMetaDatabase metaDb;
    late DiaryRepository diary;
    late DiaryTopicRepository topics;

    setUpAll(() {
      sqfliteFfiInit();
      databaseFactory = databaseFactoryFfiNoIsolate;
    });

    setUp(() async {
      directory = await Directory.systemTemp.createTemp(
        'do_builder_topic_entity_migration_',
      );
      metaDb = DiaryMetaDatabase(directory);
      diary = DiaryRepository(directory);
      topics = DiaryTopicRepository(metaDb);
    });

    tearDown(() async {
      await metaDb.close();
      if (await directory.exists()) {
        await directory.delete(recursive: true);
      }
    });

    DiaryTopicEntityMigration migrationWith(List<String> changedDays) {
      return DiaryTopicEntityMigration(
        repository: diary,
        metaDatabase: metaDb,
        topicRepository: topics,
        onDayChanged: (dateKey, _) async => changedDays.add(dateKey),
      );
    }

    DiarySegmentBlock topicSegment(
      String title, {
      String variables = '',
      bool global = true,
    }) {
      return DiarySegmentMarkdown.newSegment(
        title: title,
        global: global,
        variables: variables,
        created: DateTime(2026, 11, 10, 9),
      );
    }

    DiarySegmentBlock progressSegment(
      String title, {
      required String topic,
      String deltas = '',
    }) {
      return DiarySegmentMarkdown.newSegment(
        title: title,
        topic: topic,
        deltas: deltas,
        created: DateTime(2026, 11, 11, 10),
      );
    }

    test('全局碎片变主题记录，进展归属改 id，主题碎片降级为普通碎片', () async {
      await diary.save(
        '2026-11-10',
        DiarySegmentMarkdown.joinBlocks([
          topicSegment('咖啡记录', variables: '杯数:杯:0,花费:元:2'),
        ]),
      );
      await diary.save(
        '2026-11-11',
        DiarySegmentMarkdown.joinBlocks([
          progressSegment('下午拿铁', topic: '咖啡记录', deltas: '杯数:2'),
        ]),
      );
      await diary.save(
        '2026-11-12',
        DiarySegmentMarkdown.joinBlocks([progressSegment('临时记录', topic: '旅行')]),
      );
      await diary.save(
        '2026-11-13',
        DiarySegmentMarkdown.joinBlocks([topicSegment('')]),
      );

      final changedDays = <String>[];
      final migration = migrationWith(changedDays);
      expect(await migration.run(), 2);

      final all = await topics.list();
      expect(all.map((topic) => topic.name), containsAll(['咖啡记录', '旅行']));
      final coffee = await topics.byName('咖啡记录');
      expect(coffee, isNotNull);
      final variables = await topics.variablesOf(coffee!.id);
      expect(variables.map((variable) => variable.name), ['杯数', '花费']);
      expect(variables[1].scale, 2);

      // 主题碎片：身份迁走，文件保留为普通碎片。
      final day10 = DiarySegmentMarkdown.splitBlocks(
        await diary.contentFor('2026-11-10'),
      ).whereType<DiarySegmentBlock>().single;
      expect(day10.title, '咖啡记录');
      expect(day10.isGlobal, isFalse);
      expect(day10.hasVariables, isFalse);

      // 进展：topic 变 id，快照写正。
      final day11 = DiarySegmentMarkdown.splitBlocks(
        await diary.contentFor('2026-11-11'),
      ).whereType<DiarySegmentBlock>().single;
      expect(day11.topic, coffee.id);
      expect(day11.topicName, '咖啡记录');
      expect(day11.deltas, '杯数:2');

      // 孤儿归属：兜底建主题，内容不丢。
      final travel = await topics.byName('旅行');
      expect(travel, isNotNull);
      final day12 = DiarySegmentMarkdown.splitBlocks(
        await diary.contentFor('2026-11-12'),
      ).whereType<DiarySegmentBlock>().single;
      expect(day12.topic, travel!.id);

      // 空标题的全局碎片不成主题，只降级。
      final day13 = DiarySegmentMarkdown.splitBlocks(
        await diary.contentFor('2026-11-13'),
      ).whereType<DiarySegmentBlock>().single;
      expect(day13.isGlobal, isFalse);

      final report = migration.lastReport;
      expect(report.topicsCreated, 2);
      expect(report.orphanTopics, 1);
      expect(report.variablesWritten, 2);
      expect(report.segmentsRewritten, 2);
      expect(report.topicsDemoted, 2);
      expect(report.unnamedTopics, 1);
      expect(report.unresolvedTopics, 0);
      expect(report.dates, [
        '2026-11-10',
        '2026-11-11',
        '2026-11-12',
        '2026-11-13',
      ]);
      expect(changedDays, containsAll(report.dates));
      expect(await metaDb.readMeta(DiaryTopicEntityMigration.markerKey), '1');
    });

    test('重跑幂等：抹掉标记再跑不改文件、不建重复主题', () async {
      await diary.save(
        '2026-11-10',
        DiarySegmentMarkdown.joinBlocks([topicSegment('咖啡记录')]),
      );
      await diary.save(
        '2026-11-11',
        DiarySegmentMarkdown.joinBlocks([
          progressSegment('下午拿铁', topic: '咖啡记录'),
        ]),
      );

      final migration = migrationWith([]);
      expect(await migration.run(), 1);

      final before = {
        for (final dateKey in ['2026-11-10', '2026-11-11'])
          dateKey: await diary.contentFor(dateKey),
      };
      await metaDb.writeMeta(DiaryTopicEntityMigration.markerKey, '0');

      expect(await migration.run(), 0);
      expect(await topics.list(), hasLength(1));
      for (final entry in before.entries) {
        expect(await diary.contentFor(entry.key), entry.value);
      }
      expect(migration.lastReport.isEmpty, isTrue);
      expect(await metaDb.readMeta(DiaryTopicEntityMigration.markerKey), '1');
    });

    test('同名主题（忽略大小写）合并成一条，变量只写一次', () async {
      await diary.save(
        '2026-11-10',
        DiarySegmentMarkdown.joinBlocks([topicSegment('Coffee')]),
      );
      await diary.save(
        '2026-11-11',
        DiarySegmentMarkdown.joinBlocks([
          topicSegment('coffee', variables: '杯数:杯:0'),
        ]),
      );

      final migration = migrationWith([]);
      expect(await migration.run(), 1);
      final all = await topics.list();
      expect(all, hasLength(1));
      expect(await topics.variablesOf(all.single.id), hasLength(1));
      expect(migration.lastReport.topicsCreated, 1);
      expect(migration.lastReport.variablesWritten, 1);
    });

    test('指向不存在的 tp_ id 不改写，计入报告', () async {
      await diary.save(
        '2026-11-11',
        DiarySegmentMarkdown.joinBlocks([
          progressSegment('旧记录', topic: 'tp_deadbeef', deltas: '杯数:1'),
        ]),
      );
      final before = await diary.contentFor('2026-11-11');

      final migration = migrationWith([]);
      expect(await migration.run(), 0);
      expect(await diary.contentFor('2026-11-11'), before);
      expect(migration.lastReport.unresolvedTopics, 1);
      expect(migration.lastReport.segmentsRewritten, 0);
    });

    test('没有主题与归属时只打标记，不改内容', () async {
      await diary.save('2026-11-10', '普通正文');
      final migration = migrationWith([]);
      expect(await migration.run(), 0);
      expect(await diary.contentFor('2026-11-10'), '普通正文');
      expect(migration.lastReport.isEmpty, isTrue);
      expect(await metaDb.readMeta(DiaryTopicEntityMigration.markerKey), '1');
    });

    test('已打标记时直接返回，不读文件也不改报告之外的任何东西', () async {
      await metaDb.writeMeta(DiaryTopicEntityMigration.markerKey, '1');
      await diary.save(
        '2026-11-10',
        DiarySegmentMarkdown.joinBlocks([topicSegment('咖啡记录')]),
      );

      final migration = migrationWith([]);
      expect(await migration.run(), 0);
      expect(await topics.list(), isEmpty);
      expect(
        DiarySegmentMarkdown.splitBlocks(await diary.contentFor('2026-11-10'))
            .whereType<DiarySegmentBlock>()
            .single
            .isGlobal,
        isTrue,
      );
    });
  });
}
