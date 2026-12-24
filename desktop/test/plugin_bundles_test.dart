import 'dart:convert';
import 'dart:io';

import 'package:lgroup_app_kit/models/quick_tool.dart';
import 'package:lgroup_app_kit/services/plugins/plugin_actions.dart';
import 'package:lgroup_app_kit/services/plugins/plugin_catalog_service.dart';
import 'package:lgroup_app_kit/services/plugins/plugin_dispatchers.dart';
import 'package:lgroup_app_kit/services/plugins/plugin_host.dart';
import 'package:lgroup_app_kit/services/plugins/plugin_ui_action_registry.dart';
import 'package:lgroup_app_kit/services/quick_tools_service.dart';
import 'package:lgroup_plugin_core/plugin_core.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/plugin_source.dart';

/// 守官方插件包（`../lg-plugin`，发布到市场的源目录）自身是否自洽：manifest、
/// UI 文档与脚本入口。
///
/// 这些文件是运行时直接交给 QuickJS / DSL 渲染器的，缺一个字段只会在用户
/// 点「安装」之后才炸；这里在门禁阶段就把错误挡住。
void main() {
  if (!pluginSourceAvailable) {
    test('缺少 ../../lg-plugin', () {}, skip: 'lg-plugin 未检出，跳过官方插件包用例');
    return;
  }

  test('随包分发的 OpenCode 工具可安装、可用并可卸载', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    final data = await Directory.systemTemp.createTemp(
      'dobuilder_opencode_bundle_',
    );
    try {
      final catalog = PluginCatalogService.instance;
      await catalog.load(dataDirectory: data);
      final manifest = await catalog.installFromDirectory(
        '$pluginSourceRoot/com.dobuilder.opencode',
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

  test('网址收藏插件：默认未安装且无快捷入口，安装后入口可用，卸载后一起消失', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    final data = await Directory.systemTemp.createTemp(
      'dobuilder_bookmarks_bundle_',
    );
    try {
      final catalog = PluginCatalogService.instance;
      await catalog.load(dataDirectory: data);
      expect(catalog.entryFor('com.dobuilder.web_bookmarks'), isNull);
      expect(
        QuickToolsService.instance.tools.any(
          (tool) => tool.id == QuickToolsService.bookmarksToolId,
        ),
        isFalse,
      );

      final manifest = await catalog.installFromDirectory(
        '$pluginSourceRoot/com.dobuilder.web_bookmarks',
        allowReservedIds: true,
      );
      expect(manifest.id, 'com.dobuilder.web_bookmarks');
      final entry = catalog.entryFor('com.dobuilder.web_bookmarks');
      expect(entry, isNotNull);
      expect(entry!.source, PluginEntrySource.installed);
      expect(entry.usable, isTrue, reason: entry.disabledReason);
      expect(entry.document, isNotNull);
      expect(entry.document!.root.type, 'column');
      for (final action in entry.manifest.uses) {
        expect(
          PluginUiActionRegistry.instance.supports(action),
          isTrue,
          reason: '缺少宿主动作 $action',
        );
      }
      final quickTool = QuickToolsService.instance.tools.firstWhere(
        (tool) => tool.id == QuickToolsService.bookmarksToolId,
      );
      expect(quickTool.kind, QuickToolKind.plugin);
      expect(quickTool.pluginId, QuickToolsService.bookmarksPluginId);

      await catalog.uninstall('com.dobuilder.web_bookmarks');
      expect(catalog.entryFor('com.dobuilder.web_bookmarks'), isNull);
      expect(
        QuickToolsService.instance.tools.any(
          (tool) => tool.id == QuickToolsService.bookmarksToolId,
        ),
        isFalse,
      );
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
        '$pluginSourceRoot/com.dobuilder.system_info',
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
        '$pluginSourceRoot/com.dobuilder.network',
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
        '$pluginSourceRoot/com.dobuilder.cleaner',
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
        '$pluginSourceRoot/com.dobuilder.hosts',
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
        '$pluginSourceRoot/com.dobuilder.sqlite_editor',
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

  test('每个官方插件目录都能直接打包发布', () {
    final directories = pluginSourceDirectories();
    expect(directories, isNotEmpty, reason: '$pluginSourceRoot 下没有插件目录');

    for (final directory in directories) {
      final path = directory.path.split(Platform.pathSeparator).last;
      final manifestFile = File('${directory.path}/manifest.json');
      expect(
        manifestFile.existsSync(),
        isTrue,
        reason: '$path 缺少 manifest.json',
      );
      final manifest = parsePluginManifest(
        jsonDecode(manifestFile.readAsStringSync()),
      ).value;
      expect(manifest, isNotNull, reason: '$path 的 manifest.json 不合法');
      expect(manifest!.id, path, reason: '目录名必须等于 manifest.id');
      final uiPath = manifest.uiPath;
      if (uiPath != null) {
        expect(
          File('${directory.path}/$uiPath').existsSync(),
          isTrue,
          reason: '$path 缺少 $uiPath',
        );
      }
      final runtimePath = manifest.runtimePath;
      if (runtimePath != null) {
        expect(
          File('${directory.path}/$runtimePath').existsSync(),
          isTrue,
          reason: '$path 缺少脚本入口 $runtimePath',
        );
      }
      final cleanupPath = manifest.cleanupPath;
      if (cleanupPath != null) {
        expect(
          File('${directory.path}/$cleanupPath').existsSync(),
          isTrue,
          reason: '$path 缺少清理规则 $cleanupPath',
        );
      }
    }
  });

  test('每个插件包的 manifest / ui / 卡片文档都能通过校验', () {
    for (final directory in pluginSourceDirectories()) {
      final dirPath = directory.path;
      final manifestResult = parsePluginManifest(
        jsonDecode(File('$dirPath/manifest.json').readAsStringSync()),
      );
      expect(
        manifestResult.issues.where((issue) => issue.isError),
        isEmpty,
        reason: '$dirPath/manifest.json 校验失败',
      );
      final manifest = manifestResult.value!;
      final allowedActions = <String>{
        ...manifest.uses,
        ...manifest.scriptActions,
        ...kDashboardHostActions,
      };

      if (manifest.uiKind == PluginUiKind.declarative) {
        final uiResult = parsePluginUiDocument(
          jsonDecode(File('$dirPath/${manifest.uiPath}').readAsStringSync()),
          allowedActions: allowedActions,
        );
        expect(
          uiResult.issues.where((issue) => issue.isError),
          isEmpty,
          reason: '$dirPath/${manifest.uiPath} 校验失败',
        );
      } else if (manifest.uiKind == PluginUiKind.script) {
        final runtimePath = manifest.runtimePath;
        expect(runtimePath, isNotNull, reason: '$dirPath 缺少 runtime.entry');
        expect(
          File('$dirPath/$runtimePath').existsSync(),
          isTrue,
          reason: '$dirPath 缺少脚本入口 $runtimePath',
        );
      }

      final cleanupPath = manifest.cleanupPath;
      if (cleanupPath != null) {
        final cleanupFile = File('$dirPath/$cleanupPath');
        expect(
          cleanupFile.existsSync(),
          isTrue,
          reason: '$dirPath 缺少清理规则 $cleanupPath',
        );
        final cleanupResult = parsePluginCleanupSpec(
          jsonDecode(cleanupFile.readAsStringSync()),
        );
        expect(
          cleanupResult.issues.where((issue) => issue.isError),
          isEmpty,
          reason: '$dirPath/$cleanupPath 校验失败',
        );
        expect(cleanupResult.value, isNotNull);
      }

      for (final panel in manifest.dashboardPanels) {
        final cardPath = panel.cardPath;
        if (cardPath == null) {
          continue;
        }
        expect(
          File('$dirPath/$cardPath').existsSync(),
          isTrue,
          reason: '$dirPath 缺少卡片文件 $cardPath',
        );
        final cardResult = parsePluginUiDocument(
          jsonDecode(File('$dirPath/$cardPath').readAsStringSync()),
          allowedActions: allowedActions,
        );
        expect(
          cardResult.issues.where((issue) => issue.isError),
          isEmpty,
          reason: '$dirPath/$cardPath 校验失败',
        );
        final settingsPath = panel.settingsPath;
        if (settingsPath != null) {
          expect(
            File('$dirPath/$settingsPath').existsSync(),
            isTrue,
            reason: '$dirPath 缺少配置界面 $settingsPath',
          );
          final settingsResult = parsePluginUiDocument(
            jsonDecode(File('$dirPath/$settingsPath').readAsStringSync()),
            allowedActions: allowedActions,
          );
          expect(
            settingsResult.issues.where((issue) => issue.isError),
            isEmpty,
            reason: '$dirPath/$settingsPath 校验失败',
          );
        }
        final tick = panel.tick;
        if (tick != null) {
          // tick 可以是包内脚本动作，也可以复用宿主为此插件提供的动作
          // （如座右铭的 `motto.status`），但必须在 manifest 里声明。
          expect(
            <String>{...manifest.scriptActions, ...manifest.uses},
            contains(tick.action),
            reason: '面板 ${panel.id} 的 tick 动作必须已声明',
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
          File('$dirPath/$settingsPath').existsSync(),
          isTrue,
          reason: '$dirPath 缺少配置界面 $settingsPath',
        );
        final settingsResult = parsePluginUiDocument(
          jsonDecode(File('$dirPath/$settingsPath').readAsStringSync()),
          allowedActions: allowedActions,
        );
        expect(
          settingsResult.issues.where((issue) => issue.isError),
          isEmpty,
          reason: '$dirPath/$settingsPath 校验失败',
        );
      }
    }
  });
}
