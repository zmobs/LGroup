import 'dart:io';

import 'package:dobuilder_app_kit/data/diary_meta_database.dart';
import 'package:dobuilder_app_kit/data/diary_repository.dart';
import 'package:dobuilder_app_kit/data/diary_segment_file.dart';
import 'package:dobuilder_app_kit/data/diary_segment_index_repository.dart';
import 'package:dobuilder_app_kit/data/diary_segment_markdown.dart';
import 'package:dobuilder_app_kit/data/diary_topic_repository.dart';
import 'package:dobuilder_app_kit/data/diary_topic_variable_renamer.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  group('旧模型兼容（已下线）', skip: '页模型下变量改名不重写记录', () {
    late Directory directory;
    late DiaryMetaDatabase metaDb;
    late DiaryRepository diary;
    late DiaryTopicRepository topics;
    late DiarySegmentIndexRepository index;

    setUpAll(() {
      sqfliteFfiInit();
      databaseFactory = databaseFactoryFfiNoIsolate;
    });

    setUp(() async {
      directory = await Directory.systemTemp.createTemp(
        'do_builder_topic_variable_rename_',
      );
      metaDb = DiaryMetaDatabase(directory);
      diary = DiaryRepository(directory);
      topics = DiaryTopicRepository(metaDb);
      index = DiarySegmentIndexRepository(metaDb);
    });

    tearDown(() async {
      await metaDb.close();
      if (await directory.exists()) {
        await directory.delete(recursive: true);
      }
    });

    Future<String> saveProgress(
      String dateKey, {
      required String topic,
      required String deltas,
      String title = '一条进展',
    }) async {
      final segment = DiarySegmentMarkdown.newSegment(
        title: title,
        topic: topic,
        deltas: deltas,
        created: DateTime.parse('${dateKey}T10:00:00'),
      );
      await diary.save(dateKey, DiarySegmentMarkdown.joinBlocks([segment]));
      return segment.id;
    }

    DiaryTopicVariableRenamer renamerWith(List<String> changedDays) {
      return DiaryTopicVariableRenamer(
        repository: diary,
        onDayChanged: (dateKey, content) async {
          changedDays.add(dateKey);
          final segments = <String, DiarySegmentBlock>{};
          for (final block in DiarySegmentMarkdown.splitBlocks(content)) {
            if (block is DiarySegmentBlock) {
              segments[DiarySegmentFile.fileNameFor(block.id)] = block;
            }
          }
          await index.replaceDay(dateKey, segments);
        },
      );
    }

    Future<DiarySegmentBlock> firstOn(String dateKey) async {
      return DiarySegmentMarkdown.splitBlocks(await diary.contentFor(dateKey))
          .whereType<DiarySegmentBlock>()
          .single;
    }

    test('改名只动归属该主题的进展，值与其它主题不受影响', () async {
      final topic = await topics.create(name: '咖啡记录');
      final other = await topics.create(name: '别的主题');
      await saveProgress(
        '2026-12-01',
        topic: topic.id,
        deltas: '杯数:2,花费:-35.5',
      );
      await saveProgress('2026-12-02', topic: topic.id, deltas: '杯数:1');
      await saveProgress('2026-12-03', topic: other.id, deltas: '杯数:9');

      final changedDays = <String>[];
      final report = await renamerWith(changedDays).renameVariables(
        topicId: topic.id,
        topicName: topic.name,
        renames: {'杯数': '杯数2'},
      );

      expect((await firstOn('2026-12-01')).deltas, '杯数2:2,花费:-35.5');
      expect((await firstOn('2026-12-02')).deltas, '杯数2:1');
      expect((await firstOn('2026-12-03')).deltas, '杯数:9');

      expect(report.daysChanged, 2);
      expect(report.segmentsChanged, 2);
      expect(report.keysRenamed, 2);
      expect(report.conflicts, 0);
      expect(changedDays, containsAll(['2026-12-01', '2026-12-02']));
    });

    test('汇总跟着改名走，总额不变（索引一并刷新）', () async {
      final topic = await topics.create(name: '咖啡记录', variables: const []);
      await saveProgress('2026-12-01', topic: topic.id, deltas: '杯数:2');
      await saveProgress('2026-12-02', topic: topic.id, deltas: '杯数:1');

      // 先建一次索引，模拟改名前的汇总。
      for (final dateKey in ['2026-12-01', '2026-12-02']) {
        final segments = <String, DiarySegmentBlock>{};
        for (final block in DiarySegmentMarkdown.splitBlocks(
          await diary.contentFor(dateKey),
        )) {
          if (block is DiarySegmentBlock) {
            segments[DiarySegmentFile.fileNameFor(block.id)] = block;
          }
        }
        await index.replaceDay(dateKey, segments);
      }
      expect((await index.sumForTopic(topic.id))['杯数'], 30000);

      await renamerWith([]).renameVariables(
        topicId: topic.id,
        topicName: topic.name,
        renames: {'杯数': '杯数2'},
      );

      final totals = await index.sumForTopic(topic.id);
      expect(totals.containsKey('杯数'), isFalse);
      expect(totals['杯数2'], 30000);
    });

    test('互换变量名不会撞成一条', () async {
      final topic = await topics.create(name: '咖啡记录');
      await saveProgress('2026-12-01', topic: topic.id, deltas: 'a:1,b:2');

      final report = await renamerWith([]).renameVariables(
        topicId: topic.id,
        topicName: topic.name,
        renames: {'a': 'b', 'b': 'a'},
      );

      expect((await firstOn('2026-12-01')).deltas, 'b:1,a:2');
      expect(report.keysRenamed, 2);
      expect(report.conflicts, 0);
    });

    test('两个旧键映射到同一新键时保留最后一条并计数', () async {
      final topic = await topics.create(name: '咖啡记录');
      await saveProgress('2026-12-01', topic: topic.id, deltas: 'a:1,b:2');

      final report = await renamerWith([]).renameVariables(
        topicId: topic.id,
        topicName: topic.name,
        renames: {'b': 'a'},
      );

      expect((await firstOn('2026-12-01')).deltas, 'a:2');
      expect(report.conflicts, 1);
    });

    test('迁移前的旧式名字归属也能匹配', () async {
      final topic = await topics.create(name: '咖啡记录');
      await saveProgress('2026-12-01', topic: '咖啡记录', deltas: '杯数:3');

      await renamerWith([]).renameVariables(
        topicId: topic.id,
        topicName: topic.name,
        renames: {'杯数': '杯数2'},
      );

      expect((await firstOn('2026-12-01')).deltas, '杯数2:3');
    });

    test('没有匹配的进展时不写文件', () async {
      final topic = await topics.create(name: '咖啡记录');
      await saveProgress('2026-12-01', topic: '别的主题', deltas: '杯数:3');
      final before = await diary.contentFor('2026-12-01');

      final report = await renamerWith([]).renameVariables(
        topicId: topic.id,
        topicName: topic.name,
        renames: {'杯数': '杯数2'},
      );

      expect(report.isEmpty, isTrue);
      expect(await diary.contentFor('2026-12-01'), before);
    });
  });
}
