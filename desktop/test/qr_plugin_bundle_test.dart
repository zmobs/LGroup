import 'dart:io';

import 'package:dobuilder_app_kit/services/plugins/plugin_catalog_service.dart';
import 'package:dobuilder_app_kit/services/plugins/plugin_host.dart';
import 'package:dobuilder_app_kit/services/plugins/plugin_ui_action_registry.dart';
import 'package:dobuilder_app_kit/services/quick_tools_service.dart';
import 'package:dobuilder_plugin_core/plugin_core.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/temp_dir.dart';
import 'support/plugin_source.dart';

/// 二维码已迁为随包分发插件：默认不安装，安装后进入统一目录与快捷入口，
/// 卸载后页面、快捷入口一起消失。
void main() {
  if (!pluginSourceAvailable) {
    test('缺少 ../../lg-plugin', () {}, skip: 'lg-plugin 未检出，跳过官方插件包用例');
    return;
  }
  TestWidgetsFlutterBinding.ensureInitialized();

  test('二维码随包分发：默认未安装，安装可用，卸载后入口消失', () async {
    final data = Directory.systemTemp.createTempSync('dobuilder_qr_bundle_');
    addTearDown(() => deleteTempDirectory(data));
    final catalog = PluginCatalogService.instance;
    await catalog.load(dataDirectory: data);

    expect(catalog.entryFor('com.dobuilder.qr_code'), isNull);
    expect(catalog.isInstalled('com.dobuilder.qr_code'), isFalse);
    expect(
      QuickToolsService.instance.tools.any(
        (tool) => tool.id == QuickToolsService.qrCodeToolId,
      ),
      isFalse,
    );

    final manifest = await catalog.installFromDirectory(
      '$pluginSourceRoot/com.dobuilder.qr_code',
      allowReservedIds: true,
    );
    expect(manifest.id, 'com.dobuilder.qr_code');
    expect(manifest.uiKind, PluginUiKind.declarative);
    expect(
      QuickToolsService.instance.tools.any(
        (tool) => tool.id == QuickToolsService.qrCodeToolId,
      ),
      isTrue,
    );

    final entry = catalog.entryFor('com.dobuilder.qr_code');
    expect(entry, isNotNull);
    expect(entry!.source, PluginEntrySource.installed);
    expect(entry.usable, isTrue, reason: entry.disabledReason);
    expect(entry.document, isNotNull);
    expect(entry.scriptSource, isNotNull);
    for (final action in entry.manifest.uses) {
      expect(
        PluginUiActionRegistry.instance.supports(action),
        isTrue,
        reason: '缺少宿主动作 $action',
      );
    }

    await catalog.uninstall('com.dobuilder.qr_code');
    expect(catalog.entryFor('com.dobuilder.qr_code'), isNull);
    expect(catalog.isInstalled('com.dobuilder.qr_code'), isFalse);
    expect(
      QuickToolsService.instance.tools.any(
        (tool) => tool.id == QuickToolsService.qrCodeToolId,
      ),
      isFalse,
    );
  });
}
