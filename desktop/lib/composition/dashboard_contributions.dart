import 'package:lgroup_plugin_core/plugin_core.dart';
import 'package:flutter/foundation.dart' show Listenable;

import 'package:lgroup_app_kit/models/opencode_quota.dart';
import 'package:lgroup_app_kit/modules/dashboard/domain/dashboard_contribution.dart';
import 'package:lgroup_app_kit/modules/dashboard/domain/dashboard_data_source.dart';
import 'package:lgroup_app_kit/modules/dashboard/domain/dashboard_metric.dart';
import 'package:lgroup_app_kit/modules/dashboard/domain/dashboard_refresh_result.dart';
import 'package:lgroup_app_kit/services/plugins/motto_service.dart';
import 'package:lgroup_app_kit/services/plugins/opencode_quota_service.dart';
import 'package:lgroup_app_kit/services/plugins/system_info_service.dart';

/// 插件向「数据大盘」贡献的面板与数据源。
///
/// 这里只放元数据与数据采集，卡片由面板自己的声明式文档或通用模板渲染。
class PluginDashboardContributions {
  PluginDashboardContributions._();

  static const String opencodeQuotaSourceId = OpencodeQuotaService.pluginId;
  static const String systemInfoPanelId = SystemInfoService.pluginId;
  static const String mottoPanelId = MottoService.pluginId;

  /// 旧版市场包只在 manifest 里写 `dashboard.contributionId`，没有
  /// `dashboard.panels`；给线上仍存在的旧包补回面板声明，等市场重新发布
  /// 带 `dashboard.panels` 的版本后即可删除。
  static const Map<String, List<PluginDashboardPanel>>
  legacyPanelsByContributionId = <String, List<PluginDashboardPanel>>{
    'motto': <PluginDashboardPanel>[
      PluginDashboardPanel(
        id: 'motto',
        title: '座右铭',
        description: '展示自己写下的话，多条时按间隔自动滚动切换，点击卡片即可修改。',
        icon: 'quote',
        priority: 30,
        display: PluginDashboardDisplay.text,
        settingsPath: 'ui.json',
      ),
    ],
  };

  static final Map<String, DashboardContribution> byPluginId = {
    // OpenCode 工具与系统信息自带 `dashboard.panels` 声明，宿主只保留它们的
    // 数据源；面板元数据、分值与配置入口全部来自插件包的 manifest。
    // OpenCode 工具迁移后不再有 PluginCatalog 描述符，由 DashboardCatalog
    // 显式收集这份宿主数据源。
    OpenCodeQuotaContribution.pluginId: const DashboardContribution(
      pluginId: OpenCodeQuotaContribution.pluginId,
      dataSources: [OpenCodeQuotaContribution.source],
    ),
    SystemInfoContribution.pluginId: const DashboardContribution(
      pluginId: SystemInfoContribution.pluginId,
      dataSources: [SystemInfoContribution.source],
    ),
  };
}

class OpenCodeQuotaContribution {
  OpenCodeQuotaContribution._();

  static const String pluginId = OpencodeQuotaService.pluginId;
  static const source = _OpencodeQuotaSource();
}

class SystemInfoContribution {
  SystemInfoContribution._();

  static const String pluginId = SystemInfoService.pluginId;
  static const source = _SystemInfoSource();
}

class _OpencodeQuotaSource implements DashboardDataSource {
  const _OpencodeQuotaSource();

  @override
  String get id => PluginDashboardContributions.opencodeQuotaSourceId;

  @override
  String get title => 'OpenCode 额度';

  @override
  bool get isPull => true;

  @override
  Duration? get refreshInterval => null;

  @override
  Listenable get listenable => OpencodeQuotaService.instance;

  @override
  Future<void> start() => OpencodeQuotaService.instance.loadConfig();

  @override
  Future<void> stop() async {}

  @override
  Future<DashboardRefreshResult> refresh() async {
    final result = await OpencodeQuotaService.instance.refresh();
    final quota = OpencodeQuotaService.instance.quota;
    if (quota == null) {
      return result;
    }
    final now = DateTime.now();
    final rolling = _metric(
      '$id.rolling.usedPercent',
      '5 小时额度',
      quota.rolling,
      now,
    );
    final weekly = _metric('$id.weekly.usedPercent', '本周额度', quota.weekly, now);
    final monthly = _metric(
      '$id.monthly.usedPercent',
      '本月额度',
      quota.monthly,
      now,
    );
    return DashboardRefreshResult(
      ok: result.ok,
      message: result.message,
      duration: result.duration,
      metrics: {rolling.id: rolling, weekly.id: weekly, monthly.id: monthly},
    );
  }

  static DashboardMetric _metric(
    String id,
    String label,
    QuotaWindow window,
    DateTime now,
  ) {
    return DashboardMetric(
      id: id,
      label: label,
      value: window.percent,
      unit: '%',
      ratio: window.percent / 100,
      status: window.isExhausted
          ? DashboardMetricStatus.error
          : window.isWarning
          ? DashboardMetricStatus.warning
          : DashboardMetricStatus.normal,
      expiresAt: window.resetsAt,
      updatedAt: now,
    );
  }
}

class _SystemInfoSource implements DashboardDataSource {
  const _SystemInfoSource();

  @override
  String get id => PluginDashboardContributions.systemInfoPanelId;

  @override
  String get title => '系统信息';

  @override
  bool get isPull => false;

  @override
  Duration? get refreshInterval => null;

  @override
  Listenable get listenable => SystemInfoService.instance;

  @override
  Future<void> start() async {
    await SystemInfoService.instance.load();
    await SystemInfoService.instance.start();
  }

  @override
  Future<void> stop() async {
    SystemInfoService.instance.stop();
  }

  @override
  Future<DashboardRefreshResult> refresh() async {
    final sample = SystemInfoService.instance.sample;
    if (sample == null) {
      return DashboardRefreshResult.success(message: '等待系统信息采样');
    }
    final now = DateTime.now();
    final metrics = <String, DashboardMetric>{};
    if (sample.cpuAvailable) {
      final metric = DashboardMetric(
        id: '$id.cpu',
        label: 'CPU',
        value: sample.cpuPercent,
        unit: '%',
        ratio: (sample.cpuPercent / 100).clamp(0, 1).toDouble(),
        status: _usageStatus(sample.cpuPercent),
        updatedAt: now,
      );
      metrics[metric.id] = metric;
    }
    if (sample.gpuAvailable) {
      final metric = DashboardMetric(
        id: '$id.gpu',
        label: 'GPU',
        value: sample.gpuPercent,
        unit: '%',
        ratio: (sample.gpuPercent / 100).clamp(0, 1).toDouble(),
        status: _usageStatus(sample.gpuPercent),
        updatedAt: now,
      );
      metrics[metric.id] = metric;
    }
    if (sample.memoryAvailable) {
      final metric = DashboardMetric(
        id: '$id.memory',
        label: '内存',
        value: sample.memoryPercent,
        unit: '%',
        ratio: (sample.memoryPercent / 100).clamp(0, 1).toDouble(),
        status: _usageStatus(sample.memoryPercent),
        updatedAt: now,
      );
      metrics[metric.id] = metric;
    }
    return DashboardRefreshResult.success(
      message: '系统信息采样已更新',
      metrics: metrics,
    );
  }

  static DashboardMetricStatus _usageStatus(double percent) {
    if (percent >= 85) {
      return DashboardMetricStatus.error;
    }
    if (percent >= 65) {
      return DashboardMetricStatus.warning;
    }
    return DashboardMetricStatus.normal;
  }
}
