import 'dart:io';

import 'package:dobuilder_app_kit/data/diary_meta_database.dart';
import 'package:dobuilder_app_kit/data/diary_topic_records.dart';
import 'package:dobuilder_app_kit/data/diary_topic_repository.dart';
import 'package:dobuilder_app_kit/data/diary_topic_variables.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfiNoIsolate;
  });

  late Directory directory;
  late DiaryMetaDatabase metaDb;
  late DiaryTopicRepository topics;
  late DiaryTopicRecordRepository records;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp(
      'do_builder_topic_records_',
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

  test('变量定义带稳定 id：改名保留 id，老数据无 id 时补发', () async {
    final topic = await topics.create(
      name: '咖啡记录',
      variables: [TopicVariable(name: '杯数', unit: '杯', scale: 0)],
    );
    final original = (await topics.variablesOf(topic.id)).single;
    expect(original.id, startsWith(TopicVariables.variableIdPrefix));

    await topics.setVariables(topic.id, [
      TopicVariable(id: original.id, name: '咖啡杯数', unit: '杯', scale: 0),
    ]);
    final renamed = (await topics.variablesOf(topic.id)).single;
    expect(renamed.name, '咖啡杯数');
    expect(renamed.id, original.id);

    await topics.setVariables(topic.id, [
      TopicVariable(name: '咖啡杯数', unit: '杯', scale: 0),
    ]);
    expect((await topics.variablesOf(topic.id)).single.id, original.id);
  });

  test('记录按日期倒序，汇总按变量 id 定点求和', () async {
    final topic = await topics.create(
      name: '咖啡记录',
      variables: [
        TopicVariable(name: '杯数', unit: '杯', scale: 0),
        TopicVariable(name: '花费', unit: '元', scale: 2),
      ],
    );
    final variables = await topics.variablesOf(topic.id);
    final cup = variables.firstWhere((variable) => variable.name == '杯数');
    final cost = variables.firstWhere((variable) => variable.name == '花费');

    await records.add(
      topicId: topic.id,
      dateKey: '2026-12-06',
      note: '昨天',
      values: {cup.id: TopicVariables.parseToMicros('2')!},
    );
    await records.add(
      topicId: topic.id,
      dateKey: '2026-12-07',
      note: '今天',
      values: {
        cup.id: TopicVariables.parseToMicros('1')!,
        cost.id: TopicVariables.parseToMicros('-35.5')!,
      },
    );

    final rows = await records.recordsFor(topic.id);
    expect(rows.map((row) => row.dateKey), ['2026-12-07', '2026-12-06']);
    expect(rows.first.note, '今天');

    final totals = await records.sumFor(topic.id);
    expect(totals[cup.id], TopicVariables.parseToMicros('3'));
    expect(totals[cost.id], TopicVariables.parseToMicros('-35.5'));
  });

  test('变量改名不改写历史记录，更新与删除只动目标记录', () async {
    final topic = await topics.create(
      name: '咖啡记录',
      variables: [TopicVariable(name: '杯数', unit: '杯', scale: 0)],
    );
    final variable = (await topics.variablesOf(topic.id)).single;
    final first = await records.add(
      topicId: topic.id,
      dateKey: '2026-12-06',
      note: '昨天的咖啡',
      values: {variable.id: TopicVariables.parseToMicros('1')!},
    );
    final second = await records.add(
      topicId: topic.id,
      dateKey: '2026-12-07',
      note: '今天的咖啡',
      values: {variable.id: TopicVariables.parseToMicros('2')!},
    );

    await topics.setVariables(topic.id, [
      TopicVariable(id: variable.id, name: '咖啡杯数', unit: '杯', scale: 0),
    ]);
    expect((await records.recordsFor(topic.id)), hasLength(2));
    expect(
      (await records.sumFor(topic.id))[variable.id],
      TopicVariables.parseToMicros('3'),
    );

    await records.update(
      second.id,
      dateKey: '2026-12-08',
      note: '改名后的备注',
      values: {variable.id: TopicVariables.parseToMicros('4')!},
    );
    expect(
      (await records.sumFor(topic.id))[variable.id],
      TopicVariables.parseToMicros('5'),
    );

    await records.delete(first.id);
    expect(await records.countFor(topic.id), 1);
    expect((await records.recordsFor(topic.id)).single.id, second.id);
  });
}
