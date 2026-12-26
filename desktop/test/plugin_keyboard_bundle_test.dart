import 'dart:convert';
import 'dart:io';

import 'package:lgroup_app_kit/services/plugins/native_binary.dart';
import 'package:lgroup_app_kit/services/plugins/plugin_catalog_service.dart';
import 'package:lgroup_app_kit/services/plugins/plugin_host.dart';
import 'package:lgroup_app_kit/services/plugins/plugin_ui_action_registry.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/plugin_source.dart';

Future<Directory> _copyPlugin(Directory target) async {
  final source = Directory('$pluginSourceRoot/com.dobuilder.keyboard_music');
  final dest = Directory('${target.path}/com.dobuilder.keyboard_music');
  await dest.create(recursive: true);
  await for (final entity in source.list(recursive: true, followLinks: false)) {
    if (entity is! File) {
      continue;
    }
    final relative = entity.path.substring(source.path.length + 1);
    final file = File('${dest.path}/$relative');
    await file.parent.create(recursive: true);
    await file.writeAsBytes(await entity.readAsBytes());
  }
  return dest;
}

/// 源码仓库没有编译产物；测试里放一个最小 PE 并注入真实 sha。
Future<void> _prepareNative(Directory plugin) async {
  final manifestFile = File('${plugin.path}/manifest.json');
  final manifest =
      jsonDecode(await manifestFile.readAsString()) as Map<String, Object?>;
  final native = manifest['native'];
  if (native is! Map) {
    return;
  }
  final artifact = (native['artifacts'] as List).first as Map;
  final entry = artifact['entry'] as String;
  final exe = File('${plugin.path}/$entry');
  await exe.parent.create(recursive: true);
  final bytes = List<int>.filled(512, 0);
  bytes[0] = 0x4d;
  bytes[1] = 0x5a;
  bytes[0x3c] = 0x80;
  bytes[0x80] = 0x50;
  bytes[0x81] = 0x45;
  bytes[0x84] = 0x64;
  bytes[0x85] = 0x86;
  await exe.writeAsBytes(bytes);
  artifact['sha256'] = await sha256File(exe);
  await manifestFile.writeAsString(jsonEncode(manifest));
}

void main() {
  if (!pluginSourceAvailable) {
    test('缺少 ../../lg-plugin', () {}, skip: 'lg-plugin 未检出，跳过官方插件包用例');
    return;
  }
  test('音乐键盘脚本包可安装、可用并可卸载', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    final data = await Directory.systemTemp.createTemp('dobuilder_keyboard_');
    try {
      final catalog = PluginCatalogService.instance;
      await catalog.load(dataDirectory: data);
      expect(catalog.entryFor('com.dobuilder.keyboard_music'), isNull);

      final source = await _copyPlugin(data);
      await _prepareNative(source);
      final manifest = await catalog.installFromDirectory(
        source.path,
        allowReservedIds: true,
      );
      expect(manifest.id, 'com.dobuilder.keyboard_music');
      expect(manifest.render.name, 'script');
      final entry = catalog.entryFor('com.dobuilder.keyboard_music');
      expect(entry, isNotNull);
      expect(entry!.source, PluginEntrySource.installed);
      expect(entry.usable, isTrue, reason: entry.disabledReason);
      expect(entry.isScriptUi, isTrue);
      expect(entry.scriptSource, contains('pluginUi'));
      expect(entry.scriptSource, contains('ui.keyGrid'));
      for (final action in entry.manifest.uses) {
        expect(
          PluginUiActionRegistry.instance.supports(action),
          isTrue,
          reason: '缺少宿主动作 $action',
        );
      }

      await catalog.uninstall('com.dobuilder.keyboard_music');
      expect(catalog.entryFor('com.dobuilder.keyboard_music'), isNull);
    } finally {
      if (await data.exists()) {
        await data.delete(recursive: true);
      }
    }
  });
}
