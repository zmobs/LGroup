import 'dart:io';

import 'package:dobuilder_app_kit/data/diary_page_file.dart';
import 'package:dobuilder_app_kit/data/diary_pages.dart';
import 'package:dobuilder_app_kit/data/diary_repair.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

/// 日记对账：日索引（`<日期>.md`）与页目录（`pages/<页 id>/content.md`）之间的一致性。
void main() {
  late Directory dayDirectory;
  const mainFileName = '2026-11-11.md';
  const pageId = 'pg_a1b2c3d4';

  String pagePath(String id) => p.join(dayDirectory.path, 'pages', id);

  Future<File> writePage(
    String id, {
    String title = '国债利率',
    String body = '正文',
  }) async {
    final file = File(
      p.join(dayDirectory.path, DiaryPageFile.contentPathFor(id)),
    );
    await file.parent.create(recursive: true);
    await file.writeAsString(
      DiaryPageFile.serialize(DiaryPage(id: id, title: title, body: body)),
    );
    return file;
  }

  File indexFile() => File(p.join(dayDirectory.path, mainFileName));

  Future<void> writeIndex(String content) => indexFile().writeAsString(content);

  setUp(() async {
    dayDirectory = await Directory.systemTemp.createTemp('do_builder_repair_');
    await writePage(pageId);
    await writeIndex('# 2026-11-11\n\n- [国债利率](pages/$pageId/content.md)\n');
  });

  tearDown(() async {
    if (await dayDirectory.exists()) {
      await dayDirectory.delete(recursive: true);
    }
  });

  DiaryRepair repair() =>
      DiaryRepair(dayDirectory: dayDirectory, mainFileName: mainFileName);

  test('内容一致时没有需要处理的问题', () async {
    final report = await repair().run();
    expect(report.hasIssues, isFalse);
    expect(report.orphanSegments, isEmpty);
    expect(report.missingSegments, isEmpty);
    expect(report.staleTitles, isEmpty);
    expect(report.createdIndex, isFalse);
  });

  test('孤儿页只报告，不删除', () async {
    final orphan = await writePage('pg_b2c3d4e5', title: '孤儿页');

    final report = await repair().run();
    expect(report.orphanSegments, ['pg_b2c3d4e5']);
    expect(await orphan.exists(), isTrue);
    expect(report.hasIssues, isTrue);
  });

  test('引用行指向的页不存在时报告断链，并保留原行', () async {
    await Directory(pagePath(pageId)).delete(recursive: true);

    final report = await repair().run();
    expect(report.missingSegments, [pageId]);

    final main = await indexFile().readAsString();
    expect(main, contains('- [国债利率](pages/$pageId/content.md)'));
  });

  test('标题漂移会被改回页文件里的标题', () async {
    await writeIndex('# 2026-11-11\n\n- [旧标题](pages/$pageId/content.md)\n');

    final report = await repair().run();
    expect(report.staleTitles, [pageId]);
    final main = await indexFile().readAsString();
    expect(main, contains('- [国债利率](pages/$pageId/content.md)'));
    expect(main, isNot(contains('旧标题')));
  });

  test('fix 为 false 时只报告不改文件', () async {
    await writeIndex('# 2026-11-11\n\n- [旧标题](pages/$pageId/content.md)\n');

    final report = await repair().run(fix: false);
    expect(report.staleTitles, [pageId]);
    expect(await indexFile().readAsString(), contains('旧标题'));
  });

  test('索引丢失时按页目录重建引用清单', () async {
    await indexFile().delete();

    final report = await repair().run();
    expect(report.createdIndex, isTrue);
    expect(report.orphanSegments, isEmpty);

    final main = await indexFile().readAsString();
    expect(main, contains('- [国债利率](pages/$pageId/content.md)'));
  });

  test('索引丢失且没有页时不创建空索引', () async {
    await Directory(pagePath(pageId)).delete(recursive: true);
    await indexFile().delete();

    final report = await repair().run();
    expect(report.createdIndex, isFalse);
    expect(report.hasIssues, isFalse);
    expect(await indexFile().exists(), isFalse);
  });

  test('非页目录里的普通 Markdown 不会被当成页', () async {
    // 日期目录下的散装笔记、pages/ 下的散装文件、缺 content.md 的页目录都不是页。
    await File(p.join(dayDirectory.path, 'notes.md')).writeAsString('# 笔记');
    await File(p.join(dayDirectory.path, 'pages', 'stray.md'))
        .writeAsString('# 散装');
    final unfinished = Directory(p.join(dayDirectory.path, 'pages', 'pg_x'));
    await unfinished.create(recursive: true);
    await File(p.join(unfinished.path, 'other.md')).writeAsString('# 没有主文档');

    final report = await repair().run();
    expect(report.hasIssues, isFalse);
    expect(report.orphanSegments, isEmpty);
  });
}
