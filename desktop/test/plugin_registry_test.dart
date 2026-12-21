import 'dart:convert';
import 'dart:io';

import 'package:do_builder/composition/plugin_registry.dart';
import 'package:dobuilder_app_kit/services/plugins/plugin_actions.dart';
import 'package:dobuilder_app_kit/services/plugins/plugin_descriptor.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('应用元信息与纯诊断界面不再以插件卡片出现', () {
    for (final id in <String>['file_viewer', 'about', 'llm_trace', 'more']) {
      expect(PluginRegistry.byId(id), isNull, reason: '插件页不应再有：$id');
    }
  });

  test('音乐播放器与运行日志已移出插件体系', () {
    // 音乐是主终端内置分区 + 内置大盘面板；运行日志是宿主只读能力 logs.tail。
    for (final id in <String>['music_player', 'logs']) {
      expect(PluginRegistry.byId(id), isNull, reason: '插件页不应再有：$id');
      expect(PluginCatalog.byId(id), isNull, reason: '插件目录不应再有：$id');
    }
  });

  test('插件目录 id 唯一，UI 绑定都能在目录里找到', () {
    final ids = [for (final plugin in PluginCatalog.all) plugin.id];
    expect(ids.toSet(), hasLength(ids.length));
    for (final plugin in PluginRegistry.all) {
      expect(
        PluginCatalog.byId(plugin.id),
        isNotNull,
        reason: '界面绑定了目录里不存在的插件：${plugin.id}',
      );
    }
  });

  test('内置目录、资产索引与注册表一一对应', () {
    final decoded =
        jsonDecode(File('assets/plugins/index.json').readAsStringSync()) as Map;
    final indexed = (decoded['plugins'] as List).cast<String>().toSet();
    final catalog = <String>{
      for (final plugin in PluginCatalog.all) 'com.dobuilder.${plugin.id}',
    };
    final registry = <String>{
      for (final plugin in PluginRegistry.all) 'com.dobuilder.${plugin.id}',
    };

    expect(catalog, hasLength(PluginCatalog.all.length), reason: '目录里有重复插件');
    expect(registry, hasLength(PluginRegistry.all.length), reason: '注册表里有重复插件');
    expect(
      indexed,
      catalog,
      reason: 'assets/plugins/index.json 与 PluginCatalog 不一致',
    );
    expect(registry, catalog, reason: 'PluginRegistry.all 与 PluginCatalog 不一致');
    expect(catalog, isNot(contains('com.dobuilder.system_info')));
    expect(catalog, isNot(contains('com.dobuilder.network')));
    expect(catalog, isNot(contains('com.dobuilder.music_player')));
    expect(catalog, isNot(contains('com.dobuilder.logs')));
  });

  test('动作注册表从目录与宿主声明生成，声明与执行体一一对应', () {
    final registry = PluginActionRegistry();
    final declared = <String>[
      for (final plugin in PluginCatalog.all)
        for (final action in plugin.actions) action.qualifiedId(plugin.id),
      for (final host in PluginCatalog.hostActions) host.qualifiedId,
    ];
    final knownPlugins = <String>{
      for (final plugin in PluginCatalog.all) plugin.id,
      for (final host in PluginCatalog.hostActions) host.pluginId,
    };
    expect(declared, isNotEmpty);
    expect(
      registry.actions.map((action) => action.id).toSet(),
      declared.toSet(),
    );
    expect(
      registry.actions.map((action) => action.id),
      contains('network.public_ip'),
    );
    expect(PluginCatalog.byId('network'), isNull);
    for (final action in registry.actions) {
      expect(
        knownPlugins,
        contains(action.pluginId),
        reason: '动作 ${action.id} 指向不存在的插件',
      );
    }
  });

  test('所有插件已迁出内置目录，插件页只读合并目录', () {
    expect(PluginCatalog.all, isEmpty);
    expect(PluginRegistry.all, isEmpty);
    for (final id in <String>[
      'startup',
      'cleaner',
      'hosts',
      'sqlite_editor',
      'keyboard_music',
    ]) {
      expect(PluginRegistry.byId(id), isNull, reason: '已迁出插件不应回落：$id');
      expect(PluginCatalog.byId(id), isNull, reason: '已迁出插件不应回落：$id');
    }
  });
}
