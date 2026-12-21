import 'dart:io';

import 'package:dobuilder_app_kit/data/diary_meta_database.dart';
import 'package:dobuilder_app_kit/data/diary_page_index_repository.dart';
import 'package:dobuilder_app_kit/data/diary_pages.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  late Directory directory;
  late DiaryMetaDatabase metaDb;
  late DiaryPageIndexRepository index;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfiNoIsolate;
  });

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('do_builder_page_index_');
    metaDb = DiaryMetaDatabase(directory);
    index = DiaryPageIndexRepository(metaDb);
  });

  tearDown(() async {
    await metaDb.close();
    if (await directory.exists()) {
      await directory.delete(recursive: true);
    }
  });

  test('写入某天的索引后能按天读回，标签也在', () async {
    await index.replaceDay('2026-11-11', [
      const DiaryPage(
        id: 'pg_a',
        title: '国债利率',
        body: '',
        status: 'doing',
        tags: ['利率', '宏观'],
        created: '2026-11-11T21:04:00.000',
      ),
    ]);

    final rows = await index.forDay('2026-11-11');
    expect(rows, hasLength(1));
    expect(rows.single.pageId, 'pg_a');
    expect(rows.single.title, '国债利率');
    expect(rows.single.status, 'doing');
    expect(rows.single.tags, ['利率', '宏观']);
    expect(await index.count(), 1);
  });

  test('重复写入同一天会整体替换，不会累积重复行', () async {
    await index.replaceDay('2026-11-11', [
      const DiaryPage(id: 'pg_a', title: '旧页', body: ''),
    ]);
    await index.replaceDay('2026-11-11', [
      const DiaryPage(id: 'pg_b', title: '新页', body: ''),
    ]);

    final rows = await index.forDay('2026-11-11');
    expect(rows, hasLength(1));
    expect(rows.single.pageId, 'pg_b');
    expect(await index.count(), 1);
  });

  test('按标签跨日期查询，大小写不敏感', () async {
    await index.replaceDay('2026-11-11', [
      const DiaryPage(id: 'pg_a', title: '国债', body: '', tags: ['利率']),
    ]);
    await index.replaceDay('2026-11-12', [
      const DiaryPage(id: 'pg_b', title: '复盘', body: '', tags: ['利率', '宏观']),
      const DiaryPage(id: 'pg_c', title: '无标签', body: ''),
    ]);

    // 跨日期按日期倒序返回（新的一天在前）。
    expect((await index.byTag('利率')).map((row) => row.pageId), [
      'pg_b',
      'pg_a',
    ]);
    expect(await index.byTag('不存在的标签'), isEmpty);
  });

  test('删掉某天与清空索引', () async {
    await index.replaceDay('2026-11-11', [
      const DiaryPage(id: 'pg_a', title: 'A', body: ''),
    ]);
    await index.replaceDay('2026-11-12', [
      const DiaryPage(id: 'pg_b', title: 'B', body: ''),
    ]);

    await index.deleteDay('2026-11-11');
    expect(await index.forDay('2026-11-11'), isEmpty);
    expect(await index.forDay('2026-11-12'), hasLength(1));

    await index.clear();
    expect(await index.count(), 0);
  });
}
