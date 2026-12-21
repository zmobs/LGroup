import 'package:flutter/foundation.dart';

import 'dashboard_refresh_result.dart';

/// 大盘面板的数据源契约。
///
/// - 拉取型数据源（[isPull] == true）由任务模块按间隔调度 [refresh]；
/// - 流式数据源（[isPull] == false）由 [start] / [stop] 管理订阅，卡片只监听
///   [listenable] 并读取自己的状态。
///
/// 数据源不持有 Widget，也不自己启动定时器。
abstract class DashboardDataSource {
  /// 全局唯一的数据源 id，例如 `opencode_quota`。
  String get id;

  /// 展示名，用于执行记录。
  String get title;

  /// true 表示拉取型：由任务调度器按大盘设置的间隔调用 [refresh]。
  bool get isPull;

  /// 覆盖大盘全局刷新间隔；null 表示跟随全局设置。
  Duration? get refreshInterval;

  /// 数据变化通知；纯拉取型数据源可以返回一个内部 notifier。
  Listenable get listenable;

  /// 选中/可见时调用；重复调用应当幂等。
  Future<void> start();

  /// 取消选中/不可见时调用；重复调用应当幂等。
  Future<void> stop();

  /// 拉取一次数据；流式数据源返回当前快照的说明即可。
  Future<DashboardRefreshResult> refresh();
}
