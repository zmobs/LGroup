import 'dart:io';

import 'package:dobuilder_app_kit/data/app_paths.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory dataDirectory;

  setUp(() async {
    dataDirectory = await Directory.systemTemp.createTemp('do_builder_paths_');
  });

  tearDown(() async {
    if (await dataDirectory.exists()) {
      await dataDirectory.delete(recursive: true);
    }
  });

  test('只有自动创建的日记元数据库时仍视为空目录', () async {
    final diary = Directory(p.join(dataDirectory.path, 'diary'));
    await diary.create(recursive: true);
    await File(p.join(diary.path, 'diary_annotations.db'))
        .writeAsBytes([1, 2, 3]);

    expect(await AppPaths.directoryHasData(dataDirectory), isFalse);
  });

  test('存在日记正文时视为有数据', () async {
    final diary = Directory(p.join(dataDirectory.path, 'diary'));
    await diary.create(recursive: true);
    await File(p.join(diary.path, '2026-05-02.md')).writeAsString('# 今天');

    expect(await AppPaths.directoryHasData(dataDirectory), isTrue);
  });
}
