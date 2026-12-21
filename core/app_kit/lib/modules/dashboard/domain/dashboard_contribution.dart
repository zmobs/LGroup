import 'dashboard_data_source.dart';
import 'dashboard_panel.dart';

/// 一个插件（或内置能力）向数据大盘贡献的面板与数据源。
///
/// 贡献只包含数据与元数据，**不包含 Widget**。卡片由数据大盘统一渲染；
/// 插件只能通过 [DashboardPanel.style] 影响颜色、图标与格式。
class DashboardContribution {
  const DashboardContribution({
    required this.pluginId,
    this.schemaVersion = 1,
    this.panels = const <DashboardPanel>[],
    this.dataSources = const <DashboardDataSource>[],
  });

  final String pluginId;
  final int schemaVersion;
  final List<DashboardPanel> panels;
  final List<DashboardDataSource> dataSources;
}
