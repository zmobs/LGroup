import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lgroup_app_kit/services/plugins/plugin_action.dart';
import 'package:lgroup_app_kit/services/plugins/plugin_ui_action_registry.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory tempDir;
  late Directory dataDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('files_data_actions_test_');
    dataDir = Directory(p.join(tempDir.path, 'data'));
    await dataDir.create(recursive: true);
  });

  tearDown(() async {
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  PluginActionDispatcher dispatcher(
    String pluginId, {
    Set<String> permissions = const <String>{'files'},
  }) {
    return PluginUiActionRegistry.builtin().dispatcherFor(
      pluginId: pluginId,
      dataDirectory: dataDir,
      permissions: permissions,
    );
  }

  test('官方插件可解析、列出并归档数据目录内的旧数据目录', () async {
    final legacy = Directory(p.join(dataDir.path, 'legacy_data'));
    await Directory(p.join(legacy.path, 'sub')).create(recursive: true);
    await File(p.join(legacy.path, 'a.mp3')).writeAsString('audio');

    final plugin = dispatcher('com.dobuilder.demo');
    final resolved = await plugin.dispatch(
      'files.data.resolve',
      const <String, Object?>{'relativePath': 'legacy_data/a.mp3'},
    );
    expect(resolved.ok, isTrue, reason: resolved.message);
    expect(resolved.state['exists'], isTrue);
    expect(resolved.state['isDirectory'], isFalse);
    expect(
      resolved.state['path'],
      p.normalize(p.absolute(p.join(legacy.path, 'a.mp3'))),
    );

    final listed = await plugin.dispatch(
      'files.data.list',
      const <String, Object?>{'relativePath': 'legacy_data', 'recursive': true},
    );
    expect(listed.ok, isTrue, reason: listed.message);
    final entries = (listed.state['entries']! as List).cast<Map>();
    expect(
      entries.map((entry) => entry['relativePath']),
      containsAll(<String>['legacy_data/a.mp3', 'legacy_data/sub']),
    );
    expect(
      entries.firstWhere(
        (e) => e['relativePath'] == 'legacy_data/sub',
      )['isDirectory'],
      isTrue,
    );

    final renamed = await plugin.dispatch(
      'files.data.rename',
      const <String, Object?>{
        'relativePath': 'legacy_data',
        'newRelativePath': 'legacy_data.archived-1',
      },
    );
    expect(renamed.ok, isTrue, reason: renamed.message);
    expect(renamed.state['renamed'], isTrue);
    expect(
      await Directory(p.join(dataDir.path, 'legacy_data')).exists(),
      isFalse,
    );
    expect(
      await Directory(p.join(dataDir.path, 'legacy_data.archived-1')).exists(),
      isTrue,
    );
  });

  test('越出数据目录、绝对路径与已存在目标被拒绝', () async {
    await File(p.join(dataDir.path, 'a.txt')).writeAsString('a');
    await File(p.join(dataDir.path, 'b.txt')).writeAsString('b');
    await File(p.join(tempDir.path, 'outside.txt')).writeAsString('out');
    final plugin = dispatcher('com.dobuilder.demo');

    for (final raw in <String>[
      '../outside.txt',
      '..\\outside.txt',
      'C:\\Windows\\win.ini',
      '/etc/passwd',
    ]) {
      final resolved = await plugin.dispatch(
        'files.data.resolve',
        <String, Object?>{'relativePath': raw},
      );
      expect(resolved.ok, isFalse, reason: raw);
      expect(resolved.code, 'bad_params', reason: raw);
    }

    final renameEscape = await plugin.dispatch(
      'files.data.rename',
      const <String, Object?>{
        'relativePath': 'a.txt',
        'newRelativePath': '../escaped.txt',
      },
    );
    expect(renameEscape.ok, isFalse);
    expect(renameEscape.code, 'bad_params');

    final renameExisting = await plugin.dispatch(
      'files.data.rename',
      const <String, Object?>{
        'relativePath': 'a.txt',
        'newRelativePath': 'b.txt',
      },
    );
    expect(renameExisting.ok, isFalse);
    expect(renameExisting.code, 'exists');
  });

  test('缺 files 权限或非官方插件被拒绝', () async {
    await File(p.join(dataDir.path, 'a.txt')).writeAsString('a');

    final noPermission =
        await dispatcher(
          'com.dobuilder.demo',
          permissions: const <String>{},
        ).dispatch('files.data.resolve', const <String, Object?>{
          'relativePath': 'a.txt',
        });
    expect(noPermission.ok, isFalse);
    expect(noPermission.code, 'permission_missing');

    final thirdParty = await dispatcher('com.example.demo').dispatch(
      'files.data.resolve',
      const <String, Object?>{'relativePath': 'a.txt'},
    );
    expect(thirdParty.ok, isFalse);
    expect(thirdParty.code, 'forbidden');
  });
}
