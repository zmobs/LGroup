import 'dart:convert';
import 'dart:io';

import 'package:lgroup_app_kit/services/plugins/plugin_ui_action_registry.dart';
import 'package:lgroup_app_kit/services/plugins/plugin_descriptor.dart';
import 'package:lgroup_plugin_engine/lgroup_plugin_engine.dart';
import 'package:lgroup_plugin_core/plugin_core.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('损坏的已安装包会记录加载失败原因，而不是静默消失', () async {
    final data = await Directory.systemTemp.createTemp('dobuilder_bad_host_');
    addTearDown(() async {
      if (await data.exists()) {
        await data.delete(recursive: true);
      }
    });
    final pluginsDir = Directory(p.join(data.path, 'plugins'));
    await Directory(p.join(pluginsDir.path, 'com.example.broken', '1.0.0'))
        .create(recursive: true);
    await File(p.join(pluginsDir.path, 'installed.json')).writeAsString(
      jsonEncode(<String, Object?>{
        'schemaVersion': 1,
        'plugins': <String, Object?>{
          'com.example.broken': <String, Object?>{
            'version': '1.0.0',
            'enabled': true,
          },
        },
      }),
    );

    final failures = <PluginLoadFailure>[];
    final entries = await PluginHost.load(
      dataDirectory: data,
      registry: PluginUiActionRegistry.instance,
      role: PluginRole.primary,
      platformId: 'windows',
      appVersion: '1.2.0',
      failures: failures,
    );
    expect(
      entries.where((entry) => entry.manifest.id == 'com.example.broken'),
      isEmpty,
    );
    expect(failures, hasLength(1));
    expect(failures.single.pluginId, 'com.example.broken');
    expect(failures.single.version, '1.0.0');
    expect(failures.single.reason, contains('manifest.json'));
  });

  test('requires.capabilities 缺失时插件不可用，安装提供者后恢复', () async {
    final data = await Directory.systemTemp.createTemp(
      'dobuilder_capability_dep_',
    );
    addTearDown(() async {
      if (await data.exists()) {
        await data.delete(recursive: true);
      }
    });
    void installPlugin(
      String pluginId,
      Map<String, Object?> manifestExtra,
      List<String> actions,
    ) {
      final dir = Directory(p.join(data.path, 'plugins', pluginId, '1.0.0'))
        ..createSync(recursive: true);
      File(p.join(dir.path, 'manifest.json')).writeAsStringSync(
        jsonEncode(<String, Object?>{
          'schemaVersion': 1,
          'apiVersion': 1,
          'id': pluginId,
          'name': pluginId,
          'version': '1.0.0',
          'kind': 'capability',
          'uses': <Object?>[],
          'runtime': <String, Object?>{'entry': 'main.js'},
          'actions': actions,
          ...manifestExtra,
        }),
      );
      File(p.join(dir.path, 'main.js')).writeAsStringSync('');
    }

    const providerId = 'com.example.calendar_provider';
    const consumerId = 'com.example.calendar_consumer';
    installPlugin(providerId, <String, Object?>{
      'provides': <String>['calendar.workday'],
    }, <String>['calendar.workday']);
    installPlugin(consumerId, <String, Object?>{
      'requires': <String, Object?>{
        'capabilities': <String>['calendar.workday'],
      },
    }, <String>['workday.status']);

    Future<List<PluginHostEntry>> load(Set<String> installedIds) {
      File(p.join(data.path, 'plugins', 'installed.json')).writeAsStringSync(
        jsonEncode(<String, Object?>{
          'schemaVersion': 1,
          'plugins': <String, Object?>{
            for (final id in installedIds)
              id: <String, Object?>{'version': '1.0.0', 'enabled': true},
          },
        }),
      );
      return PluginHost.load(
        dataDirectory: data,
        registry: PluginUiActionRegistry.instance,
        role: PluginRole.primary,
        platformId: 'windows',
        appVersion: '1.2.0',
      );
    }

    final consumerOnly = await load(const <String>{consumerId});
    final consumer = consumerOnly.firstWhere(
      (entry) => entry.manifest.id == consumerId,
    );
    expect(consumer.usable, isFalse);
    expect(consumer.missingCapabilities, <String>['calendar.workday']);
    expect(consumer.disabledReason, contains('calendar.workday'));

    final both = await load(const <String>{providerId, consumerId});
    final readyConsumer = both.firstWhere(
      (entry) => entry.manifest.id == consumerId,
    );
    final provider = both.firstWhere(
      (entry) => entry.manifest.id == providerId,
    );
    expect(provider.usable, isTrue);
    expect(readyConsumer.usable, isTrue);
    expect(readyConsumer.missingCapabilities, isEmpty);
  });

  test('requiresComponents 前置组件缺失时插件不可用且不作为能力提供者', () async {
    final data = await Directory.systemTemp.createTemp(
      'dobuilder_component_dep_',
    );
    addTearDown(() async {
      if (await data.exists()) {
        await data.delete(recursive: true);
      }
    });
    final pluginId = 'com.example.browserplugin';
    final dir = Directory(p.join(data.path, 'plugins', pluginId, '1.0.0'))
      ..createSync(recursive: true);
    File(p.join(dir.path, 'manifest.json')).writeAsStringSync(
      jsonEncode(<String, Object?>{
        'schemaVersion': 1,
        'apiVersion': 1,
        'id': pluginId,
        'name': '内置浏览器插件',
        'version': '1.0.0',
        'kind': 'capability',
        'uses': <String>['motto.load'],
        'requiresComponents': <String>['cef'],
        'runtime': <String, Object?>{'entry': 'main.js'},
        'actions': <String>['browser.open'],
        'provides': <String>['browser.open'],
      }),
    );
    File(p.join(dir.path, 'main.js')).writeAsStringSync('function run(){}');
    File(p.join(data.path, 'plugins', 'installed.json')).writeAsStringSync(
      jsonEncode(<String, Object?>{
        'schemaVersion': 1,
        'plugins': <String, Object?>{
          pluginId: <String, Object?>{'version': '1.0.0', 'enabled': true},
        },
      }),
    );

    Future<List<PluginHostEntry>> load(Set<String> installedComponents) {
      return PluginHost.load(
        dataDirectory: data,
        registry: PluginUiActionRegistry.instance,
        role: PluginRole.primary,
        platformId: 'windows',
        appVersion: '1.2.0',
        installedComponents: installedComponents,
      );
    }

    final missingEntries = await load(const <String>{});
    final missing = missingEntries.firstWhere(
      (entry) => entry.manifest.id == pluginId,
    );
    expect(missing.enabled, isTrue);
    expect(missing.usable, isFalse);
    expect(missing.missingComponents, <String>['cef']);
    expect(missing.disabledReason, contains('cef'));
    expect(
      PluginCapabilityProviderRegistry(entries: () => missingEntries)
          .providersFor('browser.open'),
      isEmpty,
    );

    final readyEntries = await load(const <String>{'cef'});
    final ready = readyEntries.firstWhere(
      (entry) => entry.manifest.id == pluginId,
    );
    expect(ready.usable, isTrue);
    expect(ready.missingComponents, isEmpty);
    expect(ready.disabledReason, isEmpty);
    expect(
      PluginCapabilityProviderRegistry(entries: () => readyEntries)
          .providersFor('browser.open')
          .single
          .pluginId,
      pluginId,
    );
  });

  test('座右铭已改为市场分发，未安装时不在插件目录', () async {
    final entries = await PluginHost.load(
      dataDirectory: Directory.systemTemp,
      registry: PluginUiActionRegistry.instance,
      role: PluginRole.primary,
      platformId: 'windows',
      appVersion: '1.2.0',
    );
    expect(
      entries.where((entry) => entry.manifest.id == 'com.dobuilder.motto'),
      isEmpty,
    );
    expect(
      entries.where((entry) => entry.manifest.id == 'com.dobuilder.motto'),
      isEmpty,
    );
  });

  test('所有插件都已迁为随包分发，未安装时目录为空', () async {
    final entries = await PluginHost.load(
      dataDirectory: Directory.systemTemp,
      registry: PluginUiActionRegistry.instance,
      role: PluginRole.primary,
      platformId: 'windows',
      appVersion: '1.2.0',
    );
    expect(entries, isEmpty);
  });

  test('二维码已迁出内置目录，未安装时不出现在插件目录', () async {
    final entries = await PluginHost.load(
      dataDirectory: Directory.systemTemp,
      registry: PluginUiActionRegistry.instance,
      role: PluginRole.primary,
      platformId: 'windows',
      appVersion: '1.2.0',
    );
    expect(
      entries.where((entry) => entry.manifest.id == 'com.dobuilder.qr_code'),
      isEmpty,
    );
  });

  test('卫星终端与 macOS 同样没有内置插件回退', () async {
    final entries = await PluginHost.load(
      dataDirectory: Directory.systemTemp,
      registry: PluginUiActionRegistry.instance,
      role: PluginRole.satellite,
      platformId: 'macos',
      appVersion: '1.2.0',
    );
    expect(entries, isEmpty);
  });

  test('每个内置插件都有 manifest 包，标题与说明和目录一致', () async {
    final entries = await PluginHost.load(
      dataDirectory: Directory.systemTemp,
      registry: PluginUiActionRegistry.instance,
      role: PluginRole.primary,
      platformId: 'windows',
      appVersion: '1.2.0',
    );
    final byId = <String, PluginHostEntry>{
      for (final entry in entries) entry.manifest.id: entry,
    };
    for (final descriptor in PluginCatalog.all) {
      final id = 'com.dobuilder.${descriptor.id}';
      final entry = byId[id];
      expect(entry, isNotNull, reason: '缺少内置插件包 $id');
      expect(entry!.manifest.name, descriptor.title, reason: id);
      expect(entry.manifest.description, descriptor.description, reason: id);
      if (entry.manifest.isDeclarativeUi) {
        expect(entry.document, isNotNull, reason: '$id 的 ui.json 解析失败');
        expect(
          entry.enabled,
          isTrue,
          reason: '$id 不可用：${entry.disabledReason} ${entry.issues}',
        );
        expect(
          entry.issues.where((issue) => issue.isError),
          isEmpty,
          reason: '$id 的包校验有错误',
        );
      }
    }
  });
}
