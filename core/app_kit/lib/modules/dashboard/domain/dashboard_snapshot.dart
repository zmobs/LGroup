import 'dashboard_metric.dart';
import 'dashboard_panel.dart';
import 'dashboard_refresh_result.dart';

/// 大盘在一刻的只读快照。
///
/// 首页顶部与大盘页消费同一份快照，避免各自实例化采集逻辑；任务记录里
/// 的「最近一次采集结果」也从这里读取。
class DashboardSnapshot {
  const DashboardSnapshot({
    required this.panels,
    required this.homePanels,
    this.lastRefresh,
    this.nextRefreshAt,
    this.results = const {},
    this.metrics = const {},
    this.refreshing = false,
  });

  /// 全部可用面板，按 `priority` 稳定排序；页面不截断。
  final List<DashboardPanel> panels;

  /// 首页顶部展示的面板，由 `dashboardHomePanelIds` 独立选择，最多 4 块。
  final List<DashboardPanel> homePanels;

  /// 最近一次刷新完成的时间，未刷新过返回 null。
  final DateTime? lastRefresh;

  /// 下一次拉取型刷新时间；没有注册刷新任务时为 null。
  final DateTime? nextRefreshAt;

  /// 各数据源最近一次刷新结果（数据源 id → 结果）。
  final Map<String, DashboardRefreshResult> results;

  /// 最近一次刷新产出的全部指标（指标 id → 指标）。
  final Map<String, DashboardMetric> metrics;

  /// 是否正在刷新。
  final bool refreshing;

  bool get isEmpty => panels.isEmpty;
}
