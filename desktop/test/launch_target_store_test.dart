import 'dart:io';

import 'package:dobuilder_app_kit/services/chat/launch_targets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory dataDirectory;
  late Directory programDirectory;
  late LaunchTargetStore store;

  setUp(() async {
    dataDirectory = await Directory.systemTemp.createTemp('dobuilder_launch_');
    programDirectory = await Directory.systemTemp.createTemp('dobuilder_bin_');
    store = LaunchTargetStore();
    await store.init(dataDirectory);
  });

  tearDown(() async {
    if (await dataDirectory.exists()) {
      await dataDirectory.delete(recursive: true);
    }
    if (await programDirectory.exists()) {
      await programDirectory.delete(recursive: true);
    }
  });

  Future<String> createProgram(String name) async {
    final file = File(p.join(programDirectory.path, name));
    await file.writeAsString('echo hi');
    return file.path;
  }

  test('按 id、名称与唯一包含匹配解析，路径永远不会被当成合法输入', () async {
    final path = await createProgram('Typora.exe');
    final target = await store.add(name: 'Typora', path: path);

    expect(target.id, 'typora');
    expect(store.find('typora')?.id, 'typora');
    expect(store.find('Typora')?.id, 'typora');
    expect(store.find('typora 编辑器')?.id, 'typora');
    expect(store.find(path), isNull);
    expect(store.find('不存在的程序'), isNull);
  });

  test('清单落盘，重启后仍能读到', () async {
    final path = await createProgram('Code.exe');
    await store.add(
      name: 'VS Code',
      path: path,
      args: <String>['--new-window'],
    );

    final reloaded = LaunchTargetStore();
    await reloaded.init(dataDirectory);
    final target = reloaded.find('vs code');

    expect(target, isNotNull);
    expect(target!.name, 'VS Code');
    expect(target.args, <String>['--new-window']);
  });

  test('重名生成不同 id，删除只移除指定条目', () async {
    final first = await createProgram('a.exe');
    final second = await createProgram('b.exe');
    final one = await store.add(name: 'Editor', path: first);
    final two = await store.add(name: 'Editor', path: second);

    expect(one.id, 'editor');
    expect(two.id, 'editor-2');

    await store.remove(one.id);
    expect(store.find('editor'), isNotNull);
    expect(store.find('editor')?.id, 'editor-2');
    expect(store.find(two.id)?.id, 'editor-2');
  });

  test('拒绝相对路径、不存在的路径与空名称', () async {
    final path = await createProgram('ok.exe');

    await expectLater(
      store.add(name: '相对', path: 'bin/ok.exe'),
      throwsA(isA<ArgumentError>()),
    );
    await expectLater(
      store.add(name: '不存在', path: p.join(programDirectory.path, 'x.exe')),
      throwsA(isA<ArgumentError>()),
    );
    await expectLater(
      store.add(name: '  ', path: path),
      throwsA(isA<ArgumentError>()),
    );
  });

  test('只列出当前平台可用的条目', () async {
    final path = await createProgram('mac.app');
    await store.add(name: 'Mac 专用', path: path, platform: 'macos');

    expect(store.forPlatform('macos'), hasLength(1));
    expect(store.forPlatform('windows'), isEmpty);
    expect(store.find('Mac 专用', platform: 'windows'), isNull);
  });

  test('损坏的清单按空清单处理，不挡住启动', () async {
    final file = File(
      p.join(dataDirectory.path, 'chat', 'launch_targets.json'),
    );
    await file.parent.create(recursive: true);
    await file.writeAsString('{不是合法 JSON');

    final reloaded = LaunchTargetStore();
    await reloaded.init(dataDirectory);
    expect(reloaded.all, isEmpty);
  });
}
