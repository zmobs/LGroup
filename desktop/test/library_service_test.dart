import 'dart:io';

import 'package:dobuilder_app_kit/data/library_type_rules.dart';
import 'package:dobuilder_app_kit/models/library_bucket.dart';
import 'package:dobuilder_app_kit/models/library_item.dart';
import 'package:dobuilder_app_kit/services/album_library_service.dart';
import 'package:dobuilder_app_kit/services/library_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'support/temp_dir.dart';

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfiNoIsolate;
  });

  late Directory dataDir;
  late Directory sourceDir;
  late LibraryService service;

  setUp(() async {
    dataDir = await Directory.systemTemp.createTemp('do_builder_library_');
    sourceDir = Directory(p.join(dataDir.path, 'external'))..createSync();
    service = LibraryService(dataDirectory: dataDir);
  });

  tearDown(() async {
    await service.close();
    await deleteTempDirectory(dataDir);
  });

  Future<File> writeFile(String name, List<int> bytes) async {
    final file = File(p.join(sourceDir.path, name));
    await file.writeAsBytes(bytes);
    return file;
  }

  test('图片进相册，视频进视频库', () async {
    final image = await writeFile('photo.jpg', [1, 2, 3]);
    final video = await writeFile('clip.mp4', [4, 5, 6]);

    final result = await service.importPaths([image.path, video.path]);

    expect(result.added, 2);
    final byName = {for (final item in result.items) item.fileName: item};
    expect(byName['photo.jpg']!.bucket, LibraryBucket.photo);
    expect(byName['clip.mp4']!.bucket, LibraryBucket.video);
    expect(byName['photo.jpg']!.extension, 'jpg');
    expect(byName['clip.mp4']!.mediaKind, LibraryMediaKind.video);
    expect(
      File(service.absolutePathOf(byName['photo.jpg']!)).existsSync(),
      isTrue,
    );
  });

  test('文档库收 md/txt/pdf，其余文档类落其他附件', () async {
    final md = await writeFile('note.md', [1]);
    final txt = await writeFile('readme.txt', [2]);
    final pdf = await writeFile('spec.pdf', [3]);
    final docx = await writeFile('report.docx', [4]);
    final zip = await writeFile('archive.zip', [5]);

    final result = await service.importPaths([
      md.path,
      txt.path,
      pdf.path,
      docx.path,
      zip.path,
    ]);

    final byName = {for (final item in result.items) item.fileName: item};
    expect(byName['note.md']!.bucket, LibraryBucket.document);
    expect(byName['readme.txt']!.bucket, LibraryBucket.document);
    expect(byName['spec.pdf']!.bucket, LibraryBucket.document);
    expect(byName['report.docx']!.bucket, LibraryBucket.attachment);
    expect(byName['archive.zip']!.bucket, LibraryBucket.attachment);
  });

  test('同一内容只存一份，重复导入不产生第二条记录', () async {
    final first = await writeFile('a.jpg', [9, 9, 9]);
    final second = await writeFile('b.jpg', [9, 9, 9]);

    final one = await service.importPaths([first.path]);
    final two = await service.importPaths([second.path]);

    expect(one.added, 1);
    expect(two.added, 0);
    expect(two.duplicates, 1);
    expect(two.items.single.id, one.items.single.id);
    expect(await service.allItems(), hasLength(1));
  });

  test('文件夹单归属、父级可见子级内容，且跨分类共享', () async {
    final image = await writeFile('photo.jpg', [1, 2, 3]);
    final pdf = await writeFile('spec.pdf', [4, 5, 6]);
    final imported = await service.importPaths([image.path, pdf.path]);

    final folder = await service.createGroup(name: '项目');
    final child = await service.createGroup(name: '2026', parentId: folder.id);
    await service.moveItemsToFolder(folder.id, [
      for (final item in imported.items)
        if (item.bucket == LibraryBucket.photo) item.id,
    ]);
    await service.moveItemsToFolder(child.id, [
      for (final item in imported.items)
        if (item.bucket == LibraryBucket.document) item.id,
    ]);

    expect(await service.itemsForFolder(folder.id), hasLength(2));
    expect(await service.itemsForFolder(child.id), hasLength(1));
    expect(await service.allItems(), hasLength(2));
  });

  test('移回默认文件夹会清空 folder_id', () async {
    final image = await writeFile('photo.jpg', [1, 2, 3]);
    final item = (await service.importPaths([image.path])).items.single;
    final folder = await service.createGroup(name: '项目');
    await service.moveItemsToFolder(folder.id, [item.id]);
    expect((await service.itemById(item.id))!.folderId, folder.id);

    await service.moveItemsToFolder(null, [item.id]);
    expect((await service.itemById(item.id))!.folderId, isNull);
  });

  test('改后缀规则会把已有文件整体搬走，并可恢复默认', () async {
    final one = await writeFile('a.md', [1]);
    final two = await writeFile('b.md', [2]);
    await service.importPaths([one.path, two.path]);

    expect(await service.countItemsForExtension('md'), 2);
    final moved = await service.setTypeRule('md', LibraryBucket.attachment);

    expect(moved, 2);
    for (final item in await service.allItems()) {
      expect(item.bucket, LibraryBucket.attachment);
    }

    final restored = await service.resetTypeRule('md');
    expect(restored, 2);
    for (final item in await service.allItems()) {
      expect(item.bucket, LibraryBucket.document);
    }
  });

  test('图片和视频的归类锁定，不能改到别的分类', () async {
    expect(
      () => service.setTypeRule('png', LibraryBucket.attachment),
      throwsA(isA<LibraryException>()),
    );
    expect(
      () => service.setTypeRule('mp4', LibraryBucket.document),
      throwsA(isA<LibraryException>()),
    );
    final rules = await service.typeRules();
    expect(rules.isLocked('jpg'), isTrue);
    expect(rules.isLocked('pdf'), isFalse);
  });

  test('新增自定义后缀会把已有文件一起归位', () async {
    final epub = await writeFile('book.epub', [1, 2]);
    final imported = await service.importPaths([epub.path]);
    expect(imported.items.single.bucket, LibraryBucket.attachment);

    final moved = await service.setTypeRule('epub', LibraryBucket.document);
    expect(moved, 1);
    expect((await service.allItems()).single.bucket, LibraryBucket.document);

    final rules = await service.typeRules();
    expect(rules.ruleFor('epub'), isNotNull);
    expect(rules.ruleFor('.EPUB')!.bucket, LibraryBucket.document);
  });

  test('删除自定义规则后回落到其他附件', () async {
    final psd = await writeFile('design.psd', [7, 8]);
    await service.importPaths([psd.path]);
    await service.setTypeRule('psd', LibraryBucket.document);

    final moved = await service.deleteTypeRule('psd');
    expect(moved, 1);
    expect((await service.allItems()).single.bucket, LibraryBucket.attachment);
    expect((await service.typeRules()).ruleFor('psd'), isNull);
  });

  test('导入到指定文件夹', () async {
    final folder = await service.createGroup(name: '收件箱');
    final file = await writeFile('note.txt', [1]);
    final result = await service.importPaths([file.path], folderId: folder.id);

    expect(result.items.single.folderId, folder.id);
    expect(await service.itemsForFolder(folder.id), hasLength(1));
  });

  test('被日记引用的条目不能删除', () async {
    final image = await writeFile('photo.jpg', [6, 6, 6]);
    final item = (await service.importPaths([image.path])).items.single;
    final day = Directory(p.join(dataDir.path, 'diary', '2026-12-09'))
      ..createSync(recursive: true);
    await File(p.join(day.path, '2026-12-09.md'))
        .writeAsString('[照片](library://item/${item.id})');
    await expectLater(
      service.deleteItem(item),
      throwsA(isA<LibraryItemReferencedException>()),
    );

    await File(p.join(day.path, '2026-12-09.md')).delete();
    await service.deleteItem(item);
    expect(await service.allItems(), isEmpty);
  });

  test('日记引用索引实时反映增删', () async {
    final pdf = await writeFile('spec.pdf', [1, 2]);
    final item = (await service.importPaths([pdf.path])).items.single;
    final day = Directory(p.join(dataDir.path, 'diary', '2026-12-09'))
      ..createSync(recursive: true);
    final note = File(p.join(day.path, '2026-12-09.md'));

    await note.writeAsString('[方案](library://item/${item.id})');
    var index = await service.refreshReferences();
    expect(index.itemCount, 1);
    expect(index.countFor(item.id), 1);
    expect(index.latestDateKey(item.id), '2026-12-09');

    await note.writeAsString('没有引用了');
    index = await service.refreshReferences();
    expect(index.itemCount, 0);
    expect(index.countFor(item.id), 0);
  });

  test('旧相册升级后迁入资料库，视频进入视频库', () async {
    final image = await writeFile('legacy.jpg', [2, 4, 6, 8]);
    final oldService = AlbumLibraryService(dataDirectory: dataDir);
    await oldService.importPaths([image.path]);
    await oldService.close();

    await service.ensureReady();
    final items = await service.allItems();
    expect(items, hasLength(1));
    expect(items.single.bucket, LibraryBucket.photo);
    expect(items.single.fileName, 'legacy.jpg');
    expect(File(service.absolutePathOf(items.single)).existsSync(), isTrue);
    expect(
      Directory(p.join(dataDir.path, 'album', 'originals')).existsSync(),
      isFalse,
    );
  });

  test('内置规则表覆盖四个分类且锁定项正确', () {
    final rules = LibraryTypeRules.defaultRules();
    final byExtension = {for (final rule in rules) rule.extension: rule};
    expect(byExtension['jpg']!.bucket, LibraryBucket.photo);
    expect(byExtension['jpg']!.locked, isTrue);
    expect(byExtension['mp4']!.bucket, LibraryBucket.video);
    expect(byExtension['mp4']!.locked, isTrue);
    expect(byExtension['pdf']!.bucket, LibraryBucket.document);
    expect(byExtension['pdf']!.locked, isFalse);
    expect(LibraryTypeRules.normalizeExtension('.JPG'), 'jpg');
    expect(LibraryTypeRules.normalizeExtension('a.tar.gz'), 'gz');
    expect(
      LibraryTypeRules().bucketForExtension('docx'),
      LibraryBucket.attachment,
    );
  });
}
