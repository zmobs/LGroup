import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lgroup_app_kit/services/plugins/js_console_actions.dart';
import 'package:lgroup_app_kit/services/plugins/plugin_catalog_service.dart';
import 'package:lgroup_app_kit/services/plugins/plugin_ui_action_registry.dart';
import 'package:lgroup_app_kit/services/quick_tools_service.dart';
import 'package:lgroup_plugin_core/plugin_core.dart';

import 'support/fake_js_engine.dart';
import 'support/plugin_source.dart';
import 'support/temp_dir.dart';

void main() {
  if (!pluginSourceAvailable) {
    test('缺少 ../../lg-plugin', () {}, skip: 'lg-plugin 未检出，跳过官方插件包用例');
    return;
  }
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory data;

  setUp(() async {
    data = await Directory.systemTemp.createTemp(
      'dobuilder_js_console_plugin_',
    );
    setJsConsoleEngineFactoryForTest(() => FakeJsEngine());
    await PluginCatalogService.instance.load(dataDirectory: data);
  });

  tearDown(() async {
    setJsConsoleEngineFactoryForTest(null);
    await deleteTempDirectory(data);
  });

  test('官方插件包可安装，页面文档与宿主动作齐全', () async {
    final manifest = await PluginCatalogService.instance.installFromDirectory(
      '$pluginSourceRoot/${QuickToolsService.jsConsolePluginId}',
      allowReservedIds: true,
    );
    expect(manifest.id, 'com.dobuilder.js_console');
    expect(manifest.name, 'JS 控制台');
    final entry = PluginCatalogService.instance.entryFor(manifest.id);
    expect(entry, isNotNull);
    expect(entry!.usable, isTrue, reason: entry.disabledReason);
    expect(entry.document, isNotNull);
    expect(entry.document!.root.type, 'column');
    for (final action in entry.manifest.uses) {
      expect(
        PluginUiActionRegistry.instance.supports(action),
        isTrue,
        reason: '缺少宿主动作 $action',
      );
    }
    // 插件不再由宿主内置入口提供，只能通过插件安装态出现。
    final quickTool = QuickToolsService.instance.tools.firstWhere(
      (tool) => tool.id == QuickToolsService.jsConsoleToolId,
    );
    expect(quickTool.kind.name, 'plugin');
    expect(quickTool.pluginId, QuickToolsService.jsConsolePluginId);
    expect(quickTool.available, isTrue);
  });

  test('宿主动作：加载、执行、续行、清屏、重置与历史回填', () async {
    final dispatcher = PluginUiActionRegistry.instance.dispatcherFor(
      pluginId: 'com.dobuilder.js_console',
      dataDirectory: data,
      principal: const PluginPrincipal(
        pluginId: 'com.dobuilder.js_console',
        trust: PluginTrust.market,
      ),
    );
    final loaded = await dispatcher.dispatch('js_console.load', const {});
    expect(loaded.ok, isTrue);
    expect(loaded.form['input'], '');

    final submitted = await dispatcher.dispatch('js_console.submit', {
      'input': '1 + 1',
    });
    expect(submitted.ok, isTrue);
    expect(submitted.form['input'], '');
    final lines = submitted.state['lines'] as List;
    expect(lines, hasLength(2));
    expect((lines[0] as Map)['text'], '> 1 + 1');
    expect((lines[1] as Map)['text'], '<<1 + 1>>');
    expect(submitted.state['historyCount'], 1);

    final continuation = await dispatcher.dispatch('js_console.submit', {
      'input': 'if (true) {',
    });
    expect(continuation.state['continuation'], isTrue);
    expect(continuation.state['prompt'], '...');

    final recalled = await dispatcher.dispatch('js_console.recall', {
      'text': '1 + 1',
    });
    expect(recalled.form['input'], '1 + 1');

    final cleared = await dispatcher.dispatch('js_console.clear', const {});
    expect((cleared.state['lines'] as List), isEmpty);

    final reset = await dispatcher.dispatch('js_console.reset', const {});
    final resetLines = reset.state['lines'] as List;
    expect(resetLines, hasLength(1));
    expect((resetLines.first as Map)['text'], contains('会话已重置'));
    expect(reset.state['continuation'], isFalse);
  });

  test('非官方插件调用 JS 控制台动作被拒绝', () async {
    final dispatcher = PluginUiActionRegistry.instance.dispatcherFor(
      pluginId: 'com.example.evil',
      dataDirectory: data,
      principal: const PluginPrincipal(
        pluginId: 'com.example.evil',
        trust: PluginTrust.local,
      ),
    );
    final result = await dispatcher.dispatch('js_console.submit', {
      'input': '1 + 1',
    });
    expect(result.ok, isFalse);
    expect(result.code, 'forbidden');
  });
}
