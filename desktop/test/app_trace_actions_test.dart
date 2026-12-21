import 'dart:convert';
import 'dart:io';

import 'package:dobuilder_app_kit/data/app_config.dart';
import 'package:dobuilder_app_kit/services/plugins/plugin_action.dart';
import 'package:dobuilder_app_kit/services/plugins/plugin_ui_action_registry.dart';
import 'package:dobuilder_plugin_core/plugin_core.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'support/plugin_source.dart';

void main() {
  if (!pluginSourceAvailable) {
    test('缺少 ../../lg-plugin', () {}, skip: 'lg-plugin 未检出，跳过官方插件包用例');
    return;
  }
  late Directory temp;
  late PluginCleanupSpec cleanupSpec;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('dobuilder_trace_actions_');
    final previous = AppConfig.instance;
    AppConfig.instance = AppConfig(
      rootDirectory: Directory(p.join(temp.path, 'config')),
    );
    addTearDown(() {
      AppConfig.instance = previous;
    });
    final parsed = parsePluginCleanupSpec(
      jsonDecode(
        File('$pluginSourceRoot/com.dobuilder.opencode/cleanup.json')
            .readAsStringSync(),
      ),
    );
    expect(parsed.hasErrors, isFalse, reason: parsed.issues.join('\n'));
    cleanupSpec = parsed.value!;
  });

  tearDown(() async {
    if (await temp.exists()) {
      await temp.delete(recursive: true);
    }
  });

  PluginActionDispatcher officialDispatcher() {
    return PluginUiActionRegistry.builtin().dispatcherFor(
      pluginId: 'com.dobuilder.opencode',
      dataDirectory: temp,
      cleanup: cleanupSpec,
      permissions: const <String>{'files', 'process'},
    );
  }

  test('官方插件可以保存并回读清理设置', () async {
    final custom = await Directory(p.join(temp.path, 'opencode-data'))
        .create(recursive: true);
    final dispatcher = officialDispatcher();

    final saved = await dispatcher.dispatch('app_traces.save_settings', {
      'customPaths': '${custom.path}\n\n',
      'reinstallCommand': '  npm i -g opencode-ai@latest  ',
    });
    expect(saved.ok, isTrue, reason: saved.message);
    expect(await AppConfig.instance.readTraceDataDirectories('opencode'), [
      p.normalize(p.absolute(custom.path)),
    ]);
    expect(
      await AppConfig.instance.readTraceReinstallCommand('opencode'),
      isNull,
      reason: '与默认值相同的重装命令不落盘为自定义',
    );

    final loaded = await dispatcher.dispatch('app_traces.load', const {});
    expect(loaded.ok, isTrue);
    expect(loaded.form['customPaths'], p.normalize(p.absolute(custom.path)));
    expect(loaded.form['reinstallCommand'], 'npm i -g opencode-ai@latest');
  });

  test('不安全的自定义目录会被拒绝', () async {
    final root = Platform.isWindows ? r'C:\' : '/';
    final result = await officialDispatcher().dispatch(
      'app_traces.save_settings',
      {'customPaths': root, 'reinstallCommand': ''},
    );
    expect(result.ok, isFalse);
    expect(result.code, 'unsafe_path');
  });

  test('插件包没有声明清理规则时返回 cleanup_rules_missing', () async {
    final dispatcher = PluginUiActionRegistry.builtin().dispatcherFor(
      pluginId: 'com.dobuilder.opencode',
      dataDirectory: temp,
      permissions: const <String>{'files', 'process'},
    );
    final result = await dispatcher.dispatch('app_traces.scan', {
      'customPaths': '',
    });
    expect(result.ok, isFalse);
    expect(result.code, 'cleanup_rules_missing');
  });

  test('扫描动作在 isolate 中按插件规则执行并返回结果', () async {
    final spec = parsePluginCleanupSpec({
      'schemaVersion': 1,
      'appId': 'test',
      'name': '测试应用',
      'targets': [
        {
          'path':
              r'$HOME/.dobuilder-missing-cleanup-'
              '${DateTime.now().microsecondsSinceEpoch}',
          'label': '不存在的目录',
          'group': '配置与数据',
        },
      ],
    }).value!;
    final dispatcher = PluginUiActionRegistry.builtin().dispatcherFor(
      pluginId: 'com.dobuilder.opencode',
      dataDirectory: temp,
      cleanup: spec,
      permissions: const <String>{'files', 'process'},
    );
    final result = await dispatcher.dispatch('app_traces.scan', {
      'customPaths': '',
    });
    expect(result.ok, isTrue, reason: result.message);
    expect(result.state['existsCount'], 0);
    expect(result.state['locations'], isEmpty);
    expect(result.state['appName'], '测试应用');
  });

  test('合并后的 OpenCode 插件包引用的动作都已注册', () {
    final manifestFile = File(
      '$pluginSourceRoot/com.dobuilder.opencode/manifest.json',
    );
    expect(manifestFile.existsSync(), isTrue);
    final manifest = parsePluginManifest(
      jsonDecode(manifestFile.readAsStringSync()),
    ).value;
    expect(manifest, isNotNull);
    final parsedManifest = manifest!;
    expect(parsedManifest.cleanupPath, 'cleanup.json');
    final registry = PluginUiActionRegistry.builtin();
    for (final action in parsedManifest.uses) {
      expect(registry.supports(action), isTrue, reason: '未注册动作：$action');
    }
    expect(parsedManifest.dashboardPanels, isNotEmpty);
    expect(
      parsedManifest.dashboardPanels.map((panel) => panel.id),
      containsAll(<String>[
        'opencode_quota.rolling',
        'opencode_quota.weekly',
        'opencode_quota.monthly',
        'opencode_quota',
      ]),
    );
  });

  test('非官方插件不能调用系统级清理动作', () async {
    final dispatcher = PluginUiActionRegistry.builtin().dispatcherFor(
      pluginId: 'com.example.thirdparty',
      dataDirectory: temp,
    );
    final result = await dispatcher.dispatch('app_traces.save_settings', {
      'customPaths': '',
      'reinstallCommand': '',
    });
    expect(result.ok, isFalse);
    expect(result.code, 'forbidden');
  });
}
