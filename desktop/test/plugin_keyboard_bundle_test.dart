import 'dart:io';

import 'package:dobuilder_app_kit/services/plugins/plugin_catalog_service.dart';
import 'package:dobuilder_app_kit/services/plugins/plugin_host.dart';
import 'package:dobuilder_app_kit/services/plugins/plugin_ui_action_registry.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/plugin_source.dart';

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

      final manifest = await catalog.installFromDirectory(
        '$pluginSourceRoot/com.dobuilder.keyboard_music',
        allowReservedIds: true,
      );
      expect(manifest.id, 'com.dobuilder.keyboard_music');
      expect(manifest.uiKind.name, 'script');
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
