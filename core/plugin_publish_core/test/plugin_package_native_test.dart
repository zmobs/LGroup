import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:lgroup_plugin_publish_core/lgroup_plugin_publish_core.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  test('发布加载时注入 native 文件真实 SHA256', () async {
    final root = await Directory.systemTemp.createTemp('plugin_pkg_native_');
    addTearDown(() async {
      if (await root.exists()) {
        await root.delete(recursive: true);
      }
    });
    final nativeDir = Directory(p.join(root.path, 'native', 'win-x64'));
    await nativeDir.create(recursive: true);
    final exe = File(p.join(nativeDir.path, 'host.exe'));
    await exe.writeAsBytes(List<int>.filled(64, 1));
    final expected = sha256.convert(await exe.readAsBytes()).toString();

    await File(p.join(root.path, 'main.js')).writeAsString(
      'globalThis.pluginUi = { render() { return ui.column({}, []); } };',
    );
    await File(p.join(root.path, 'manifest.json')).writeAsString(
      jsonEncode(<String, Object?>{
        'schemaVersion': 1,
        'apiVersion': 1,
        'id': 'com.dobuilder.native_demo',
        'name': '原生演示',
        'version': '1.0.0',
        'uiKind': 'script',
        'runtime': <String, Object?>{'entry': 'main.js'},
        'actions': <Object?>['run'],
        'uses': <Object?>['native.start', 'native.call'],
        'permissions': <Object?>['native'],
        'compatibility': <String, Object?>{
          'roles': <Object?>[],
          'platforms': <Object?>['windows'],
        },
        'native': <String, Object?>{
          'kind': 'sidecar',
          'abiVersion': 1,
          'artifacts': <Object?>[
            <String, Object?>{
              'platform': 'windows',
              'arch': 'x64',
              'entry': 'native/win-x64/host.exe',
            },
          ],
          'capabilities': <Object?>[],
        },
      }),
    );

    final package = await loadPluginPackage(root);
    final native = package.manifestJson['native'] as Map;
    final artifact = (native['artifacts'] as List).first as Map;
    expect(artifact['sha256'], expected);
    expect(package.manifest.native, isNotNull);
  });
}
