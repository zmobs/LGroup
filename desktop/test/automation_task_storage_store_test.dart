import 'dart:convert';
import 'dart:io';

import 'package:dobuilder_app_kit/data/automation_task_storage_store.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory tempDirectory;

  setUp(() async {
    tempDirectory = await Directory.systemTemp.createTemp(
      'automation_storage_',
    );
  });

  tearDown(() async {
    await tempDirectory.delete(recursive: true);
  });

  test('按任务保存并读回键值', () async {
    final store = AutomationTaskStorageStore(rootDirectory: tempDirectory);
    await store.save('check_stock', <String, String>{
      'last': '7',
      'note': '有货',
    });
    await store.idle;

    expect(await store.load('check_stock'), <String, String>{
      'last': '7',
      'note': '有货',
    });
    expect(await store.load('other'), isEmpty);
  });

  test('任务 id 会清理成安全文件名', () async {
    final store = AutomationTaskStorageStore(rootDirectory: tempDirectory);
    await store.save('../evil/id', <String, String>{'k': 'v'});
    await store.idle;

    final files = await store.directory.list().toList();
    expect(files, hasLength(1));
    expect(files.single.path, isNot(contains('..')));
    expect(await store.load('../evil/id'), <String, String>{'k': 'v'});
  });

  test('文件损坏时按空存储处理', () async {
    final store = AutomationTaskStorageStore(rootDirectory: tempDirectory);
    await store.directory.create(recursive: true);
    await store.fileFor('broken').writeAsString('{not json');

    expect(await store.load('broken'), isEmpty);
  });

  test('忽略文件里的非字符串值', () async {
    final store = AutomationTaskStorageStore(rootDirectory: tempDirectory);
    await store.directory.create(recursive: true);
    await store
        .fileFor('mixed')
        .writeAsString(
          jsonEncode(<String, Object?>{
            'version': 1,
            'values': <String, Object?>{'good': 'yes', 'bad': 1},
          }),
        );

    expect(await store.load('mixed'), <String, String>{'good': 'yes'});
  });
}
