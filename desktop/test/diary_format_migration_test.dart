import 'dart:io';

import 'package:dobuilder_app_kit/data/diary_format_migration.dart';
import 'package:dobuilder_app_kit/data/diary_meta_database.dart';
import 'package:dobuilder_app_kit/data/diary_pages.dart';
import 'package:dobuilder_app_kit/data/diary_repository.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  late Directory directory;
  late DiaryRepository repository;
  late DiaryMetaDatabase metaDatabase;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfiNoIsolate;
  });

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('do_builder_diary_fmt_');
    repository = DiaryRepository(directory);
    metaDatabase = DiaryMetaDatabase(directory);
  });

  tearDown(() async {
    await metaDatabase.close();
    if (await directory.exists()) {
      await directory.delete(recursive: true);
    }
  });

  DiaryFormatMigration migration() =>
      DiaryFormatMigration(repository: repository, metaDatabase: metaDatabase);

  test('把旧 task 标记、状态别名、内联标签与提醒行改写成规范格式', () async {
    await metaDatabase.writeMeta(DiaryFormatMigration.reminderMarkerKey, '1');
    await File(p.join(directory.path, '2026-11-11.md')).writeAsString(
      '<!-- task:start id="t1" title="旧任务" status="in_progress" '
      'done="true" -->\n'
      '正文 [#重点]高亮[/#]\n'
      '<!-- task:log id="l1" time="2026-11-11T09:00:00.000" status="done" -->\n'
      '进展\n'
      '<!-- task:end -->\n'
      '- [ ] 20:30 交房租 <!-- r:8f3c -->\n',
    );

    expect(await migration().run(), 1);

    final mainFile = File(
      p.join(directory.path, '2026-11-11', '2026-11-11.md'),
    );
    expect(await mainFile.exists(), isTrue);
    final main = await mainFile.readAsString();
    expect(main, contains('- [旧任务](t1/content.md)'));

    final segmentFile = File(
      p.join(directory.path, '2026-11-11', 't1', 'content.md'),
    );
    final segmentText = await segmentFile.readAsString();
    expect(
      segmentText,
      contains('<!-- segment:start id="t1" title="旧任务" status="doing" -->'),
    );
    expect(
      segmentText,
      contains('<!-- segment:log id="l1" time="2026-11-11T09:00:00.000" -->'),
    );
    expect(segmentText, contains('正文 高亮'));
    expect(segmentText, contains('进展'));
    expect(segmentText, isNot(contains('task:')));
    expect(segmentText, isNot(contains('r:8f3c')));

    final inline = await repository.contentFor('2026-11-11');
    final page = DiaryPages.split(inline)
        .firstWhere((item) => item.title == '旧任务');
    expect(page.status, 'doing');
    expect(page.body, contains('正文 高亮'));
    expect(page.body, contains('进展'));
  });

  test('提醒还没入库时保留提醒行，不丢内容', () async {
    await File(p.join(directory.path, '2026-11-12.md'))
        .writeAsString('# 今天\n\n- [ ] 20:30 交房租 <!-- r:8f3c -->\n');

    await migration().run();

    final content = await repository.contentFor('2026-11-12');
    expect(content, contains('20:30 交房租'));
    expect(content, contains('r:8f3c'));
  });

  test('迁移幂等：第二次运行不再改写文件', () async {
    await File(p.join(directory.path, '2026-11-13.md')).writeAsString(
      '<!-- segment:start id="s1" status="pending" -->\n正文\n'
      '<!-- segment:end -->',
    );

    expect(await migration().run(), 1);
    expect(await migration().run(), 0);
    expect(await metaDatabase.readMeta(DiaryFormatMigration.markerKey), '1');
  });

  test('资料条目里的普通文档保持原样', () async {
    final dayDirectory = Directory(p.join(directory.path, '2026-11-14'));
    await dayDirectory.create(recursive: true);
    await File(p.join(dayDirectory.path, '2026-11-14.md'))
        .writeAsString('- [记录](seg_1/content.md)');
    final segmentDirectory = Directory(p.join(dayDirectory.path, 'seg_1'));
    await segmentDirectory.create(recursive: true);
    await File(p.join(segmentDirectory.path, 'content.md')).writeAsString(
      '<!-- segment:start id="seg_1" title="记录" -->\n'
      '正文 [#重点]高亮[/#]\n'
      '<!-- segment:end -->',
    );
    const doc = '# 会议记录\n\n[#标签]原文[/#] 保留';
    await File(p.join(segmentDirectory.path, '会议记录.md')).writeAsString(doc);

    await migration().run();

    expect(
      await File(p.join(segmentDirectory.path, '会议记录.md')).readAsString(),
      doc,
    );
    expect(
      await File(p.join(segmentDirectory.path, 'content.md')).readAsString(),
      contains('正文 高亮'),
    );
  });
}
