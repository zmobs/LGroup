import 'package:flutter/material.dart' show Icons;

import 'package:lgroup_app_kit/core/terminal_platforms.dart';
import 'package:lgroup_app_kit/modules/dashboard/application/dashboard_service.dart';
import 'package:lgroup_app_kit/modules/dashboard/application/workday_calendar_source.dart';
import 'package:lgroup_app_kit/modules/dashboard/domain/dashboard_contribution.dart';
import 'package:lgroup_app_kit/modules/dashboard/domain/dashboard_data_source.dart';
import 'package:lgroup_app_kit/modules/dashboard/domain/dashboard_panel.dart';
import 'package:lgroup_app_kit/modules/dashboard/presentation/dashboard_card_registry.dart';
import 'package:lgroup_app_kit/services/plugins/app_plugin.dart';
import 'package:lgroup_app_kit/services/plugins/opencode_quota_service.dart';
import 'package:lgroup_app_kit/services/plugins/system_info_service.dart';
import 'package:lgroup_app_kit/services/calendar/workday_calendar_service.dart';

import 'builtin_dashboard_cards.dart';
import 'dashboard_contributions.dart';
import 'plugin_registry.dart';

/// 数据大盘内置面板目录与贡献装配。
///
/// 面板元数据由内置贡献和插件贡献共同组成；插件与内置面板的卡片都通过
/// 声明式 `ui.json` 渲染，宿主不再按面板写专用 Widget。装配阶段会校验
/// 重复 id 与缺失数据源。
class DashboardCatalog {
  DashboardCatalog._();

  static const String opencodeQuotaSourceId =
      PluginDashboardContributions.opencodeQuotaSourceId;
  static const String systemInfoPanelId =
      PluginDashboardContributions.systemInfoPanelId;
  static const String mottoPanelId = PluginDashboardContributions.mottoPanelId;

  /// 内置法定工作日观测点：固定第一格，不可删除。
  static const String workdayPanelId = WorkdayCalendarDataSource.pointId;

  /// 「正在播放」面板的稳定 id；历史值带 `music_player.` 前缀，改名会让
  /// 用户已保存的大盘布局丢面板，所以保持原值不变。
  static const String musicNowPlayingId = 'music_player.now_playing';

  /// 内置面板：提醒已拆到独立的「提醒中心」；音乐播放器是主终端内置分区，
  /// 面板也归内置，不再经过插件目录。
  static const List<DashboardPanel> builtinPanels = <DashboardPanel>[
    DashboardPanel(
      id: workdayPanelId,
      title: '法定工作日',
      description:
          '今天是否工作日、数据覆盖范围与下一个放假日；由桌面主终端维护，'
          '数据包未安装时按周一至周五判断。',
      icon: Icons.event_available_rounded,
      group: '内置',
      priority: -100,
      display: DashboardDisplayKind.text,
      metricIds: <String>[
        WorkdayCalendarDataSource.nextWorkdayMetricId,
        WorkdayCalendarDataSource.todayMetricId,
        WorkdayCalendarDataSource.coverageMetricId,
        WorkdayCalendarDataSource.versionMetricId,
        WorkdayCalendarDataSource.nextHolidayMetricId,
      ],
      dataSourceId: workdayPanelId,
    ),
    DashboardPanel(
      id: musicNowPlayingId,
      title: '正在播放',
      description: '当前播放的曲目、进度条与上一首/播放/下一首迷你控制。',
      icon: Icons.music_note_rounded,
      group: '音乐',
      priority: 40,
      display: DashboardDisplayKind.text,
    ),
  ];

  /// 当前终端上生效的插件贡献：分身/不支持的平台不注册主终端面板。
  static final List<DashboardContribution> pluginContributions =
      _collectContributions();

  static List<DashboardContribution> _collectContributions() {
    final result = <DashboardContribution>[];
    final seen = <String>{};
    void add(String id) {
      if (!seen.add(id)) {
        return;
      }
      final contribution = PluginDashboardContributions.byPluginId[id];
      if (contribution != null) {
        result.add(contribution);
      }
    }

    // OpenCode 工具已经作为插件包迁移到市场，面板元数据由包内 manifest 声明，
    // 但额度数据源仍是宿主能力，不再依赖 PluginCatalog / PluginRegistry 里的
    // 描述符是否存在。
    add(OpencodeQuotaService.pluginId);
    add(SystemInfoService.pluginId);
    for (final plugin in PluginRegistry.all) {
      final id = contributionIdFor(plugin);
      if (id != null) {
        add(id);
      }
    }
    return List.unmodifiable(result);
  }

  /// 插件声明的贡献 id；经终端兼容性过滤后返回。
  static String? contributionIdFor(
    AppPlugin plugin, {
    TerminalRole? role,
    String? platformId,
  }) {
    final id = plugin.dashboardContributionId;
    if (id == null) {
      return null;
    }
    final supported = plugin.compatibility.supports(
      role ?? currentTerminalRole(),
      platformId ?? currentTerminalPlatform()?.id,
    );
    return supported ? id : null;
  }

  static final List<DashboardPanel> panels = _buildPanels();

  static final Map<String, DashboardDataSource> dataSources =
      _buildDataSources();

  /// 由组合根在 `runApp` 之前调用：把目录、数据源与内置卡片绑定交给大盘模块。
  ///
  /// 面板元数据来自内置目录与插件 manifest（`dashboard.panels`）；插件卡片
  /// 由 `PluginDashboardBridge` 按包路径注册，这里只注册宿主内置面板的通用
  /// 卡片文档。
  static void install() {
    DashboardService.registerCatalog(panels: panels, dataSources: dataSources);
    DashboardCardRegistry.registerDsl(
      musicNowPlayingId,
      musicDashboardCardBinding(),
    );
  }

  /// 宿主侧的就绪判定，按插件 id（manifest id）登记。
  ///
  /// 面板元数据已经由插件包声明，但「能不能用」依赖宿主能力（例如是否配了
  /// API Key），这类探针只能在宿主实现；装配面板时按 ownerId 挂到面板上。
  static final Map<String, Future<bool> Function()> pluginReadiness =
      <String, Future<bool> Function()>{
        OpencodeQuotaService.marketPluginId: _opencodeQuotaReady,
      };

  static Future<bool> _opencodeQuotaReady() async {
    final service = OpencodeQuotaService.instance;
    await service.loadConfig();
    return service.hasApiKey;
  }

  /// 面板卡片只允许声明式文档或通用模板兜底。
  static List<DashboardPanel> _buildPanels() {
    final result = <DashboardPanel>[];
    final ids = <String>{};
    for (final panel in builtinPanels) {
      _addPanel(result, ids, panel);
    }
    for (final contribution in pluginContributions) {
      for (final panel in contribution.panels) {
        _addPanel(result, ids, panel);
      }
    }
    return List.unmodifiable(result);
  }

  static void _addPanel(
    List<DashboardPanel> result,
    Set<String> ids,
    DashboardPanel panel,
  ) {
    if (!ids.add(panel.id)) {
      throw StateError('数据大盘面板 id 重复：${panel.id}');
    }
    for (final metricId in panel.metricIds) {
      if (!metricId.startsWith('${panel.id}.')) {
        throw StateError(
          '面板 ${panel.id} 的指标 $metricId 不属于该面板（约定前缀为 ${panel.id}.）',
        );
      }
    }
    result.add(panel);
  }

  static Map<String, DashboardDataSource> _buildDataSources() {
    final result = <String, DashboardDataSource>{
      WorkdayCalendarDataSource.pointId: WorkdayCalendarDataSource(
        WorkdayCalendarService.instance,
      ),
    };
    for (final contribution in pluginContributions) {
      for (final source in contribution.dataSources) {
        if (result.containsKey(source.id)) {
          throw StateError('数据大盘数据源 id 重复：${source.id}');
        }
        result[source.id] = source;
      }
    }
    for (final panel in panels) {
      final sourceId = panel.dataSourceId;
      if (sourceId != null && !result.containsKey(sourceId)) {
        throw StateError('面板 ${panel.id} 引用了未注册的数据源 $sourceId');
      }
    }
    return Map.unmodifiable(result);
  }
}
