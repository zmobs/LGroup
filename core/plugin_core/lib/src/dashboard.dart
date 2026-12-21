/// 插件在「数据大盘」里声明的面板。
///
/// 面板由宿主统一装配：插件只声明元数据、卡片/配置界面路径与可选的定时
/// 动作，布局、外壳、栅格与刷新生命周期仍由数据大盘控制。纯 Dart，不含
/// Flutter 类型。
library;

/// 数据大盘卡片可调用的宿主动作。
///
/// 这些动作由 `DashboardCardDispatcher` 补齐，不属于插件自身能力，所以卡片
/// `ui.json` 引用它们时不需要写进 manifest.uses。其余动作仍必须声明。
const String dashboardRefreshActionId = 'dashboard.refresh';
const String dashboardOpenSettingsActionId = 'dashboard.open_settings';
const Set<String> kDashboardHostActions = <String>{
  dashboardRefreshActionId,
  dashboardOpenSettingsActionId,
};

/// 面板的展示方式；与数据大盘的 `DashboardDisplayKind` 一一对应。
///
/// 面板有 `card` 声明时优先用声明式卡片；没有卡片时宿主按这些模板兜底。
enum PluginDashboardDisplay {
  number('number'),
  progress('progress'),
  status('status'),
  text('text'),

  /// 卡片界面由包内 `ui.json`（`card`）提供。
  dsl('dsl');

  const PluginDashboardDisplay(this.wire);

  final String wire;

  static PluginDashboardDisplay? tryParse(String value) {
    for (final item in values) {
      if (item.wire == value) {
        return item;
      }
    }
    return null;
  }
}

/// 面板的定时刷新声明。
///
/// 宿主按 [intervalSeconds] 调用 [action]，把返回的 `state` 浅合并进卡片
/// 状态。脚本没有自己的定时器，所有实时刷新都走这条宿主 tick。
final class PluginDashboardTick {
  const PluginDashboardTick({
    required this.action,
    this.intervalSeconds = defaultIntervalSeconds,
  });

  static const int minIntervalSeconds = 1;
  static const int maxIntervalSeconds = 3600;
  static const int defaultIntervalSeconds = 30;

  final String action;
  final int intervalSeconds;

  Map<String, Object?> toJson() => <String, Object?>{
    'action': action,
    'intervalSeconds': intervalSeconds,
  };
}

/// 一块可安装插件声明的面板。
final class PluginDashboardPanel {
  const PluginDashboardPanel({
    required this.id,
    required this.title,
    this.description = '',
    this.icon = 'dashboard',
    this.group = '',
    this.priority = 100,
    this.display = PluginDashboardDisplay.text,
    this.cardPath,
    this.settingsPath,
    this.metricIds = const <String>[],
    this.dataSource,
    this.tick,
  });

  /// 全局唯一的面板 id，会写进用户的顶部槽位配置。
  final String id;

  final String title;
  final String description;

  /// 图标 token（如 `schedule` / `memory`），由宿主映射到具体图标。
  final String icon;

  final String group;
  final int priority;
  final PluginDashboardDisplay display;

  /// 包内卡片 `ui.json` 相对路径；`display=dsl` 时必填。
  final String? cardPath;

  /// 包内配置界面 `ui.json` 相对路径；为空时管理弹窗不显示齿轮。
  final String? settingsPath;

  /// 面板可展示、可用于条件规则的指标 id。
  final List<String> metricIds;

  /// 采集本面板指标的数据源 id；为空表示纯展示面板。
  ///
  /// 数据源由宿主注册（`DashboardCatalog.dataSources`），插件只声明引用；
  /// 宿主装配时会校验收据源确实存在，不存在就退化成纯展示面板。
  final String? dataSource;

  /// 可选的定时动作声明。
  final PluginDashboardTick? tick;

  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'title': title,
    if (description.isNotEmpty) 'description': description,
    if (icon.isNotEmpty) 'icon': icon,
    if (group.isNotEmpty) 'group': group,
    'priority': priority,
    'display': display.wire,
    if (cardPath != null) 'card': cardPath,
    if (settingsPath != null) 'settings': settingsPath,
    if (metricIds.isNotEmpty) 'metrics': metricIds,
    if (dataSource != null) 'dataSource': dataSource,
    if (tick != null) 'tick': tick!.toJson(),
  };
}
