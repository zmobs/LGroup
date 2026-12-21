import 'dart:io';

import 'package:dobuilder_app_kit/data/diary_meta_database.dart';
import 'package:dobuilder_app_kit/data/diary_page_index_repository.dart';
import 'package:dobuilder_app_kit/data/diary_pages.dart';
import 'package:dobuilder_app_kit/data/diary_tag_repository.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  late Directory tempDirectory;
  late DiaryMetaDatabase metaDb;
  late DiaryTagRepository tags;
  late DiaryPageIndexRepository pageIndex;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfiNoIsolate;
  });

  setUp(() async {
    tempDirectory = await Directory.systemTemp.createTemp('do_builder_tags_');
    metaDb = DiaryMetaDatabase(tempDirectory);
    tags = DiaryTagRepository(metaDb);
    pageIndex = DiaryPageIndexRepository(metaDb);
  });

  tearDown(() async {
    await metaDb.close();
    if (await tempDirectory.exists()) {
      await tempDirectory.delete(recursive: true);
    }
  });

  test('ensureTag 重名合并（忽略大小写与空白），空名抛错', () async {
    final first = await tags.ensureTag('重要');
    final again = await tags.ensureTag(' 重要 ');
    expect(again.id, first.id);
    expect(await tags.listTags(), hasLength(1));
    expect(() => tags.ensureTag('   '), throwsArgumentError);
  });

  test('getTagByName 忽略大小写，未登记返回 null', () async {
    await tags.ensureTag('Focus');
    expect((await tags.getTagByName('focus'))!.name, 'Focus');
    expect(await tags.getTagByName('不存在'), isNull);
  });

  test('usageCounts 按页统计，大小写不敏感且去重', () async {
    await pageIndex.replaceDay('2026-11-10', [
      const DiaryPage(id: 'pg_1', title: '国债', body: '', tags: ['利率', '宏观']),
      const DiaryPage(id: 'pg_2', title: '复盘', body: '', tags: ['利率', '利率']),
    ]);
    await pageIndex.replaceDay('2026-11-11', [
      const DiaryPage(id: 'pg_3', title: '周记', body: '', tags: ['RATE']),
    ]);
    await tags.ensureTag('利率');
    await tags.ensureTag('宏观');
    await tags.ensureTag('RATE');

    final counts = await tags.usageCounts();
    expect(counts['利率'], 2);
    expect(counts['宏观'], 1);
    expect(counts['RATE'], 1);
  });

  test('deleteTag 删除目录并清掉所有页上的索引，不动页本身', () async {
    await pageIndex.replaceDay('2026-11-09', [
      const DiaryPage(id: 'pg_1', title: '国债', body: '', tags: ['国债', '利率']),
      const DiaryPage(id: 'pg_2', title: '周记', body: '', tags: ['国债']),
    ]);
    await tags.ensureTag('国债');
    await tags.ensureTag('利率');

    await tags.deleteTag('国债');

    expect(await tags.getTagByName('国债'), isNull);
    expect(await pageIndex.byTag('国债'), isEmpty);
    // 目录里的其它标签和页索引本身保留。
    expect(await tags.getTagByName('利率'), isNotNull);
    expect(await pageIndex.forDay('2026-11-09'), hasLength(2));
    expect((await pageIndex.forDay('2026-11-09')).first.tags, ['利率']);
  });

  test('标签可改名改色，重名抛错', () async {
    await tags.ensureTag('模型', colorArgb: 0xFF2196F3);
    await tags.renameTag('模型', '大模型');
    await tags.updateTagColor('大模型', 0xFFFF0000);

    final renamed = await tags.getTagByName('大模型');
    expect(renamed, isNotNull);
    expect(renamed!.color.toARGB32(), 0xFFFF0000);

    await tags.ensureTag('其它');
    expect(() => tags.renameTag('大模型', '其它'), throwsArgumentError);
  });
}
