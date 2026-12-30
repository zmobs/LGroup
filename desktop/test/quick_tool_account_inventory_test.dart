import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lgroup_app_kit/models/quick_tool.dart';
import 'package:lgroup_app_kit/services/chat/inventory_service.dart';
import 'package:lgroup_app_kit/services/plugins/plugin_account_inventory.dart';
import 'package:lgroup_app_kit/services/plugins/plugin_catalog_service.dart';
import 'package:lgroup_app_kit/services/quick_tools_service.dart';

import 'support/plugin_source.dart';
import 'support/temp_dir.dart';

CloudInventory _inventoryWith({
  required String pluginId,
  required bool enabled,
  String installedVersion = '',
}) {
  return CloudInventory(
    rev: 1,
    projects: const <CloudProject>[],
    plugins: <CloudPlugin>[
      CloudPlugin(
        id: pluginId,
        enabled: enabled,
        installedVersion: installedVersion,
      ),
    ],
  );
}

void main() {
  if (!pluginSourceAvailable) {
    test('缺少 ../../lg-plugin', () {}, skip: 'lg-plugin 未检出，跳过官方插件包用例');
    return;
  }
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory data;

  setUp(() async {
    data = await Directory.systemTemp.createTemp('dobuilder_quick_account_');
    PluginAccountInventory.instance.resetForTest();
    await PluginCatalogService.instance.load(dataDirectory: data);
  });

  tearDown(() async {
    PluginAccountInventory.instance.resetForTest();
    await deleteTempDirectory(data);
  });

  QuickTool? jsConsoleTool() {
    for (final tool in QuickToolsService.instance.tools) {
      if (tool.id == QuickToolsService.jsConsoleToolId) {
        return tool;
      }
    }
    return null;
  }

  test('账号启用但本机未安装：入口仍显示但置灰并给出原因', () {
    PluginAccountInventory.instance.applyInventory(
      _inventoryWith(
        pluginId: QuickToolsService.jsConsolePluginId,
        enabled: true,
        installedVersion: '1.0.0',
      ),
    );

    final tool = jsConsoleTool();
    expect(tool, isNotNull);
    expect(tool!.kind.name, 'plugin');
    expect(tool.pluginId, QuickToolsService.jsConsolePluginId);
    expect(tool.available, isFalse);
    expect(tool.unavailableReason, contains('未安装'));
  });

  test('安装后同一账号入口恢复可用；账号停用后置灰', () async {
    PluginAccountInventory.instance.applyInventory(
      _inventoryWith(
        pluginId: QuickToolsService.jsConsolePluginId,
        enabled: true,
      ),
    );
    expect(jsConsoleTool()!.available, isFalse);

    await PluginCatalogService.instance.installFromDirectory(
      '$pluginSourceRoot/${QuickToolsService.jsConsolePluginId}',
      allowReservedIds: true,
    );
    final installed = jsConsoleTool();
    expect(installed, isNotNull);
    expect(installed!.available, isTrue, reason: installed.unavailableReason);

    PluginAccountInventory.instance.applyInventory(
      _inventoryWith(
        pluginId: QuickToolsService.jsConsolePluginId,
        enabled: false,
        installedVersion: '1.0.0',
      ),
    );
    final disabled = jsConsoleTool();
    expect(disabled, isNotNull);
    expect(disabled!.available, isFalse);
    expect(disabled.unavailableReason, contains('账号已停用'));

    await PluginCatalogService.instance.uninstall(
      QuickToolsService.jsConsolePluginId,
    );
    PluginAccountInventory.instance.applyInventory(
      _inventoryWith(
        pluginId: QuickToolsService.jsConsolePluginId,
        enabled: false,
      ),
    );
    expect(jsConsoleTool(), isNull);
  });

  test('未登录/无账号清单时回落本机安装态：未安装不显示', () {
    PluginAccountInventory.instance.applyInventory(null);
    expect(jsConsoleTool(), isNull);
  });
}
