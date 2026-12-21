import 'dart:io';

import 'package:dobuilder_app_kit/services/album_library_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfiNoIsolate;
  });

  late Directory dataDir;
  late Directory sourceDir;
  late AlbumLibraryService service;

  setUp(() async {
    dataDir = await Directory.systemTemp.createTemp('do_builder_album_');
    sourceDir = Directory(p.join(dataDir.path, 'external'))..createSync();
    service = AlbumLibraryService(dataDirectory: dataDir);
  });

  tearDown(() async {
    await service.close();
    if (await dataDir.exists()) {
      await dataDir.delete(recursive: true);
    }
  });

  test('导入图片复制进相册，原文件保持不动', () async {
    final source = File(p.join(sourceDir.path, 'photo.jpg'));
    await source.writeAsBytes([1, 2, 3, 4]);

    final result = await service.importPaths([source.path]);

    expect(result.added, 1);
    expect(result.duplicates, 0);
    final assets = await service.loadAssets();
    expect(assets, hasLength(1));
    expect(assets.first.fileName, 'photo.jpg');
    expect(assets.first.relativePath, startsWith('originals/'));
    expect(assets.first.isVideo, isFalse);

    final copied = File(service.absolutePathOf(assets.first));
    expect(await copied.exists(), isTrue);
    expect(await copied.readAsBytes(), [1, 2, 3, 4]);
    expect(await source.exists(), isTrue);
  });

  test('同一内容改名后再导入只按内容去重', () async {
    final source = File(p.join(sourceDir.path, 'photo.jpg'));
    await source.writeAsBytes([9, 9, 9]);
    final first = await service.importPaths([source.path]);
    expect(first.added, 1);

    final copy = File(p.join(sourceDir.path, 'photo-copy.jpg'));
    await copy.writeAsBytes([9, 9, 9]);
    final second = await service.importPaths([copy.path]);

    expect(second.added, 0);
    expect(second.duplicates, 1);
    expect(await service.loadAssets(), hasLength(1));
  });

  test('文件夹递归导入，删除只删相册副本', () async {
    final nested = Directory(p.join(sourceDir.path, 'DCIM'))
      ..createSync(recursive: true);
    final photo = File(p.join(nested.path, 'a.png'));
    await photo.writeAsBytes([7, 7]);
    final video = File(p.join(nested.path, 'b.mp4'));
    await video.writeAsBytes([8, 8, 8]);
    final ignored = File(p.join(nested.path, 'notes.txt'));
    await ignored.writeAsString('忽略');

    final result = await service.importPaths([sourceDir.path]);
    expect(result.added, 2);
    expect(result.skipped, 1);

    final assets = await service.loadAssets();
    final videoAsset = assets.firstWhere((asset) => asset.isVideo);
    final imageAsset = assets.firstWhere((asset) => !asset.isVideo);
    expect(videoAsset.fileName, 'b.mp4');
    expect(imageAsset.fileName, 'a.png');

    final original = File(service.absolutePathOf(videoAsset));
    expect(await original.exists(), isTrue);
    await service.deleteAsset(videoAsset);

    expect(await service.loadAssets(), hasLength(1));
    expect(await original.exists(), isFalse);
    expect(await video.exists(), isTrue);
  });
}
