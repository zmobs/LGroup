import 'dart:io';

import 'package:dobuilder_app_kit/core/formatters.dart';
import 'package:dobuilder_app_kit/data/diary_meta_database.dart';
import 'package:dobuilder_app_kit/data/diary_repository.dart';
import 'package:dobuilder_app_kit/data/diary_segment_markdown.dart';
import 'package:dobuilder_app_kit/data/diary_topic_progress_migration.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  group('旧模型兼容（已下线）', skip: '已由 pages_unified_v1 取代', () {
    late Directory directory;
    late DiaryMetaDatabase metaDb;
    late DiaryRepository diary;

    setUpAll(() {
      sqfliteFfiInit();
      databaseFactory = databaseFactoryFfiNoIsolate;
    });

    setUp(() async {
      directory = await Directory.systemTemp.createTemp(
        'do_builder_topic_progress_migration_',
      );
      metaDb = DiaryMetaDatabase(directory);
      diary = DiaryRepository(directory);
    });

    tearDown(() async {
      await metaDb.close();
      if (await directory.exists()) {
        await directory.delete(recursive: true);
      }
    });

    DiarySegmentBlock topicWithLogs() {
      final topic = DiarySegmentMarkdown.newSegment(
        title: '国债利率',
        global: true,
        created: DateTime(2026, 11, 10, 9, 0),
      );
      topic.logs.addAll([
        DiarySegmentMarkdown.newSegmentLog(time: DateTime(2026, 11, 12, 10, 0))
          ..text = '降息观察\n又降了 3bp',
        DiarySegmentMarkdown.newSegmentLog(time: DateTime(2026, 11, 13, 9, 30))
          ..text = '央行表态',
      ]);
      return topic;
    }

    test('主题内每条 log 拆成独立进展，按 log 日期落盘，主题 logs 清空', () async {
      final topic = topicWithLogs();
      await diary.save('2026-11-10', DiarySegmentMarkdown.joinBlocks([topic]));

      final changedDays = <String>[];
      final migration = DiaryTopicProgressMigration(
        repository: diary,
        metaDatabase: metaDb,
        onDayChanged: (dateKey, _) async => changedDays.add(dateKey),
      );
      expect(await migration.run(), 2);

      // 主题文件里 logs 已清空，仍是 global（主题身份不变）。
      final topicDay = DiarySegmentMarkdown.splitBlocks(
        await diary.contentFor('2026-11-10'),
      ).whereType<DiarySegmentBlock>().single;
      expect(topicDay.logs, isEmpty);
      expect(topicDay.isGlobal, isTrue);
      expect(topicDay.title, '国债利率');

      // 两条进展分别落到 log.time 的日期，带 topic 归属与创建时间。
      final day12 = DiarySegmentMarkdown.splitBlocks(
        await diary.contentFor('2026-11-12'),
      ).whereType<DiarySegmentBlock>().single;
      expect(day12.topic, '国债利率');
      expect(day12.title, '降息观察');
      expect(day12.body, '又降了 3bp');
      expect(day12.isGlobal, isFalse);

      final day13 = DiarySegmentMarkdown.splitBlocks(
        await diary.contentFor('2026-11-13'),
      ).whereType<DiarySegmentBlock>().single;
      expect(day13.title, '央行表态');

      expect(changedDays, contains('2026-11-12'));
      expect(changedDays, contains('2026-11-13'));

      expect(migration.lastReport.progressCount, 2);
      expect(migration.lastReport.topicCount, 1);
      expect(migration.lastReport.dates, contains('2026-11-10'));

      expect(await metaDb.readMeta(DiaryTopicProgressMigration.markerKey), '1');
    });

    test('log.id 派生段 id，重跑不产生重复进展', () async {
      final topic = topicWithLogs();
      await diary.save('2026-11-10', DiarySegmentMarkdown.joinBlocks([topic]));

      final migration = DiaryTopicProgressMigration(
        repository: diary,
        metaDatabase: metaDb,
      );
      expect(await migration.run(), 2);

      // 抹掉标记模拟"上次中途失败后重跑"，此时进展已存在。
      await metaDb.writeMeta(DiaryTopicProgressMigration.markerKey, '0');
      final before = DiarySegmentMarkdown.splitBlocks(
        await diary.contentFor('2026-11-12'),
      ).whereType<DiarySegmentBlock>().length;

      expect(await migration.run(), 0);
      final after = DiarySegmentMarkdown.splitBlocks(
        await diary.contentFor('2026-11-12'),
      ).whereType<DiarySegmentBlock>().length;
      expect(after, before);
    });

    test('无主题或主题无 logs 时不产生进展，仍打标记', () async {
      await diary.save('2026-11-10', '普通正文');
      final migration = DiaryTopicProgressMigration(
        repository: diary,
        metaDatabase: metaDb,
      );
      expect(await migration.run(), 0);
      expect(await metaDb.readMeta(DiaryTopicProgressMigration.markerKey), '1');
      expect(await diary.contentFor('2026-11-10'), '普通正文');
    });

    test('log 时间无效时落盘到主题创建日期', () async {
      final topic = DiarySegmentMarkdown.newSegment(
        title: '无时间主题',
        global: true,
        created: DateTime(2026, 11, 5, 8, 0),
      );
      final log = DiarySegmentMarkdown.newSegmentLog();
      log.time = '';
      log.text = '一条无时间进展';
      topic.logs.add(log);

      await diary.save('2026-11-05', DiarySegmentMarkdown.joinBlocks([topic]));
      final migration = DiaryTopicProgressMigration(
        repository: diary,
        metaDatabase: metaDb,
      );
      expect(await migration.run(), 1);

      final fallbackDay = DiarySegmentMarkdown.splitBlocks(
        await diary.contentFor('2026-11-05'),
      ).whereType<DiarySegmentBlock>().toList();
      expect(
        fallbackDay.any((b) => b.title == '一条无时间进展' && b.topic == '无时间主题'),
        isTrue,
      );
      expect(formatDateKey(DateTime(2026, 11, 5)), '2026-11-05');
    });
  });
}
