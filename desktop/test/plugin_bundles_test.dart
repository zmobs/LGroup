import 'dart:convert';
import 'dart:io';

import 'package:dobuilder_app_kit/services/plugins/plugin_actions.dart';
import 'package:dobuilder_app_kit/services/plugins/plugin_catalog_service.dart';
import 'package:dobuilder_app_kit/services/plugins/plugin_dispatchers.dart';
import 'package:dobuilder_app_kit/services/plugins/plugin_host.dart';
import 'package:dobuilder_app_kit/services/plugins/plugin_ui_action_registry.dart';
import 'package:dobuilder_plugin_core/plugin_core.dart';
import 'package:flutter_test/flutter_test.dart';

/// 守官方插件包（plugins/official，发布到市场的源目录）自身是否自洽：索引、manifest、UI 文档与脚本入口。
///
/// 这些文件是运行时直接交给 QuickJS / DSL 渲染器的，缺一个字段只会在用户
/// 点「安装」之后才炸；这里在门禁阶段就把错误挡住。
void main() {
  final bundleRoot = Directory('plugins/official');
  final indexFile = File('${bundleRoot.path}/index.json');

  test('随包分发的 OpenCode 工具可安装、可用并可卸载', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    final data = await Directory.systemTemp.createTemp(
      'dobuilder_opencode_bundle_',
    );
    try {
      final catalog = PluginCatalogService.instance;
      await catalog.load(dataDirectory: data);
      final manifest = await catalog.installFromDirectory(
        'plugins/official/com.dobuilder.opencode',
        allowReservedIds: true,
      );
      expect(manifest.id, 'com.dobuilder.opencode');
      final entry = catalog.entryFor('com.dobuilder.opencode');
      expect(entry, isNotNull);
      expect(entry!.source, PluginEntrySource.installed);
      expect(entry.usable, isTrue, reason: entry.disabledReason);
      expect(entry.document, isNotNull);
      expect(entry.dashboardPanels, hasLength(4));
      expect(entry.manifest.name, 'OpenCode 工具');
      expect(entry.cleanup, isNotNull);
      expect(entry.cleanup!.appId, 'opencode');
      expect(entry.cleanup!.targets, isNotEmpty);
      await catalog.uninstall('com.dobuilder.opencode');
      expect(catalog.entryFor('com.dobuilder.opencode'), isNull);
    } finally {
      if (await data.exists()) {
        await data.delete(recursive: true);
      }
    }
  });

  test('网址收藏管理界面可安装、可用并可卸载', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    final data = await Directory.systemTemp.createTemp(
      'dobuilder_bookmarks_bundle_',
    );
    try {
      final catalog = PluginCatalogService.instance;
      await catalog.load(dataDirectory: data);
      expect(catalog.entryFor('com.dobuilder.web_bookmarks'), isNull);
      final manifest = await catalog.installFromDirectory(
        'plugins/official/com.dobuilder.web_bookmarks',
        allowReservedIds: true,
      );
      expect(manifest.id, 'com.dobuilder.web_bookmarks');
      final entry = catalog.entryFor('com.dobuilder.web_bookmarks');
      expect(entry, isNotNull);
      expect(entry!.source, PluginEntrySource.installed);
      expect(entry.usable, isTrue, reason: entry.disabledReason);
      expect(entry.document, isNotNull);
      expect(entry.document!.root.type, 'column');
      await catalog.uninstall('com.dobuilder.web_bookmarks');
      expect(catalog.entryFor('com.dobuilder.web_bookmarks'), isNull);
    } finally {
      if (await data.exists()) {
        await data.delete(recursive: true);
      }
    }
  });

  test('系统信息随包分发：默认未安装，安装后可用，卸载后消失', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    final data = await Directory.systemTemp.createTemp(
      'dobuilder_system_info_bundle_',
    );
    try {
      final catalog = PluginCatalogService.instance;
      await catalog.load(dataDirectory: data);
      expect(catalog.entryFor('com.dobuilder.system_info'), isNull);

      final manifest = await catalog.installFromDirectory(
        'plugins/official/com.dobuilder.system_info',
        allowReservedIds: true,
      );
      expect(manifest.id, 'com.dobuilder.system_info');
      expect(manifest.dashboardPanels.map((panel) => panel.id), [
        'system_info',
      ]);
      final entry = catalog.entryFor('com.dobuilder.system_info');
      expect(entry, isNotNull);
      expect(entry!.source, PluginEntrySource.installed);
      expect(entry.usable, isTrue, reason: entry.disabledReason);
      expect(entry.document, isNotNull);
      for (final action in entry.manifest.uses) {
        expect(
          PluginUiActionRegistry.instance.supports(action),
          isTrue,
          reason: '缺少宿主动作 $action',
        );
      }

      await catalog.uninstall('com.dobuilder.system_info');
      expect(catalog.entryFor('com.dobuilder.system_info'), isNull);
    } finally {
      if (await data.exists()) {
        await data.delete(recursive: true);
      }
    }
  });

  test('本机 IP 随包分发：默认未安装，安装后动作可用，卸载后消失', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    final data = await Directory.systemTemp.createTemp(
      'dobuilder_network_bundle_',
    );
    try {
      final catalog = PluginCatalogService.instance;
      await catalog.load(dataDirectory: data);
      expect(catalog.entryFor('com.dobuilder.network'), isNull);

      final manifest = await catalog.installFromDirectory(
        'plugins/official/com.dobuilder.network',
        allowReservedIds: true,
      );
      expect(manifest.id, 'com.dobuilder.network');
      final entry = catalog.entryFor('com.dobuilder.network');
      expect(entry, isNotNull);
      expect(entry!.source, PluginEntrySource.installed);
      expect(entry.usable, isTrue, reason: entry.disabledReason);
      expect(entry.document, isNotNull);
      for (final action in entry.manifest.uses) {
        expect(
          PluginUiActionRegistry.instance.supports(action),
          isTrue,
          reason: '缺少宿主动作 $action',
        );
      }
      // 本机 IP 页面迁入 bundle 后，分身/机器人动作仍由宿主提供。
      expect(PluginActionRegistry().find('network', 'public_ip'), isNotNull);

      await catalog.uninstall('com.dobuilder.network');
      expect(catalog.entryFor('com.dobuilder.network'), isNull);
    } finally {
      if (await data.exists()) {
        await data.delete(recursive: true);
      }
    }
  });

  test('C 盘清理声明式包：默认未安装，安装后可用，卸载后消失', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    final data = await Directory.systemTemp.createTemp(
      'dobuilder_cleaner_bundle_',
    );
    try {
      final catalog = PluginCatalogService.instance;
      await catalog.load(dataDirectory: data);
      expect(catalog.entryFor('com.dobuilder.cleaner'), isNull);

      final manifest = await catalog.installFromDirectory(
        'plugins/official/com.dobuilder.cleaner',
        allowReservedIds: true,
      );
      expect(manifest.id, 'com.dobuilder.cleaner');
      final entry = catalog.entryFor('com.dobuilder.cleaner');
      expect(entry, isNotNull);
      expect(entry!.source, PluginEntrySource.installed);
      expect(entry.usable, isTrue, reason: entry.disabledReason);
      expect(entry.isBuiltinUi, isFalse);
      expect(entry.document, isNotNull);
      for (final action in entry.manifest.uses) {
        expect(
          PluginUiActionRegistry.instance.supports(action),
          isTrue,
          reason: '缺少宿主动作 $action',
        );
      }

      await catalog.uninstall('com.dobuilder.cleaner');
      expect(catalog.entryFor('com.dobuilder.cleaner'), isNull);
    } finally {
      if (await data.exists()) {
        await data.delete(recursive: true);
      }
    }
  });

  test('Hosts 声明式包：默认未安装，安装后可用，卸载后消失', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    final data = await Directory.systemTemp.createTemp(
      'dobuilder_hosts_bundle_',
    );
    try {
      final catalog = PluginCatalogService.instance;
      await catalog.load(dataDirectory: data);
      expect(catalog.entryFor('com.dobuilder.hosts'), isNull);

      final manifest = await catalog.installFromDirectory(
        'plugins/official/com.dobuilder.hosts',
        allowReservedIds: true,
      );
      expect(manifest.id, 'com.dobuilder.hosts');
      final entry = catalog.entryFor('com.dobuilder.hosts');
      expect(entry, isNotNull);
      expect(entry!.source, PluginEntrySource.installed);
      expect(entry.usable, isTrue, reason: entry.disabledReason);
      expect(entry.isBuiltinUi, isFalse);
      expect(entry.document, isNotNull);
      for (final action in entry.manifest.uses) {
        expect(
          PluginUiActionRegistry.instance.supports(action),
          isTrue,
          reason: '缺少宿主动作 $action',
        );
      }

      await catalog.uninstall('com.dobuilder.hosts');
      expect(catalog.entryFor('com.dobuilder.hosts'), isNull);
    } finally {
      if (await data.exists()) {
        await data.delete(recursive: true);
      }
    }
  });

  test('SQLite 编辑工具脚本 UI 包：默认未安装，安装后可用，卸载后消失', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    final data = await Directory.systemTemp.createTemp(
      'dobuilder_sqlite_bundle_',
    );
    try {
      final catalog = PluginCatalogService.instance;
      await catalog.load(dataDirectory: data);
      expect(catalog.entryFor('com.dobuilder.sqlite_editor'), isNull);

      final manifest = await catalog.installFromDirectory(
        'plugins/official/com.dobuilder.sqlite_editor',
        allowReservedIds: true,
      );
      expect(manifest.id, 'com.dobuilder.sqlite_editor');
      final entry = catalog.entryFor('com.dobuilder.sqlite_editor');
      expect(entry, isNotNull);
      expect(entry!.source, PluginEntrySource.installed);
      expect(entry.usable, isTrue, reason: entry.disabledReason);
      expect(entry.isBuiltinUi, isFalse);
      expect(entry.isScriptUi, isTrue);
      expect(entry.document, isNull);
      expect(entry.scriptSource, isNotNull);
      final dispatcher = pluginDispatcherForEntry(
        entry: entry,
        dataDirectory: data,
      );
      expect(dispatcher, isA<PluginScriptActionDispatcher>());
      if (dispatcher is PluginScriptActionDispatcher) {
        expect(dispatcher.uiEngine, isNotNull);
        dispatcher.dispose();
      }
      for (final action in entry.manifest.uses) {
        expect(
          PluginUiActionRegistry.instance.supports(action),
          isTrue,
          reason: '缺少宿主动作 $action',
        );
      }

      await catalog.uninstall('com.dobuilder.sqlite_editor');
      expect(catalog.entryFor('com.dobuilder.sqlite_editor'), isNull);
    } finally {
      if (await data.exists()) {
        await data.delete(recursive: true);
      }
    }
  });

  test('插件包索引指向真实存在的包目录', () {
    expect(indexFile.existsSync(), isTrue);
    final index = jsonDecode(indexFile.readAsStringSync()) as Map;
    final plugins = index['plugins'] as List;
    expect(plugins, isNotEmpty);

    for (final raw in plugins) {
      final entry = raw as Map;
      final path = entry['path'] as String;
      final directory = Directory('${bundleRoot.path}/$path');
      expect(directory.existsSync(), isTrue, reason: '索引里的 $path 不存在');
      final files = (entry['files'] as List).cast<String>();
      expect(files, contains('ui.json'));
      if (path == 'com.dobuilder.opencode') {
        expect(files, contains('cleanup.json'));
      }
      for (final file in files) {
        expect(
          File('${directory.path}/$file').existsSync(),
          isTrue,
          reason: '$path 缺少文件 $file',
        );
      }
    }
  });

  test('每个插件包的 manifest / ui / 卡片文档都能通过校验', () {
    final index = jsonDecode(indexFile.readAsStringSync()) as Map;
    for (final raw in (index['plugins'] as List).cast<Map>()) {
      final directory = '${bundleRoot.path}/${raw['path']}';
      final manifestResult = parsePluginManifest(
        jsonDecode(File('$directory/manifest.json').readAsStringSync()),
      );
      expect(
        manifestResult.issues.where((issue) => issue.isError),
        isEmpty,
        reason: '$directory/manifest.json 校验失败',
      );
      final manifest = manifestResult.value!;
      final allowedActions = <String>{
        ...manifest.uses,
        ...manifest.scriptActions,
        ...kDashboardHostActions,
      };

      if (manifest.uiKind == PluginUiKind.declarative) {
        final uiResult = parsePluginUiDocument(
          jsonDecode(File('$directory/${manifest.uiPath}').readAsStringSync()),
          allowedActions: allowedActions,
        );
        expect(
          uiResult.issues.where((issue) => issue.isError),
          isEmpty,
          reason: '$directory/${manifest.uiPath} 校验失败',
        );
      } else if (manifest.uiKind == PluginUiKind.script) {
        final runtimePath = manifest.runtimePath;
        expect(runtimePath, isNotNull, reason: '$directory 缺少 runtime.entry');
        expect(
          File('$directory/$runtimePath').existsSync(),
          isTrue,
          reason: '$directory 缺少脚本入口 $runtimePath',
        );
      }

      final cleanupPath = manifest.cleanupPath;
      if (cleanupPath != null) {
        final cleanupFile = File('$directory/$cleanupPath');
        expect(
          cleanupFile.existsSync(),
          isTrue,
          reason: '$directory 缺少清理规则 $cleanupPath',
        );
        final cleanupResult = parsePluginCleanupSpec(
          jsonDecode(cleanupFile.readAsStringSync()),
        );
        expect(
          cleanupResult.issues.where((issue) => issue.isError),
          isEmpty,
          reason: '$directory/$cleanupPath 校验失败',
        );
        expect(cleanupResult.value, isNotNull);
      }

      for (final panel in manifest.dashboardPanels) {
        final cardPath = panel.cardPath;
        if (cardPath == null) {
          continue;
        }
        expect(
          File('$directory/$cardPath').existsSync(),
          isTrue,
          reason: '$directory 缺少卡片文件 $cardPath',
        );
        final cardResult = parsePluginUiDocument(
          jsonDecode(File('$directory/$cardPath').readAsStringSync()),
          allowedActions: allowedActions,
        );
        expect(
          cardResult.issues.where((issue) => issue.isError),
          isEmpty,
          reason: '$directory/$cardPath 校验失败',
        );
        final settingsPath = panel.settingsPath;
        if (settingsPath != null) {
          expect(
            File('$directory/$settingsPath').existsSync(),
            isTrue,
            reason: '$directory 缺少配置界面 $settingsPath',
          );
          final settingsResult = parsePluginUiDocument(
            jsonDecode(File('$directory/$settingsPath').readAsStringSync()),
            allowedActions: allowedActions,
          );
          expect(
            settingsResult.issues.where((issue) => issue.isError),
            isEmpty,
            reason: '$directory/$settingsPath 校验失败',
          );
        }
        final tick = panel.tick;
        if (tick != null) {
          expect(
            manifest.scriptActions,
            contains(tick.action),
            reason: '面板 ${panel.id} 的 tick 动作必须由包内脚本实现',
          );
        }
      }
      // 卡片配置界面也可能存在没有 card 的面板（progress/status）。
      for (final panel in manifest.dashboardPanels) {
        final settingsPath = panel.settingsPath;
        if (panel.cardPath != null || settingsPath == null) {
          continue;
        }
        expect(
          File('$directory/$settingsPath').existsSync(),
          isTrue,
          reason: '$directory 缺少配置界面 $settingsPath',
        );
        final settingsResult = parsePluginUiDocument(
          jsonDecode(File('$directory/$settingsPath').readAsStringSync()),
          allowedActions: allowedActions,
        );
        expect(
          settingsResult.issues.where((issue) => issue.isError),
          isEmpty,
          reason: '$directory/$settingsPath 校验失败',
        );
      }
    }
  });
}
