import 'dart:io';

import 'package:lgroup_app_kit/data/diary_page_file.dart';
import 'package:lgroup_app_kit/data/diary_pages.dart';
import 'package:lgroup_app_kit/data/diary_repository.dart';
import 'package:lgroup_app_kit/data/diary_segment_file.dart';
import 'package:lgroup_app_kit/data/diary_segment_markdown.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  late Directory directory;
  late DiaryRepository repository;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfiNoIsolate;
  });

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('do_builder_diary_repo_');
    repository = DiaryRepository(directory);
  });

  tearDown(() async {
    if (await directory.exists()) {
      await directory.delete(recursive: true);
    }
  });

  /// 日索引：`<数据目录>/<日期>/<日期>.md`，只存引用行。
  File indexFile(String dateKey) =>
      File(p.join(directory.path, dateKey, '$dateKey.md'));

  /// 页正文：`<日期>/pages/<页 id>/content.md`。
  File pageContentFile(String dateKey, String pageId) => File(
    p.join(
      directory.path,
      dateKey,
      DiaryPageFile.pagesDirectoryName,
      pageId,
      DiaryPageFile.contentFileName,
    ),
  );

  Directory pageDirectory(String dateKey, String pageId) => Directory(
    p.join(directory.path, dateKey, DiaryPageFile.pagesDirectoryName, pageId),
  );

  test(
    'saves diary content into a page file and keeps the index to refs',
    () async {
      const content = '# 今天\n\n- 完成 Markdown 编辑器\n- 数据写入 data/diary';
      await repository.save('2026-10-28', content);

      // 日索引只是有序清单：有引用行，没有正文。
      final index = indexFile('2026-10-28');
      expect(await index.exists(), isTrue);
      final indexText = await index.readAsString();
      expect(indexText, contains('](pages/'));
      expect(indexText, contains('/content.md)'));
      expect(indexText, isNot(contains('完成 Markdown 编辑器')));

      // 正文落在页文件里，头部带 id。
      final day = await repository.loadDay('2026-10-28');
      expect(day.pages, hasLength(1));
      final page = day.pages.single;
      expect(page.id, startsWith('pg_'));
      expect(page.body.trim(), content);

      final pageFile = pageContentFile('2026-10-28', page.id);
      expect(await pageFile.exists(), isTrue);
      final pageText = await pageFile.readAsString();
      expect(pageText, startsWith('<!-- page id="${page.id}"'));
      expect(pageText, contains('完成 Markdown 编辑器'));

      // 兼容层读回来的正文用页标记拼装，不再是内联碎片。
      final loaded = await repository.contentFor('2026-10-28');
      expect(loaded, contains('<!-- page:start id="${page.id}"'));
      expect(loaded, contains(content));
      expect(await repository.entryDates(), {'2026-10-28'});

      // 不再写旧的平铺文件。
      expect(
        await File(p.join(directory.path, '2026-10-28.md')).exists(),
        isFalse,
      );
    },
  );

  test('removes the index and page files when empty', () async {
    await repository.save('2026-10-28', '# 内容');
    final page = (await repository.loadDay('2026-10-28')).pages.single;

    await repository.save('2026-10-28', '   \n');

    expect(await indexFile('2026-10-28').exists(), isFalse);
    expect(await pageContentFile('2026-10-28', page.id).exists(), isFalse);
    expect(await repository.contentFor('2026-10-28'), isEmpty);
    expect(await repository.entryDates(), isEmpty);
  });

  test('keeps an empty default first page when child pages exist', () async {
    const dateKey = '2026-10-28';
    await repository.saveDay(
      dateKey,
      const DiaryDay(
        dateKey: dateKey,
        pages: [
          DiaryPage(id: 'pg_default1', title: '', body: ''),
          DiaryPage(id: 'pg_child001', title: '子页', body: '子页正文'),
        ],
      ),
    );

    expect(await pageContentFile(dateKey, 'pg_default1').exists(), isTrue);
    expect(
      await indexFile(dateKey).readAsString(),
      contains('- [未命名页](pages/pg_default1/content.md)'),
    );

    // 读取时默认页仍在第一位，不会被子页顶替；contentFor 也保留它的页标记。
    final day = await repository.loadDay(dateKey);
    expect(day.pages.map((page) => page.id), ['pg_default1', 'pg_child001']);
    expect(day.pages.first.title, isEmpty);
    expect(day.pages.first.body, isEmpty);
    final composed = await repository.contentFor(dateKey);
    expect(composed, contains('<!-- page:start id="pg_default1"'));
    expect(
      DiaryPages.split(composed).map((page) => page.id),
      ['pg_default1', 'pg_child001'],
    );

    // 编辑子页再次保存后，默认页仍保留在第一页且目录不丢。
    await repository.saveDay(
      dateKey,
      const DiaryDay(
        dateKey: dateKey,
        pages: [
          DiaryPage(id: 'pg_default1', title: '', body: ''),
          DiaryPage(id: 'pg_child001', title: '子页', body: '修改后的正文'),
        ],
      ),
    );
    expect(await pageContentFile(dateKey, 'pg_default1').exists(), isTrue);
    final reloaded = await repository.loadDay(dateKey);
    expect(reloaded.pages.map((page) => page.id), [
      'pg_default1',
      'pg_child001',
    ]);
  });

  test('keeps the day folder when it still holds other files', () async {
    await repository.save('2026-10-28', '# 内容');
    final dayDirectory = Directory(p.join(directory.path, '2026-10-28'));
    final extra = File(p.join(dayDirectory.path, '备注.md'));
    await extra.writeAsString('另一份资料');

    await repository.save('2026-10-28', '');

    expect(await dayDirectory.exists(), isTrue);
    expect(await extra.exists(), isTrue);
    expect(await repository.entryDates(), isEmpty);
  });

  group('旧平铺布局兼容', () {
    test('读取旧文件时不搬动它', () async {
      final legacy = File(p.join(directory.path, '2026-10-27.md'));
      await legacy.writeAsString('# 旧日记');

      final day = await repository.loadDay('2026-10-27');
      expect(day.pages, hasLength(1));
      expect(day.pages.single.body, '# 旧日记');
      expect(day.pages.single.title, isEmpty);
      expect(await repository.contentFor('2026-10-27'), contains('# 旧日记'));
      expect(await repository.entryDates(), {'2026-10-27'});
      expect(await legacy.exists(), isTrue);
      expect(
        await Directory(p.join(directory.path, '2026-10-27')).exists(),
        isFalse,
      );
    });

    test('写入旧文件时顺手搬进日期目录，不留两份', () async {
      final legacy = File(p.join(directory.path, '2026-10-27.md'));
      await legacy.writeAsString('# 旧日记');

      await repository.save('2026-10-27', '# 新内容');

      final moved = indexFile('2026-10-27');
      expect(await legacy.exists(), isFalse);
      final indexText = await moved.readAsString();
      expect(indexText, contains('](pages/'));
      expect(indexText, isNot(contains('# 新内容')));

      final day = await repository.loadDay('2026-10-27');
      expect(day.pages.single.body.trim(), '# 新内容');
      expect(await repository.entryDates(), {'2026-10-27'});
    });

    test('保存升级旧平铺碎片后删掉残留的 seg 文件', () async {
      final dayDirectory = Directory(p.join(directory.path, '2026-10-29'));
      await dayDirectory.create(recursive: true);
      await File(p.join(dayDirectory.path, '2026-10-29.md'))
          .writeAsString('- [旧任务](seg_a1.md)\n');
      final flat = File(p.join(dayDirectory.path, 'seg_a1.md'));
      await flat.writeAsString(
        '<!-- segment:start id="seg_a1" title="旧任务" -->\n'
        '正文\n'
        '<!-- segment:end -->',
      );

      await repository.save(
        '2026-10-29',
        await repository.contentFor('2026-10-29'),
      );

      expect(await flat.exists(), isFalse);
      final day = await repository.loadDay('2026-10-29');
      expect(day.pages.single.title, '旧任务');
      expect(day.pages.single.body.trim(), '正文');
    });

    test('migrateToDirectoryLayout 搬迁全部旧文件且可重复执行', () async {
      await File(p.join(directory.path, '2026-10-25.md')).writeAsString('A');
      await File(p.join(directory.path, '2026-10-26.md')).writeAsString('B');
      await repository.save('2026-10-28', 'C');

      expect(await repository.migrateToDirectoryLayout(), 2);
      expect((await repository.loadDay('2026-10-25')).pages.single.body, 'A');
      expect((await repository.loadDay('2026-10-26')).pages.single.body, 'B');
      expect((await repository.loadDay('2026-10-28')).pages.single.body, 'C');
      expect(
        await File(p.join(directory.path, '2026-10-25.md')).exists(),
        isFalse,
      );
      expect(await indexFile('2026-10-25').exists(), isTrue);
      expect(await repository.entryDates(), {
        '2026-10-25',
        '2026-10-26',
        '2026-10-28',
      });

      // 已是新布局，再跑一次什么都不搬。
      expect(await repository.migrateToDirectoryLayout(), 0);
    });
  });

  group('页模型（一天多页）', () {
    const dateKey = '2026-10-28';

    const inline =
        '早上开会。\n\n'
        '<!-- segment:start id="seg_a1" title="国债利率" status="doing" -->\n'
        '正文内容\n'
        '<!-- segment:end -->\n\n'
        '收尾。';

    test('保存时旧内联碎片拆成一页一目录，索引只留引用行', () async {
      await repository.save(dateKey, inline);

      final indexText = await indexFile(dateKey).readAsString();
      expect(indexText, contains('- [国债利率](pages/pg_a1/content.md)'));
      expect(indexText, isNot(contains('segment:start')));
      expect(indexText, isNot(contains('早上开会。')));
      expect(indexText, isNot(contains('收尾。')));

      final pageText = await pageContentFile(dateKey, 'pg_a1').readAsString();
      expect(pageText, contains('id="pg_a1"'));
      expect(pageText, contains('title="国债利率"'));
      expect(pageText, contains('status="doing"'));
      expect(pageText, contains('正文内容'));

      // 平铺形态不留副本。
      expect(
        await File(p.join(directory.path, dateKey, 'seg_a1.md')).exists(),
        isFalse,
      );

      final day = await repository.loadDay(dateKey);
      expect(day.pages.map((page) => page.title), ['', '国债利率', '']);

      // 读回来是页标记拼装形态（兼容层），不再是内联碎片。
      final loaded = await repository.contentFor(dateKey);
      expect(
        loaded,
        contains('<!-- page:start id="pg_a1" title="国债利率" status="doing"'),
      );
      expect(loaded, isNot(contains('segment:start')));
      expect(loaded.indexOf('早上开会。'), lessThan(loaded.indexOf('正文内容')));
      expect(loaded.indexOf('正文内容'), lessThan(loaded.indexOf('收尾。')));
    });

    test('旧的平铺碎片读得出来，保存后升级成页目录', () async {
      await Directory(p.join(directory.path, dateKey)).create(recursive: true);
      await indexFile(dateKey).writeAsString('- [国债利率](seg_a1.md)\n');
      await File(p.join(directory.path, dateKey, 'seg_a1.md')).writeAsString(
        DiarySegmentFile.serialize(
          DiarySegmentBlock(id: 'seg_a1', title: '国债利率', body: '正文内容'),
        ),
      );

      final loaded = await repository.contentFor(dateKey);
      expect(loaded, contains('正文内容'));
      expect(loaded, contains('title="国债利率"'));
      // 旧 seg_ id 换成同后缀的 pg_ id。
      expect(loaded, contains('id="pg_a1"'));

      await repository.save(dateKey, loaded);

      expect(await pageContentFile(dateKey, 'pg_a1').exists(), isTrue);
      final indexText = await indexFile(dateKey).readAsString();
      expect(indexText, contains('- [国债利率](pages/pg_a1/content.md)'));
    });

    test('删除页时它的整个目录一起消失', () async {
      await repository.save(dateKey, inline);
      final attachment = File(
        p.join(pageDirectory(dateKey, 'pg_a1').path, '会议记录.md'),
      );
      await attachment.writeAsString('# 会议记录\n');
      expect(await attachment.exists(), isTrue);

      final day = await repository.loadDay(dateKey);
      await repository.saveDay(
        dateKey,
        DiaryDay(
          dateKey: dateKey,
          pages: [
            for (final page in day.pages)
              if (page.id != 'pg_a1') page,
          ],
        ),
      );

      expect(await pageDirectory(dateKey, 'pg_a1').exists(), isFalse);
      expect(await attachment.exists(), isFalse);
      expect(
        await indexFile(dateKey).readAsString(),
        isNot(contains('(pages/pg_a1/content.md)')),
      );
    });

    test('目录形态的页也能读出来', () async {
      final folder = pageDirectory(dateKey, 'pg_a1');
      await folder.create(recursive: true);
      await File(p.join(folder.path, DiaryPageFile.contentFileName))
          .writeAsString(
            DiaryPageFile.serialize(
              const DiaryPage(
                id: 'pg_a1',
                title: '国债利率',
                body: '正文内容',
                status: 'doing',
                tags: ['会议', '排期'],
                created: '2026-10-28T09:12:00+08:00',
              ),
            ),
          );
      await indexFile(dateKey)
          .writeAsString('- [国债利率](pages/pg_a1/content.md)\n');

      final loaded = await repository.contentFor(dateKey);
      expect(
        loaded,
        contains(
          '<!-- page:start id="pg_a1" title="国债利率" status="doing" '
          'tags="会议,排期"',
        ),
      );
      expect(loaded, contains('正文内容'));

      final page = (await repository.loadDay(dateKey)).pages.single;
      expect(page.id, 'pg_a1');
      expect(page.status, 'doing');
      expect(page.tags, ['会议', '排期']);
      expect(page.created, '2026-10-28T09:12:00+08:00');
    });

    test('改标题重写引用行；删掉页会删掉页目录', () async {
      await repository.save(dateKey, inline);
      expect(await pageContentFile(dateKey, 'pg_a1').exists(), isTrue);

      final day = await repository.loadDay(dateKey);
      await repository.saveDay(
        dateKey,
        DiaryDay(
          dateKey: dateKey,
          pages: [
            for (final page in day.pages)
              page.id == 'pg_a1' ? page.copyWith(title: '国债') : page,
          ],
        ),
      );

      final indexText = await indexFile(dateKey).readAsString();
      expect(indexText, contains('- [国债](pages/pg_a1/content.md)'));
      expect(indexText, isNot(contains('国债利率')));
      expect(
        await pageContentFile(dateKey, 'pg_a1').readAsString(),
        contains('title="国债"'),
      );

      // 整页删掉后再保存，目录随引用一起消失。
      final reloaded = await repository.loadDay(dateKey);
      await repository.saveDay(
        dateKey,
        DiaryDay(
          dateKey: dateKey,
          pages: [
            for (final page in reloaded.pages)
              if (page.id != 'pg_a1') page,
          ],
        ),
      );
      expect(await pageDirectory(dateKey, 'pg_a1').exists(), isFalse);
      expect(await indexFile(dateKey).readAsString(), isNot(contains('国债')));
    });

    test('引用行指向的页缺失时保留其它页，不吞内容', () async {
      final folder = pageDirectory(dateKey, 'pg_ok');
      await folder.create(recursive: true);
      await File(p.join(folder.path, DiaryPageFile.contentFileName))
          .writeAsString(
            DiaryPageFile.serialize(
              const DiaryPage(id: 'pg_ok', title: '正常页', body: '正常内容'),
            ),
          );
      await indexFile(dateKey).writeAsString(
        '- [幽灵](pages/pg_ghost/content.md)\n'
        '- [正常页](pages/pg_ok/content.md)\n',
      );

      final loaded = await repository.contentFor(dateKey);
      expect(loaded, contains('正常内容'));
      expect(loaded, contains('title="正常页"'));
    });

    test('旧引用行指向的文件缺失时保留原行，不吞内容', () async {
      await Directory(p.join(directory.path, dateKey)).create(recursive: true);
      await indexFile(dateKey).writeAsString('- [幽灵](seg_ghost.md)');

      expect(
        await repository.contentFor(dateKey),
        contains('[幽灵](seg_ghost.md)'),
      );
    });

    test('迁移把内联碎片拆成独立文件，且可重复执行', () async {
      await File(p.join(directory.path, '$dateKey.md')).writeAsString(inline);

      expect(await repository.migrateToDirectoryLayout(), 1);

      final indexText = await indexFile(dateKey).readAsString();
      expect(indexText, contains('- [国债利率](seg_a1/content.md)'));
      expect(indexText, isNot(contains('segment:start')));
      expect(
        await File(p.join(directory.path, dateKey, 'seg_a1', 'content.md'))
            .exists(),
        isTrue,
      );

      // 迁移后正文内容不变，再跑一次什么都不做。
      final loaded = await repository.contentFor(dateKey);
      expect(loaded, contains('早上开会。'));
      expect(loaded, contains('正文内容'));
      expect(loaded, contains('收尾。'));
      expect(await repository.migrateToDirectoryLayout(), 0);
    });

    test('迁移把平铺碎片升级成目录形态', () async {
      await Directory(p.join(directory.path, dateKey)).create(recursive: true);
      await indexFile(dateKey).writeAsString('- [国债利率](seg_a1.md)\n');
      await File(p.join(directory.path, dateKey, 'seg_a1.md')).writeAsString(
        DiarySegmentFile.serialize(
          DiarySegmentBlock(id: 'seg_a1', title: '国债利率', body: '正文内容'),
        ),
      );

      expect(await repository.migrateToDirectoryLayout(), 1);
      expect(
        await File(p.join(directory.path, dateKey, 'seg_a1', 'content.md'))
            .exists(),
        isTrue,
      );
      expect(
        await File(p.join(directory.path, dateKey, 'seg_a1.md')).exists(),
        isFalse,
      );
      final indexText = await indexFile(dateKey).readAsString();
      expect(indexText, contains('- [国债利率](seg_a1/content.md)'));

      // 再跑一次不再算作改动。
      expect(await repository.migrateToDirectoryLayout(), 0);
    });

    test('appendSegment 追加成一天末尾的新页', () async {
      await repository.save(dateKey, '已有正文');
      await repository.appendSegment(
        dateKey,
        DiarySegmentMarkdown.newSegment(title: '追加', body: '追加内容', topic: '投资'),
      );

      final day = await repository.loadDay(dateKey);
      expect(day.pages, hasLength(2));
      expect(day.pages.first.body.trim(), '已有正文');
      expect(day.pages.last.title, '追加');
      expect(day.pages.last.body, '追加内容');
      expect(day.pages.last.id, startsWith('pg_'));

      final indexText = await indexFile(dateKey).readAsString();
      expect(indexText, contains('- [追加](pages/'));
      expect(indexText, isNot(contains('segment:start')));

      final content = await repository.contentFor(dateKey);
      expect(content.indexOf('已有正文'), lessThan(content.indexOf('追加内容')));
      // topic 属于已删除字段，页模型不再写进文件。
      expect(content, isNot(contains('topic=')));
    });

    test('一天多页各自成文件，顺序跟着正文', () async {
      const content =
          '<!-- segment:start id="seg_a" title="甲" -->\n'
          'A\n'
          '<!-- segment:end -->\n\n'
          '中间文字\n\n'
          '<!-- segment:start id="seg_b" title="乙" -->\n'
          'B\n'
          '<!-- segment:end -->';

      await repository.save(dateKey, content);

      final indexText = await indexFile(dateKey).readAsString();
      final aIndex = indexText.indexOf('pages/pg_a/content.md');
      final bIndex = indexText.indexOf('pages/pg_b/content.md');
      expect(aIndex, greaterThan(-1));
      expect(bIndex, greaterThan(aIndex));
      expect(await pageContentFile(dateKey, 'pg_a').exists(), isTrue);
      expect(await pageContentFile(dateKey, 'pg_b').exists(), isTrue);

      final loaded = await repository.contentFor(dateKey);
      expect(loaded.indexOf('\nA\n'), lessThan(loaded.indexOf('中间文字')));
      expect(loaded.indexOf('中间文字'), lessThan(loaded.indexOf('\nB\n')));
    });
  });

  test('migrates legacy sqlite diary entries', () async {
    final db = await databaseFactory.openDatabase(inMemoryDatabasePath);
    addTearDown(db.close);
    await db.execute('''
      CREATE TABLE diary_entries (
        date TEXT PRIMARY KEY,
        content TEXT NOT NULL,
        updated_at INTEGER NOT NULL
      )
    ''');
    await db.insert('diary_entries', {
      'date': '2026-10-27',
      'content': '# 旧日记',
      'updated_at': DateTime.now().millisecondsSinceEpoch,
    });

    await repository.migrateFromDatabase(db);

    // sqlite 内容写进日期目录；读取时按页模型拼装。
    expect(await indexFile('2026-10-27').exists(), isTrue);
    expect(await repository.contentFor('2026-10-27'), contains('# 旧日记'));
    expect((await repository.loadDay('2026-10-27')).pages.single.body, '# 旧日记');

    // 迁移完成后旧表应被删除：否则用户删掉这天日记后，下一次解锁又会
    // 从残留行把它写回来。
    final tables = await db.rawQuery(
      "SELECT name FROM sqlite_master WHERE type = 'table' "
      "AND name = 'diary_entries'",
    );
    expect(tables, isEmpty);
    await repository.save('2026-10-27', '');
    await repository.migrateFromDatabase(db);
    expect(await repository.contentFor('2026-10-27'), isEmpty);
  });
}
