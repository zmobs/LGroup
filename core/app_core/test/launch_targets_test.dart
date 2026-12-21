import 'dart:io';

import 'package:dobuilder_app_core/app_core.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  late Directory root;
  late Directory dataDirectory;
  late File executable;
  late LaunchTargetStoreCore store;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('app_core_launch_');
    dataDirectory = Directory(p.join(root.path, 'data'));
    executable = File(p.join(root.path, 'demo.exe'));
    await executable.writeAsString('bin');
    store = LaunchTargetStoreCore(
      file: File(p.join(dataDirectory.path, 'launch_targets.json')),
    );
    await store.load();
  });

  tearDown(() async {
    if (await root.exists()) {
      await root.delete(recursive: true);
    }
  });

  test('添加后可按 id、名称与唯一包含匹配解析，路径不算合法输入', () async {
    final target = await store.add(name: 'Demo', path: executable.path);

    expect(target.id, 'demo');
    expect(store.find('demo')?.id, 'demo');
    expect(store.find('Demo')?.id, 'demo');
    expect(store.find('demo 编辑器')?.id, 'demo');
    expect(store.find(executable.path), isNull);
    expect(store.find('不存在'), isNull);
  });

  test('清单落盘后重新加载仍能读到', () async {
    await store.add(
      name: 'Demo',
      path: executable.path,
      args: <String>['--flag'],
    );

    final reloaded = LaunchTargetStoreCore(
      file: File(p.join(dataDirectory.path, 'launch_targets.json')),
    );
    await reloaded.load();
    final target = reloaded.find('demo');
    expect(target, isNotNull);
    expect(target!.args, <String>['--flag']);
  });

  test('拒绝相对路径、不存在的路径与空名称', () async {
    await expectLater(
      store.add(name: '相对', path: 'bin/demo.exe'),
      throwsA(isA<ArgumentError>()),
    );
    await expectLater(
      store.add(name: '不存在', path: p.join(root.path, 'missing.exe')),
      throwsA(isA<ArgumentError>()),
    );
    await expectLater(
      store.add(name: '  ', path: executable.path),
      throwsA(isA<ArgumentError>()),
    );
  });

  test('重名生成不同 id，删除只移除指定条目', () async {
    final first = await store.add(name: 'Editor', path: executable.path);
    final second = await store.add(name: 'Editor', path: executable.path);
    expect(first.id, 'editor');
    expect(second.id, 'editor-2');

    await store.remove(first.id);
    expect(store.find('editor-2'), isNotNull);
    expect(store.all, hasLength(1));
  });

  test('只返回当前平台可用的条目', () async {
    await store.add(name: 'Mac 专用', path: executable.path, platform: 'macos');
    expect(store.forPlatform('macos'), hasLength(1));
    expect(store.forPlatform('windows'), isEmpty);
    expect(store.find('Mac 专用', platform: 'windows'), isNull);
  });

  test('损坏的清单按空清单处理，不抛异常', () async {
    final file = File(p.join(dataDirectory.path, 'launch_targets.json'));
    await file.parent.create(recursive: true);
    await file.writeAsString('{不是合法 JSON');

    final reloaded = LaunchTargetStoreCore(file: file);
    await reloaded.load();
    expect(reloaded.all, isEmpty);
    expect(reloaded.lastError, isNotEmpty);
  });
}
