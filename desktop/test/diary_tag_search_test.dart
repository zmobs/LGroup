import 'dart:io';

import 'package:dobuilder_app_kit/data/diary_meta_database.dart';
import 'package:dobuilder_app_kit/data/diary_page_index_repository.dart';
import 'package:dobuilder_app_kit/data/diary_pages.dart';
import 'package:dobuilder_app_kit/data/diary_tag_search.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  late Directory tempDirectory;
  late DiaryMetaDatabase metaDb;
  late DiaryPageIndexRepository pageIndex;
  late DiaryTagSearchService service;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfiNoIsolate;
  });

  setUp(() async {
    tempDirectory = await Directory.systemTemp.createTemp('do_builder_search_');
    metaDb = DiaryMetaDatabase(tempDirectory);
    pageIndex = DiaryPageIndexRepository(metaDb);
    service = DiaryTagSearchService(pageIndex: pageIndex);
  });

  tearDown(() async {
    await metaDb.close();
    if (await tempDirectory.exists()) {
      await tempDirectory.delete(recursive: true);
    }
  });

  test('命中来自页派生索引，返回页 id、展示名与日期', () async {
    await pageIndex.replaceDay('2026-11-10', [
      const DiaryPage(id: 'pg_a', title: '国债利率', body: '', tags: ['模型']),
      const DiaryPage(id: 'pg_b', title: '复盘', body: '', tags: ['其它']),
    ]);

    final hits = await service.search('模型');
    expect(hits, hasLength(1));
    expect(hits.single.pageId, 'pg_a');
    expect(hits.single.label, '国债利率');
    expect(hits.single.dateKey, '2026-11-10');
  });

  test('大小写不敏感，空标题回退为「未命名页」', () async {
    await pageIndex.replaceDay('2026-11-09', [
      const DiaryPage(id: 'pg_x', title: '', body: '', tags: ['Focus']),
    ]);

    final hits = await service.search('FOCUS');
    expect(hits, hasLength(1));
    expect(hits.single.label, '未命名页');
  });

  test('标签不打在页上时没有命中', () async {
    await pageIndex.replaceDay('2026-11-09', [
      const DiaryPage(id: 'pg_x', title: '无标签', body: ''),
    ]);
    expect(await service.search('不存在'), isEmpty);
  });
}
