import 'package:flutter/widgets.dart' show IconData;

import 'dashboard_style.dart';

/// 面板的默认展示类型。
///
/// 卡片优先由面板绑定的 `ui.json`（DSL）渲染；没有卡片时按这些通用模板兜底。
enum DashboardDisplayKind { number, progress, status, text }

/// 一块可以加入大盘的信息面板定义，**不含 Widget**。
///
/// 面板只描述「这一块展示什么、数据从哪来」；卡片由 `ui.json` 或数据大盘的
/// 通用模板统一渲染，数据采集由 [dataSourceId] 对应的
/// `DashboardDataSource` 负责。宿主不再为单个面板写专用卡片。
class DashboardPanel {
  const DashboardPanel({
    required this.id,
    required this.title,
    this.description = '',
    required this.icon,
    this.group = '',
    this.ownerId = 'builtin',
    this.priority = 100,
    this.display = DashboardDisplayKind.text,
    this.style = const DashboardStyle(),
    this.metricIds = const <String>[],
    this.dataSourceId,
    this.refreshInterval,
    this.isReady,
  });

  /// 全局唯一的面板 id，保存到配置里。
  final String id;

  final String title;
  final String description;
  final IconData icon;

  /// 管理面板里的分组标题；同一来源的多块面板归到一组。
  final String group;

  /// 贡献者：`builtin` 或插件 id。
  final String ownerId;

  /// 页面默认排序，数值越小越靠前；同值按 id 稳定排序。
  final int priority;

  /// 统一卡片渲染方式；DSL 卡片优先，缺失时按此模板兜底。
  final DashboardDisplayKind display;

  /// 插件可声明的样式参数；布局与外壳仍由数据大盘决定。
  final DashboardStyle style;

  /// 本面板可展示、可用于条件规则的指标 id。
  final List<String> metricIds;

  /// 采集这份数据的 `DashboardDataSource.id`；纯展示面板为 null。
  final String? dataSourceId;

  /// 覆盖大盘全局刷新间隔；null 表示跟随全局设置。
  final Duration? refreshInterval;

  /// 是否可以选择该面板，例如 Key 未配置时返回 false。
  final Future<bool> Function()? isReady;
}
