import 'package:lgroup/composition/builtin_dashboard_cards.dart';
import 'package:lgroup/composition/dashboard_catalog.dart';
import 'package:lgroup/composition/dashboard_contributions.dart';
import 'package:lgroup_platform_core/platform_core.dart';
import 'package:lgroup_app_kit/services/plugins/app_plugin.dart';
import 'package:lgroup_app_kit/services/plugins/plugin_descriptor.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/plugin_panel_fixtures.dart';
import 'support/plugin_source.dart';

void main() {
  if (!pluginSourceAvailable) {
    test('缺少 ../../lg-plugin', () {}, skip: 'lg-plugin 未检出，跳过官方插件包用例');
    return;
  }
  test('贡献 id 受终端兼容性过滤', () {
    final primaryOnly = AppPlugin(
      descriptor: const PluginDescriptor(
        id: 'plugin',
        title: '插件',
        description: '测试',
        dashboardContributionId: 'plugin',
        compatibility: TerminalCompatibility(
          roles: <TerminalRole>{TerminalRole.primary},
        ),
      ),
      icon: Icons.extension_outlined,
    );
    expect(
      DashboardCatalog.contributionIdFor(
        primaryOnly,
        role: TerminalRole.primary,
        platformId: 'windows',
      ),
      'plugin',
    );
    expect(
      DashboardCatalog.contributionIdFor(
        primaryOnly,
        role: TerminalRole.satellite,
        platformId: 'macos',
      ),
      isNull,
    );
  });

  test('装配后的面板 id、指标 id 与数据源引用合法', () {
    // 内置目录只保留音乐正在播放；其余面板由插件包的 `dashboard.panels`
    // 声明，归 PluginDashboardBridge 在启动时装配。
    final ids = <String>{};
    for (final panel in DashboardCatalog.panels) {
      expect(ids.add(panel.id), isTrue, reason: '面板 id 不能重复：${panel.id}');
      for (final metricId in panel.metricIds) {
        expect(
          metricId.startsWith('${panel.id}.'),
          isTrue,
          reason: '$metricId 不属于 ${panel.id}',
        );
      }
      final sourceId = panel.dataSourceId;
      if (sourceId != null) {
        expect(
          DashboardCatalog.dataSources.containsKey(sourceId),
          isTrue,
          reason: '面板 ${panel.id} 的数据源 $sourceId 未注册',
        );
      }
    }

    final declared = builtinDeclaredPanels();
    expect(declared, isNotEmpty);
    final pluginPointIds = builtinDeclaredVisionPointIds();
    for (final panel in declared) {
      expect(ids.add(panel.id), isTrue, reason: '插件声明与内置面板 id 重复：${panel.id}');
      for (final metricId in panel.metricIds) {
        expect(
          metricId.startsWith('${panel.id}.'),
          isTrue,
          reason: '$metricId 不属于 ${panel.id}',
        );
      }
      final sourceId = panel.dataSource;
      if (sourceId != null) {
        expect(
          DashboardCatalog.dataSources.containsKey(sourceId) ||
              pluginPointIds.contains(sourceId),
          isTrue,
          reason: '面板 ${panel.id} 引用了未注册的数据源 $sourceId',
        );
      }
    }
  });

  test('内置面板清空，工作日与音乐面板均由插件 manifest 声明', () {
    final ids = DashboardCatalog.panels
        .map((panel) => panel.id)
        .toList(growable: false);
    expect(ids, isNot(contains(DashboardCatalog.workdayPanelId)));
    expect(ids, isNot(contains('music_player.now_playing')));

    final panel = builtinDeclaredPanel('com.dobuilder.workday_cn.workday');
    expect(panel, isNotNull, reason: '工作日面板应由插件 manifest 声明');
    expect(panel!.dataSource, 'com.dobuilder.workday_cn.workday');
    expect(panel.metricIds.first, 'com.dobuilder.workday_cn.workday.nextWorkday');
  });

  test('旧版座右铭面板由通用兜底卡片承接', () {
    final motto =
        PluginDashboardContributions.legacyPanelsByContributionId['motto'];
    expect(motto, isNotNull, reason: '旧版市场包的座右铭面板需要宿主兜底');
    expect(motto!.single.id, DashboardCatalog.mottoPanelId);
    expect(motto.single.settingsPath, 'ui.json');
    expect(builtinFallbackCard(DashboardCatalog.mottoPanelId), isNotNull);
    expect(
      builtinFallbackTick(DashboardCatalog.mottoPanelId)?.action,
      'motto.status',
    );
    expect(
      builtinFallbackDispatcherWrapper(DashboardCatalog.mottoPanelId),
      isNotNull,
    );
  });

  test('系统信息面板在 manifest 中声明卡片，不再靠宿主专用卡', () {
    final panel = builtinDeclaredPanel(DashboardCatalog.systemInfoPanelId);
    expect(panel, isNotNull, reason: '面板应由 lg-plugin manifest 声明');
    expect(panel!.dataSource, DashboardCatalog.systemInfoPanelId);
    expect(panel.cardPath, 'card.json');
    expect(panel.settingsPath, 'ui.json');
  });
}
