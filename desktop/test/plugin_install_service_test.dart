import 'dart:convert';
import 'dart:io';

import 'package:lgroup_app_kit/services/plugins/native_binary.dart';
import 'package:lgroup_app_kit/services/plugins/plugin_ui_action_registry.dart';
import 'package:lgroup_app_kit/services/plugins/plugin_host.dart';
import 'package:lgroup_app_kit/services/plugins/plugin_install_service.dart';
import 'package:lgroup_plugin_core/plugin_core.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

Directory _temp(String name) {
  final directory = Directory.systemTemp.createTempSync('dobuilder_$name');
  addTearDown(() {
    if (directory.existsSync()) {
      directory.deleteSync(recursive: true);
    }
  });
  return directory;
}

Future<Directory> _package(
  Directory root, {
  String id = 'com.example.demo',
  String version = '1.0.0',
  String name = '演示插件',
}) async {
  final directory = Directory(p.join(root.path, '$id-$version'));
  await directory.create(recursive: true);
  await File(p.join(directory.path, 'manifest.json')).writeAsString(
    jsonEncode(<String, Object?>{
      'schemaVersion': 1,
      'apiVersion': 1,
      'id': id,
      'name': name,
      'version': version,
      'description': '测试插件',
      'minAppVersion': '1.0.0',
      'compatibility': <String, Object?>{
        'roles': <Object?>[],
        'platforms': <Object?>[],
      },
      'ui': 'ui.json',
      'uses': <Object?>['ui.close'],
    }),
  );
  await File(p.join(directory.path, 'ui.json')).writeAsString(
    jsonEncode(<String, Object?>{
      'schemaVersion': 1,
      'root': <String, Object?>{
        'type': 'column',
        'children': <Object?>[
          <String, Object?>{'type': 'text', 'text': '演示内容'},
        ],
      },
    }),
  );
  return directory;
}

Future<Directory> _nativePackage(
  Directory root, {
  required String sha256,
}) async {
  final directory = Directory(p.join(root.path, 'com.dobuilder.demo-1.0.0'));
  await directory.create(recursive: true);
  final nativeDir = Directory(p.join(directory.path, 'native', 'win-x64'));
  await nativeDir.create(recursive: true);
  final bytes = List<int>.filled(512, 0);
  bytes[0] = 0x4d;
  bytes[1] = 0x5a;
  bytes[0x3c] = 0x80;
  bytes[0x80] = 0x50;
  bytes[0x81] = 0x45;
  bytes[0x84] = 0x64;
  bytes[0x85] = 0x86;
  await File(p.join(nativeDir.path, 'demo.exe')).writeAsBytes(bytes);
  await File(p.join(directory.path, 'manifest.json')).writeAsString(
    jsonEncode(<String, Object?>{
      'schemaVersion': 1,
      'apiVersion': 1,
      'id': 'com.dobuilder.demo',
      'name': '原生演示',
      'version': '1.0.0',
      'uiKind': 'script',
      'runtime': <String, Object?>{'entry': 'main.js'},
      'actions': <Object?>['run'],
      'uses': <Object?>['native.start', 'native.call', 'native.stop'],
      'permissions': <Object?>['native'],
      'compatibility': <String, Object?>{
        'roles': <Object?>['primary'],
        'platforms': <Object?>['windows'],
      },
      'native': <String, Object?>{
        'kind': 'sidecar',
        'abiVersion': 1,
        'artifacts': <Object?>[
          <String, Object?>{
            'platform': 'windows',
            'arch': 'x64',
            'entry': 'native/win-x64/demo.exe',
            'sha256': sha256,
          },
        ],
        'capabilities': <Object?>[],
      },
    }),
  );
  await File(p.join(directory.path, 'main.js'))
      .writeAsString('globalThis.pluginUi = { render() { return null; } };');
  return directory;
}

Future<List<PluginHostEntry>> _host(Directory data) {
  return PluginHost.load(
    dataDirectory: data,
    registry: PluginUiActionRegistry.instance,
    role: PluginRole.primary,
    platformId: 'windows',
    appVersion: '1.2.0',
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('安装本地包后宿主能看到已安装条目', () async {
    final data = _temp('install_data');
    final source = await _package(_temp('install_source'));
    final service = PluginInstallService(data);

    final manifest = await service.installFromDirectory(
      source.path,
      role: PluginRole.primary,
      platformId: 'windows',
    );
    expect(manifest.id, 'com.example.demo');

    final index = File(p.join(data.path, 'plugins', 'installed.json'));
    expect(await index.exists(), isTrue);
    final decoded =
        jsonDecode(await index.readAsString()) as Map<String, Object?>;
    expect(decoded['schemaVersion'], 1);
    final plugins = decoded['plugins']! as Map<String, Object?>;
    final record = plugins['com.example.demo']! as Map<String, Object?>;
    expect(record['version'], '1.0.0');

    final entries = await _host(data);
    final demo = entries.firstWhere(
      (entry) => entry.manifest.id == 'com.example.demo',
    );
    expect(demo.source, PluginEntrySource.installed);
    expect(demo.usable, isTrue);
  });

  test('停用与卸载会反映到宿主', () async {
    final data = _temp('toggle_data');
    final source = await _package(_temp('toggle_source'));
    final service = PluginInstallService(data);
    await service.installFromDirectory(
      source.path,
      role: PluginRole.primary,
      platformId: 'windows',
    );

    await service.setEnabled('com.example.demo', false);
    var entries = await _host(data);
    var demo = entries.firstWhere(
      (entry) => entry.manifest.id == 'com.example.demo',
    );
    expect(demo.enabled, isFalse);
    expect(demo.disabledReason, contains('停用'));

    await service.setEnabled('com.example.demo', true);
    entries = await _host(data);
    demo = entries.firstWhere(
      (entry) => entry.manifest.id == 'com.example.demo',
    );
    expect(demo.usable, isTrue);

    await service.uninstall('com.example.demo');
    entries = await _host(data);
    expect(
      entries.where((entry) => entry.manifest.id == 'com.example.demo'),
      isEmpty,
    );
  });

  test('非法 manifest 被拒绝且不写安装态', () async {
    final data = _temp('invalid_data');
    final source = Directory(p.join(_temp('invalid_source').path, 'bad'));
    await source.create(recursive: true);
    await File(p.join(source.path, 'manifest.json')).writeAsString(
      jsonEncode(<String, Object?>{
        'schemaVersion': 1,
        'apiVersion': 1,
        'id': 'Bad Id',
        'name': '坏插件',
        'version': '1.0.0',
        'ui': 'ui.json',
        'uses': <Object?>['ui.close'],
      }),
    );
    await File(p.join(source.path, 'ui.json')).writeAsString(
      jsonEncode(<String, Object?>{
        'schemaVersion': 1,
        'root': <String, Object?>{'type': 'column'},
      }),
    );
    final service = PluginInstallService(data);
    await expectLater(
      service.installFromDirectory(
        source.path,
        role: PluginRole.primary,
        platformId: 'windows',
      ),
      throwsA(isA<PluginInstallException>()),
    );
    expect(
      await File(p.join(data.path, 'plugins', 'installed.json')).exists(),
      isFalse,
    );
  });

  test('同版本重复安装被拒绝', () async {
    final data = _temp('duplicate_data');
    final source = await _package(_temp('duplicate_source'));
    final service = PluginInstallService(data);
    await service.installFromDirectory(
      source.path,
      role: PluginRole.primary,
      platformId: 'windows',
    );
    await expectLater(
      service.installFromDirectory(
        source.path,
        role: PluginRole.primary,
        platformId: 'windows',
      ),
      throwsA(isA<PluginInstallException>()),
    );
  });

  test('replaceExisting 可以覆盖同版本安装', () async {
    final data = _temp('replace_data');
    final first = await _package(_temp('replace_first'), name: '旧版本');
    final second = await _package(_temp('replace_second'), name: '新版本');
    final service = PluginInstallService(data);
    await service.installFromDirectory(
      first.path,
      role: PluginRole.primary,
      platformId: 'windows',
    );
    await service.installFromDirectory(
      second.path,
      role: PluginRole.primary,
      platformId: 'windows',
      replaceExisting: true,
    );

    final entries = await _host(data);
    final demo = entries.firstWhere(
      (entry) => entry.manifest.id == 'com.example.demo',
    );
    expect(demo.manifest.name, '新版本');
    final leftovers = await Directory(
      p.join(data.path, 'plugins', 'com.example.demo'),
    ).list().where((entity) => entity.path.contains('.old-')).toList();
    expect(leftovers, isEmpty);
  });

  test('已安装的官方 cleaner 包进入宿主目录', () async {
    final data = _temp('override_data');
    final source = await _package(
      _temp('override_source'),
      id: 'com.dobuilder.cleaner',
      version: '1.0.1',
      name: 'C 盘清理（覆盖）',
    );
    final service = PluginInstallService(data);
    await service.installFromDirectory(
      source.path,
      role: PluginRole.primary,
      platformId: 'windows',
      allowReservedIds: true,
    );
    final entries = await _host(data);
    final cleaner = entries.firstWhere(
      (entry) => entry.manifest.id == 'com.dobuilder.cleaner',
    );
    expect(cleaner.source, PluginEntrySource.installed);
    expect(cleaner.manifest.version, const PluginVersion(1, 0, 1));
  });

  test('本地文件夹不能安装 com.dobuilder 保留命名空间', () async {
    final data = _temp('reserved_data');
    final source = await _package(
      _temp('reserved_source'),
      id: 'com.dobuilder.cleaner',
      version: '9.9.9',
    );
    final service = PluginInstallService(data);
    await expectLater(
      service.installFromDirectory(
        source.path,
        role: PluginRole.primary,
        platformId: 'windows',
      ),
      throwsA(
        isA<PluginInstallException>().having(
          (error) => error.message,
          'message',
          contains('保留命名空间'),
        ),
      ),
    );
  });

  test('升级保留旧版本，可回退', () async {
    final data = _temp('rollback_data');
    final service = PluginInstallService(data);
    final v1 = await _package(_temp('rollback_v1'), version: '1.0.0');
    final v2 = await _package(_temp('rollback_v2'), version: '1.1.0');
    for (final source in <Directory>[v1, v2]) {
      await service.installFromDirectory(
        source.path,
        role: PluginRole.primary,
        platformId: 'windows',
      );
    }

    expect(await service.installedVersions('com.example.demo'), <String>[
      '1.1.0',
      '1.0.0',
    ]);
    expect(
      (await service.listInstalled())['com.example.demo']!.version,
      '1.1.0',
    );

    expect(await service.rollback('com.example.demo'), '1.0.0');
    expect(
      (await service.listInstalled())['com.example.demo']!.version,
      '1.0.0',
    );

    await expectLater(
      service.rollback('com.example.demo'),
      throwsA(isA<PluginInstallException>()),
    );
  });

  test('已移除的 uiKind=builtin 不能作为安装包', () async {
    final data = _temp('builtin_kind_data');
    final source = Directory(p.join(_temp('builtin_kind_source').path, 'b'));
    await source.create(recursive: true);
    await File(p.join(source.path, 'manifest.json')).writeAsString(
      jsonEncode(<String, Object?>{
        'schemaVersion': 1,
        'apiVersion': 1,
        'id': 'com.example.builtin',
        'name': '内置页面声明',
        'version': '1.0.0',
        'uiKind': 'builtin',
        'builtinId': 'demo',
        'uses': <Object?>[],
      }),
    );
    final service = PluginInstallService(data);
    await expectLater(
      service.installFromDirectory(
        source.path,
        role: PluginRole.primary,
        platformId: 'windows',
      ),
      throwsA(isA<PluginInstallException>()),
    );
    expect(
      await File(p.join(data.path, 'plugins', 'installed.json')).exists(),
      isFalse,
    );
  });

  test('kind=capability 的能力插件可安装（含 browser.open 提供者）', () async {
    final data = _temp('capability_kind_data');
    final source = Directory(p.join(_temp('capability_kind_source').path, 'c'));
    await source.create(recursive: true);
    await File(p.join(source.path, 'manifest.json')).writeAsString(
      jsonEncode(<String, Object?>{
        'schemaVersion': 1,
        'apiVersion': 1,
        'id': 'com.example.capability',
        'name': '能力插件',
        'version': '1.0.0',
        'kind': 'capability',
        'uses': <Object?>[],
        'runtime': <String, Object?>{'entry': 'main.js'},
        'actions': <String>['browser.open'],
        'provides': <String>['browser.open'],
      }),
    );
    await File(p.join(source.path, 'main.js')).writeAsString(
      'globalThis.pluginActions = { "browser.open": async (p) => ({ state: { opened: true } }) };',
    );
    final service = PluginInstallService(data);
    final manifest = await service.installFromDirectory(
      source.path,
      role: PluginRole.primary,
      platformId: 'windows',
    );
    expect(manifest.id, 'com.example.capability');
    expect(manifest.provides, <String>['browser.open']);
  });

  test('原生 sidecar 校验通过并可安装', () async {
    final data = _temp('native_install');
    final sourceRoot = _temp('native_source');
    final probe = Directory(p.join(sourceRoot.path, 'probe'))
      ..createSync(recursive: true);
    final exe = File(p.join(probe.path, 'demo.exe'));
    final bytes = List<int>.filled(512, 0);
    bytes[0] = 0x4d;
    bytes[1] = 0x5a;
    bytes[0x3c] = 0x80;
    bytes[0x80] = 0x50;
    bytes[0x81] = 0x45;
    bytes[0x84] = 0x64;
    bytes[0x85] = 0x86;
    await exe.writeAsBytes(bytes);
    final sha = await sha256File(exe);
    final source = await _nativePackage(sourceRoot, sha256: sha);
    final service = PluginInstallService(data);
    final manifest = await service.installFromDirectory(
      source.path,
      role: PluginRole.primary,
      platformId: 'windows',
      allowReservedIds: true,
    );
    expect(manifest.id, 'com.dobuilder.demo');
    expect(
      await File(
        p.join(
          data.path,
          'plugins',
          'com.dobuilder.demo',
          '1.0.0',
          'native',
          'win-x64',
          'demo.exe',
        ),
      ).exists(),
      isTrue,
    );
  });

  test('原生 sidecar SHA256 不匹配时拒绝安装', () async {
    final data = _temp('native_bad_sha');
    final sourceRoot = _temp('native_bad_source');
    final source = await _nativePackage(sourceRoot, sha256: 'a' * 64);
    final service = PluginInstallService(data);
    await expectLater(
      service.installFromDirectory(
        source.path,
        role: PluginRole.primary,
        platformId: 'windows',
        allowReservedIds: true,
      ),
      throwsA(isA<PluginInstallException>()),
    );
  });
}
