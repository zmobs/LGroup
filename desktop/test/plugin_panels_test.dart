import 'dart:convert';
import 'dart:io';

import 'package:lgroup_plugin_core/plugin_core.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/plugin_source.dart';

/// 守官方插件包（`../lg-plugin`）的面板声明：面板指向的卡片/配置界面必须
/// 真实存在，指标/数据源/tick 的引用关系在加载前就能判断对错。
void main() {
  if (!pluginSourceAvailable) {
    test('缺少 ../../lg-plugin', () {}, skip: 'lg-plugin 未检出，跳过官方插件包用例');
    return;
  }

  test('官方插件包声明的面板文件都存在且引用合法', () {
    final directories = pluginSourceDirectories();
    expect(directories, isNotEmpty, reason: '$pluginSourceRoot 下没有插件目录');

    final panelIds = <String>{};
    for (final directory in directories) {
      final path = directory.path;
      final manifestFile = File('$path/manifest.json');
      final parsed = parsePluginManifest(
        jsonDecode(manifestFile.readAsStringSync()),
      );
      expect(
        parsed.issues.where((issue) => issue.isError),
        isEmpty,
        reason: '$path/manifest.json 校验失败',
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
            File('$path/$cardPath').existsSync(),
            isTrue,
            reason: '$path 缺少卡片 $cardPath',
          );
        }
        final settingsPath = panel.settingsPath;
        if (settingsPath != null) {
          expect(
            File('$path/$settingsPath').existsSync(),
            isTrue,
            reason: '$path 缺少配置界面 $settingsPath',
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
    for (final directory in pluginSourceDirectories()) {
      final manifest = parsePluginManifest(
        jsonDecode(File('${directory.path}/manifest.json').readAsStringSync()),
      ).value;
      for (final panel
          in manifest?.dashboardPanels ?? const <PluginDashboardPanel>[]) {
        declared[panel.id] = panel;
      }
    }

    expect(declared['motto']?.cardPath, 'card.json');
    expect(declared['motto']?.settingsPath, 'ui.json');
    expect(declared['motto']?.tick?.action, 'motto.status');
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
