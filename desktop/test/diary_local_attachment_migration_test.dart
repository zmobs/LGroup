import 'dart:io';

import 'package:dobuilder_app_kit/data/diary_local_attachment_migration.dart';
import 'package:dobuilder_app_kit/data/diary_repository.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory directory;
  late DiaryRepository repository;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('db_diary_attachment_');
    repository = DiaryRepository(directory);
  });

  tearDown(() async {
    if (await directory.exists()) {
      await directory.delete(recursive: true);
    }
  });

  /// 假导入：按文件名分配固定 id，并记录被导入的路径。
  DiaryLocalAttachmentMigration migration({
    required List<String> imported,
    String Function(String name)? idFor,
  }) {
    return DiaryLocalAttachmentMigration(
      repository: repository,
      importFile: (path) async {
        imported.add(path);
        final name = p.basename(path);
        return idFor?.call(name) ?? 'item_$name';
      },
    );
  }

  test('把当天共享附件搬进资料库并改写链接', () async {
    final dateKey = '2026-11-11';
    final file = File(p.join(directory.path, dateKey, 'attachments', 'a.png'));
    await file.create(recursive: true);
    await file.writeAsBytes([1, 2, 3]);
    await repository.save(dateKey, '# 正文\n\n![图](attachments/a.png)\n\n说明文字');

    final imported = <String>[];
    final migrated = await migration(imported: imported).migrateDate(dateKey);

    expect(migrated, 1);
    expect(imported.single, file.path);
    expect(await file.exists(), isFalse);
    expect(
      await Directory(p.join(directory.path, dateKey, 'attachments')).exists(),
      isFalse,
    );

    final content = await repository.contentFor(dateKey);
    expect(content, contains('![图](library://item/item_a.png)'));
    expect(content, isNot(contains('attachments/a.png')));
  });

  test('旧布局 attachments/<日期>/ 的附件也能迁移', () async {
    final dateKey = '2026-11-11';
    final file = File(p.join(directory.path, 'attachments', dateKey, 'b.pdf'));
    await file.create(recursive: true);
    await file.writeAsBytes([1]);
    await repository.save(dateKey, '# 正文\n\n[文件](attachments/$dateKey/b.pdf)');

    final imported = <String>[];
    final migrated = await migration(imported: imported).migrateDate(dateKey);

    expect(migrated, 1);
    expect(await file.exists(), isFalse);
    expect(
      await Directory(p.join(directory.path, 'attachments')).exists(),
      isFalse,
    );
    expect(
      await repository.contentFor(dateKey),
      contains('[文件](library://item/item_b.pdf)'),
    );
  });

  test('页私有附件迁进资料库并改写 content.md', () async {
    final dateKey = '2026-11-11';
    await repository.save(
      dateKey,
      '<!-- segment:start id="seg_x" title="带图" -->\n'
      '正文\n\n'
      '![图](attachments/c.png)\n'
      '<!-- segment:end -->',
    );
    final pageDirectory = Directory(
      p.join(directory.path, dateKey, 'pages', 'pg_x'),
    );
    final file = File(p.join(pageDirectory.path, 'attachments', 'c.png'));
    await file.create(recursive: true);
    await file.writeAsBytes([7]);

    final imported = <String>[];
    final migrated = await migration(imported: imported).migrateDate(dateKey);

    expect(migrated, 1);
    expect(await file.exists(), isFalse);

    final segmentFile = File(p.join(pageDirectory.path, 'content.md'));
    final segmentText = await segmentFile.readAsString();
    expect(segmentText, contains('![图](library://item/item_c.png)'));
    expect(segmentText, isNot(contains('attachments/c.png')));
  });

  test('导入失败时保留文件与原链接', () async {
    final dateKey = '2026-11-11';
    final file = File(p.join(directory.path, dateKey, 'attachments', 'd.png'));
    await file.create(recursive: true);
    await file.writeAsBytes([1]);
    await repository.save(dateKey, '正文\n\n![图](attachments/d.png)');

    final failed = DiaryLocalAttachmentMigration(
      repository: repository,
      importFile: (path) async => null,
    );
    expect(await failed.migrateDate(dateKey), 0);

    expect(await file.exists(), isTrue);
    expect(await repository.contentFor(dateKey), contains('attachments/d.png'));
    expect(await repository.contentFor(dateKey), isNot(contains('library://')));
  });

  test('重复执行是空操作', () async {
    final dateKey = '2026-11-11';
    final file = File(p.join(directory.path, dateKey, 'attachments', 'e.png'));
    await file.create(recursive: true);
    await file.writeAsBytes([1]);
    await repository.save(dateKey, '正文\n\n![图](attachments/e.png)');

    final imported = <String>[];
    final subject = migration(imported: imported);
    expect(await subject.migrateDate(dateKey), 1);
    expect(await subject.migrateDate(dateKey), 0);
    expect(imported, hasLength(1));
  });

  test('两种布局有同名文件时各改各的链接', () async {
    final dateKey = '2026-11-11';
    final current = File(
      p.join(directory.path, dateKey, 'attachments', 'a.png'),
    );
    await current.create(recursive: true);
    await current.writeAsBytes([1]);
    final legacy = File(
      p.join(directory.path, 'attachments', dateKey, 'a.png'),
    );
    await legacy.create(recursive: true);
    await legacy.writeAsBytes([2, 2]);

    await repository.save(
      dateKey,
      '# 正文\n\n'
      '![新](attachments/a.png)\n\n'
      '![旧](attachments/$dateKey/a.png)',
    );

    var counter = 0;
    final subject = DiaryLocalAttachmentMigration(
      repository: repository,
      importFile: (path) async => 'item_${++counter}',
    );
    expect(await subject.migrateDate(dateKey), 2);

    final content = await repository.contentFor(dateKey);
    expect(content, contains('![新](library://item/item_1)'));
    expect(content, contains('![旧](library://item/item_2)'));
  });

  test('migrateAll 覆盖所有还能扫到本地附件的日期', () async {
    for (final dateKey in ['2026-11-10', '2026-11-11']) {
      final file = File(
        p.join(directory.path, dateKey, 'attachments', 'f.png'),
      );
      await file.create(recursive: true);
      await file.writeAsBytes([1]);
      await repository.save(dateKey, '正文\n\n![图](attachments/f.png)');
    }
    final legacy = File(
      p.join(directory.path, 'attachments', '2026-11-12', 'g.pdf'),
    );
    await legacy.create(recursive: true);
    await legacy.writeAsBytes([1]);

    final imported = <String>[];
    final result = await migration(imported: imported).migrateAll();

    expect(result.failed, 0);
    expect(result.migrated, 3);
    expect(imported, hasLength(3));
    expect(
      await Directory(p.join(directory.path, 'attachments')).exists(),
      isFalse,
    );
  });
}
