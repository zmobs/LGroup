import 'dart:io';

import 'package:dobuilder_app_kit/core/terminal_platforms.dart';

import 'package:dobuilder_calendar_core/dobuilder_calendar_core.dart';
import 'package:dobuilder_vision_core/dobuilder_vision_core.dart';

import 'package:dobuilder_app_kit/core/app_logger.dart';
import 'package:dobuilder_app_kit/modules/dashboard/application/dashboard_service.dart';
import 'package:dobuilder_app_kit/modules/dashboard/application/dashboard_source_executor.dart';
import 'package:dobuilder_app_kit/modules/dashboard/application/vision_service.dart';
import 'package:dobuilder_app_kit/modules/dashboard/domain/dashboard_data_source.dart';
import 'package:dobuilder_app_kit/modules/dashboard/domain/dashboard_panel.dart';

import 'dashboard_catalog.dart';

/// 组合根把现有数据大盘目录迁移成千里眼观测点。
///
/// 迁移期：面板仍提供元数据，数据源提供采集；两者被包装成观测点 + 执行器。
/// 新插件应直接声明 `vision.points`，不再走这条路径。
/// 只有桌面主终端执行观测；移动主终端、分身只读。
bool get canExecuteVision {
  if (currentTerminalRole() != TerminalRole.primary) {
    return false;
  }
  return Platform.isWindows || Platform.isMacOS || Platform.isLinux;
}

VisionService buildVisionService({
  required Directory dataDirectory,
  String? producerTerminalId,
  WorkdayCalendar? workdayCalendar,
  bool allowExecution = true,
}) {
  final vision = VisionService(
    cacheDirectory: dataDirectory,
    producerTerminalId: producerTerminalId,
    workdayCalendar: workdayCalendar,
  );
  if (!allowExecution) {
    return vision;
  }
  for (final panel in DashboardService.instance.pagePanels) {
    final sourceId = panel.dataSourceId;
    if (sourceId == null) {
      continue;
    }
    final source = DashboardCatalog.dataSources[sourceId];
    if (source == null || !source.isPull) {
      continue;
    }
    final point = _pointForPanel(panel, source);
    final issues = point.validate();
    if (issues.isNotEmpty) {
      AppLogger.instance.warn(
        'Vision',
        '跳过无法迁移的大盘面板 ${panel.id}：${issues.join('；')}',
      );
      continue;
    }
    vision.registerPoint(
      point,
      DashboardSourceExecutor(source, producerTerminalId: producerTerminalId),
      alwaysOn: point.builtin,
    );
  }
  return vision;
}

ObservationPoint _pointForPanel(
  DashboardPanel panel,
  DashboardDataSource source,
) {
  final interval =
      source.refreshInterval ??
      const Duration(minutes: DashboardService.defaultRefreshMinutes);
  final metrics = <MetricDescriptor>[
    for (final metricId in panel.metricIds) _descriptorFor(panel, metricId),
  ];
  return ObservationPoint(
    id: source.id,
    title: panel.title,
    owner: panel.ownerId,
    description: panel.description,
    iconToken: 'dashboard',
    mode: ObservationMode.pull,
    schedule: RecurrenceSchedule.interval(interval),
    scheduleEditable: const ScheduleEditable.free(),
    action: 'dashboard.refresh',
    stalenessTtl: _stalenessFor(interval),
    cost: ObservationCost.normal,
    execution: ObservationExecution.primary,
    resultScope: ObservationResultScope.account,
    cache: CachePolicy(scope: CacheScope.account, ttl: interval * 3),
    primaryMetricId: metrics.isEmpty ? null : metrics.first.id,
    metrics: metrics,
    priority: panel.priority,
    builtin: panel.ownerId == 'builtin',
    removable: panel.ownerId != 'builtin',
    disableable: panel.ownerId != 'builtin',
  );
}

MetricDescriptor _descriptorFor(DashboardPanel panel, String globalMetricId) {
  final localId = globalMetricId.startsWith('${panel.id}.')
      ? globalMetricId.substring(panel.id.length + 1)
      : globalMetricId.startsWith('${panel.dataSourceId}.')
      ? globalMetricId.substring(panel.dataSourceId!.length + 1)
      : globalMetricId;
  final visual =
      panel.display == DashboardDisplayKind.text ||
          panel.display == DashboardDisplayKind.status
      ? MetricRole.display
      : MetricRole.gauge;
  return MetricDescriptor(
    id: localId,
    label: localId,
    kind: visual == MetricRole.display ? MetricKind.text : MetricKind.number,
    role: visual,
  );
}

Duration _stalenessFor(Duration interval) {
  final triple = interval * 3;
  return triple < const Duration(minutes: 5)
      ? const Duration(minutes: 5)
      : triple;
}
