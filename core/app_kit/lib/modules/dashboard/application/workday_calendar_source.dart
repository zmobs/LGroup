import 'package:flutter/foundation.dart';

import '../../../services/calendar/workday_calendar_service.dart';
import '../domain/dashboard_data_source.dart';
import '../domain/dashboard_metric.dart';
import '../domain/dashboard_refresh_result.dart';

/// 内置「法定工作日」观测点的数据源。
///
/// 数据本体由 [WorkdayCalendarService] 维护；这里只是把它投影成千里眼结果集。
/// 周期为一周，首次启动立即读本机数据包。
class WorkdayCalendarDataSource implements DashboardDataSource {
  WorkdayCalendarDataSource(this.service);

  static const String pointId = WorkdayCalendarService.sourceId;
  static const String todayMetricId = '$pointId.today.isWorkday';
  static const String coverageMetricId = '$pointId.coverageEnd';
  static const String versionMetricId = '$pointId.dataVersion';
  static const String nextHolidayMetricId = '$pointId.nextHoliday';

  final WorkdayCalendarService service;

  @override
  String get id => pointId;

  @override
  String get title => '法定工作日';

  @override
  bool get isPull => true;

  @override
  Duration? get refreshInterval => const Duration(days: 7);

  @override
  Listenable get listenable => service;

  @override
  Future<void> start() async {
    if (!service.loaded) {
      await service.reload();
    }
  }

  @override
  Future<void> stop() async {}

  @override
  Future<DashboardRefreshResult> refresh() async {
    await service.reload();
    final now = DateTime.now();
    final workday = service.isWorkday(now);
    return DashboardRefreshResult.success(
      message: workday ? '今天是工作日' : '今天是休息日',
      metrics: <String, DashboardMetric>{
        todayMetricId: DashboardMetric(
          id: todayMetricId,
          label: '今天',
          value: workday ? 1 : 0,
          text: workday ? '工作日' : '休息日',
          status: DashboardMetricStatus.normal,
          updatedAt: now,
        ),
        coverageMetricId: DashboardMetric(
          id: coverageMetricId,
          label: '数据覆盖至',
          text: service.coverageEnd,
          status: DashboardMetricStatus.normal,
          updatedAt: now,
        ),
        versionMetricId: DashboardMetric(
          id: versionMetricId,
          label: '数据版本',
          text: service.version,
          status: service.usingFallback
              ? DashboardMetricStatus.warning
              : DashboardMetricStatus.normal,
          updatedAt: now,
        ),
        nextHolidayMetricId: DashboardMetric(
          id: nextHolidayMetricId,
          label: '下一个放假日',
          text: service.nextHoliday ?? '暂无数据',
          status: DashboardMetricStatus.normal,
          updatedAt: now,
        ),
      },
    );
  }
}
