import 'dart:convert';
import 'dart:io';

import 'package:dobuilder_plugin_core/plugin_core.dart';
import 'package:flutter_test/flutter_test.dart';

/// 守内置插件包（`assets/plugins`）的面板声明：面板指向的卡片/配置界面必须
/// 真实存在，指标/数据源/tick 的引用关系在加载前就能判断对错。
void main() {
  final indexFile = File('assets/plugins/index.json');

  test('内置插件包声明的面板文件都存在且引用合法', () {
    expect(indexFile.existsSync(), isTrue);
    final index = jsonDecode(indexFile.readAsStringSync()) as Map;
    final plugins = (index['plugins'] as List).cast<String>();
    // 官方插件已改为市场分发，内置包列表可以为空；有包时继续校验面板引用。
    if (plugins.isEmpty) {
      return;
    }

    final panelIds = <String>{};
    for (final id in plugins) {
      final directory = 'assets/plugins/$id';
      final manifestFile = File('$directory/manifest.json');
      if (!manifestFile.existsSync()) {
        continue;
      }
      final parsed = parsePluginManifest(
        jsonDecode(manifestFile.readAsStringSync()),
      );
      expect(
        parsed.issues.where((issue) => issue.isError),
        isEmpty,
        reason: '$directory/manifest.json 校验失败',
      );
      final manifest = parsed.value!;
      for (final panel in manifest.dashboardPanels) {
        expect(
          panelIds.add(panel.id),
          isTrue,
          reason: '插件包之间面板 id 重复：${panel.id}',
        );
        final cardPath = panel.cardPath;
        if (cardPath != null) {
          expect(
            File('$directory/$cardPath').existsSync(),
            isTrue,
            reason: '$directory 缺少卡片 $cardPath',
          );
        }
        final settingsPath = panel.settingsPath;
        if (settingsPath != null) {
          expect(
            File('$directory/$settingsPath').existsSync(),
            isTrue,
            reason: '$directory 缺少配置界面 $settingsPath',
          );
        }
        final tick = panel.tick;
        if (tick != null) {
          expect(
            <String>{...manifest.uses, ...manifest.scriptActions},
            contains(tick.action),
            reason: '面板 ${panel.id} 的 tick 动作必须已声明',
          );
        }
      }
    }
  });

  test('系统信息与额度面板保留原有的面板与指标 id', () {
    // 面板 id 会写进用户顶部槽位配置，迁移到 manifest 时不能改名。
    final declared = <String, PluginDashboardPanel>{};
    final indexes = <({String root, String key})>[
      (root: 'assets/plugins', key: 'assets/plugins/index.json'),
      (root: 'plugins/official', key: 'plugins/official/index.json'),
    ];
    for (final source in indexes) {
      final file = File(source.key);
      if (!file.existsSync()) {
        continue;
      }
      final index = jsonDecode(file.readAsStringSync());
      if (index is! Map) {
        continue;
      }
      for (final raw in index['plugins'] as List? ?? const <Object?>[]) {
        final id = raw is String
            ? raw
            : raw is Map && raw['path'] is String
            ? raw['path'] as String
            : null;
        if (id == null) {
          continue;
        }
        final manifestFile = File('${source.root}/$id/manifest.json');
        if (!manifestFile.existsSync()) {
          continue;
        }
        final manifest = parsePluginManifest(
          jsonDecode(manifestFile.readAsStringSync()),
        ).value;
        for (final panel
            in manifest?.dashboardPanels ?? const <PluginDashboardPanel>[]) {
          declared[panel.id] = panel;
        }
      }
    }

    expect(declared['motto'], isNull, reason: '座右铭已改为市场分发');
    expect(declared['system_info']?.dataSource, 'system_info');
    expect(declared['system_info']?.cardPath, 'card.json');
    expect(declared['system_info']?.metricIds, <String>[
      'system_info.cpu',
      'system_info.gpu',
      'system_info.memory',
    ]);
    expect(declared['opencode_quota.rolling']?.dataSource, 'opencode_quota');
    expect(declared['opencode_quota.rolling']?.cardPath, 'card_window.json');
    expect(declared['opencode_quota.weekly']?.cardPath, 'card_window.json');
    expect(declared['opencode_quota.monthly']?.cardPath, 'card_window.json');
    expect(declared['opencode_quota']?.cardPath, 'card_summary.json');
    expect(declared['opencode_quota']?.metricIds, hasLength(3));
  });
}
