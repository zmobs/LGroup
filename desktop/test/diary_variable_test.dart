import 'dart:io';

import 'package:lgroup_app_kit/data/diary_meta_database.dart';
import 'package:lgroup_app_kit/data/diary_variable_repository.dart';
import 'package:lgroup_app_kit/data/diary_variables.dart';
import 'package:lgroup/screens/diary_variable_dialogs.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfiNoIsolate;
  });

  late Directory directory;
  late DiaryMetaDatabase metaDb;
  late DiaryVariableRepository variables;
  late DiaryVariableRecordRepository records;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('lgroup_diary_variable_');
    metaDb = DiaryMetaDatabase(directory);
    variables = DiaryVariableRepository(metaDb);
    records = DiaryVariableRecordRepository(metaDb);
  });

  tearDown(() async {
    await metaDb.close();
    if (await directory.exists()) {
      await directory.delete(recursive: true);
    }
  });

  group('DiaryVariableRepository', () {
    test('声明、改名改单位，重名忽略大小写被拒绝', () async {
      final cup = await variables.create(name: '杯数', unit: '杯');
      expect(cup.id, startsWith('dv_'));
      expect(await variables.list(), hasLength(1));

      await variables.update(cup.id, name: '咖啡杯数', unit: '杯', scale: 0);
      final updated = await variables.byId(cup.id);
      expect(updated!.name, '咖啡杯数');
      expect(updated.id, cup.id);

      await variables.create(name: '体重', unit: 'kg', scale: 1);
      await expectLater(
        variables.create(name: '咖啡杯数'),
        throwsA(isA<ArgumentError>()),
      );
      await expectLater(
        variables.create(name: '体重'),
        throwsA(isA<ArgumentError>()),
      );
    });

    test('删除变量时级联删除它的变化记录', () async {
      final cup = await variables.create(name: '杯数', unit: '杯');
      final weight = await variables.create(name: '体重', unit: 'kg', scale: 1);
      await records.add(
        variableId: cup.id,
        dateKey: '2026-12-01',
        deltaMicros: DiaryVariables.toMicros(2, 0),
      );
      await records.add(
        variableId: weight.id,
        dateKey: '2026-12-01',
        deltaMicros: DiaryVariables.toMicros(1, 0),
      );

      await variables.delete(cup.id);
      expect(await variables.list(), hasLength(1));
      expect(await records.recordsFor(cup.id), isEmpty);
      expect(await records.recordsFor(weight.id), hasLength(1));
      expect(
        await records.totalMicrosFor(weight.id),
        DiaryVariables.toMicros(1, 0),
      );
    });
  });

  group('DiaryVariableRecordRepository', () {
    test('记录只存增量，累计值按日期顺序派生并给出操作后数值', () async {
      final cup = await variables.create(name: '杯数', unit: '杯');
      await records.add(
        variableId: cup.id,
        dateKey: '2026-12-01',
        deltaMicros: DiaryVariables.toMicros(2, 0),
        note: '早上',
      );
      await records.add(
        variableId: cup.id,
        dateKey: '2026-12-03',
        deltaMicros: DiaryVariables.toMicros(-1, 0),
        note: '喝多后减记',
      );
      await records.add(
        variableId: cup.id,
        dateKey: '2026-12-02',
        deltaMicros: DiaryVariables.toMicros(1, 0),
      );

      final list = await records.recordsFor(cup.id);
      // 最新在前：12-01 后为 2，12-02 后为 3，12-03 减 1 后为 2。
      expect(list.map((r) => r.dateKey), [
        '2026-12-03',
        '2026-12-02',
        '2026-12-01',
      ]);
      expect(list[0].totalAfterMicros, DiaryVariables.toMicros(2, 0));
      expect(list[1].totalAfterMicros, DiaryVariables.toMicros(3, 0));
      expect(list[2].totalAfterMicros, DiaryVariables.toMicros(2, 0));
      expect(
        await records.totalMicrosFor(cup.id),
        DiaryVariables.toMicros(2, 0),
      );

      // 某天可查询跨变量的当日变化。
      final day = await records.recordsOnDate('2026-12-02');
      expect(day, hasLength(1));
      expect(day.single.variableName, '杯数');
      expect(day.single.deltaMicros, DiaryVariables.toMicros(1, 0));
    });

    test('编辑与删除记录会重算累计值', () async {
      final cup = await variables.create(name: '杯数', unit: '杯');
      final first = await records.add(
        variableId: cup.id,
        dateKey: '2026-12-01',
        deltaMicros: DiaryVariables.toMicros(2, 0),
      );
      final second = await records.add(
        variableId: cup.id,
        dateKey: '2026-12-02',
        deltaMicros: DiaryVariables.toMicros(1, 0),
      );
      await records.update(
        second.id,
        dateKey: '2026-12-02',
        deltaMicros: DiaryVariables.toMicros(4, 0),
        note: '补记',
      );
      expect(
        await records.totalMicrosFor(cup.id),
        DiaryVariables.toMicros(6, 0),
      );
      await records.delete(first.id);
      expect(
        await records.totalMicrosFor(cup.id),
        DiaryVariables.toMicros(4, 0),
      );
    });

    test('格式化：小数位与单位，带符号增量显示', () {
      expect(
        DiaryVariables.formatMicros(
          DiaryVariables.toMicros(3550, 2),
          2,
          unit: '元',
        ),
        '35.50 元',
      );
      expect(
        DiaryVariables.formatSignedMicros(
          DiaryVariables.toMicros(-120, 2),
          2,
          unit: '元',
        ),
        '-1.20 元',
      );
      expect(
        DiaryVariables.parseToMicros('+0.5', 1),
        DiaryVariables.toMicros(5, 1),
      );
      expect(DiaryVariables.parseValue('1.25', 1), isNull);
    });
  });

  group('VariableRecordDialog', () {
    testWidgets('输入变化值后实时显示操作后的数值', (tester) async {
      final variable = DiaryVariable(
        id: 'dv_1',
        name: '体重',
        unit: 'kg',
        scale: 1,
        createdAt: DateTime(2026),
        updatedAt: DateTime(2026),
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: VariableRecordDialog(
              variable: variable,
              initialDateKey: '2026-12-01',
              baseTotalMicros: DiaryVariables.toMicros(700, 1),
            ),
          ),
        ),
      );
      expect(find.textContaining('当前 70.0 kg'), findsOneWidget);
      await tester.enterText(find.byType(TextField).first, '-0.5');
      await tester.pump();
      expect(find.textContaining('本次 -0.5 kg'), findsOneWidget);
      expect(find.textContaining('操作后 69.5 kg'), findsOneWidget);
    });

    testWidgets('非法数值不会提交', (tester) async {
      final variable = DiaryVariable(
        id: 'dv_1',
        name: '杯数',
        unit: '杯',
        scale: 0,
        createdAt: DateTime(2026),
        updatedAt: DateTime(2026),
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: VariableRecordDialog(
              variable: variable,
              initialDateKey: '2026-12-01',
              baseTotalMicros: 0,
            ),
          ),
        ),
      );
      await tester.enterText(find.byType(TextField).first, '1.5');
      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();
      expect(find.byType(VariableRecordDialog), findsOneWidget);
      expect(find.textContaining('请填写数字'), findsOneWidget);
    });
  });
}
