import 'dart:io';

import 'package:dobuilder_app_kit/data/diary_meta_database.dart';
import 'package:dobuilder_app_kit/data/diary_topic_records.dart';
import 'package:dobuilder_app_kit/data/diary_topic_repository.dart';
import 'package:dobuilder_app_kit/data/diary_topic_variables.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  late Directory directory;
  late DiaryMetaDatabase metaDb;
  late DiaryTopicRepository topics;
  late DiaryTopicRecordRepository records;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfiNoIsolate;
  });

  setUp(() async {
    directory = await Directory.systemTemp.createTemp(
      'do_builder_topic_delete_',
    );
    metaDb = DiaryMetaDatabase(directory);
    topics = DiaryTopicRepository(metaDb);
    records = DiaryTopicRecordRepository(metaDb);
  });

  tearDown(() async {
    await metaDb.close();
    if (await directory.exists()) {
      await directory.delete(recursive: true);
    }
  });

  test('硬删主题级联删变量定义与全部记录，其它主题不受影响', () async {
    final target = await topics.create(
      name: '咖啡记录',
      variables: [TopicVariable(name: '杯数', unit: '杯', scale: 0)],
    );
    final other = await topics.create(
      name: '读书',
      variables: [TopicVariable(name: '页数', scale: 0)],
    );
    final targetVariable = (await topics.variablesOf(target.id)).single;
    final otherVariable = (await topics.variablesOf(other.id)).single;

    await records.add(
      topicId: target.id,
      dateKey: '2026-12-01',
      note: '拿铁',
      values: {targetVariable.id: TopicVariables.parseToMicros('1')!},
    );
    await records.add(
      topicId: other.id,
      dateKey: '2026-12-02',
      note: '两章',
      values: {otherVariable.id: TopicVariables.parseToMicros('20')!},
    );

    await topics.delete(target.id);

    expect(await topics.byId(target.id), isNull);
    expect(await topics.variablesOf(target.id), isEmpty);
    expect(await records.recordsFor(target.id), isEmpty);
    expect(await records.sumFor(target.id), isEmpty);

    expect(await topics.byId(other.id), isNotNull);
    expect(await records.recordsFor(other.id), hasLength(1));
    expect((await records.sumFor(other.id))[otherVariable.id], 200000);
  });
}
