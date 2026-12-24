import 'dart:io';

import 'package:lgroup_app_kit/core/terminal_platforms.dart';

import 'package:lgroup_calendar_core/lgroup_calendar_core.dart';
import 'package:lgroup_vision_core/lgroup_vision_core.dart';

import 'package:lgroup_app_kit/core/app_logger.dart';
import 'package:lgroup_app_kit/modules/dashboard/application/dashboard_service.dart';
import 'package:lgroup_app_kit/modules/dashboard/application/dashboard_source_executor.dart';

import 'vision_points_bridge.dart';

import 'package:lgroup_app_kit/modules/dashboard/application/vision_service.dart';
import 'package:lgroup_app_kit/modules/dashboard/domain/dashboard_data_source.dart';
import 'package:lgroup_app_kit/modules/dashboard/domain/dashboard_panel.dart';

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
  // 一个数据源可能被多个面板共用（例如 OpenCode 额度拆成「5 小时额度 / 本周额度 /
  // 本月额度 / 自然日」四块卡片）。观测点是数据源的投影，同一个数据源只能注册
  // 一个观测点，指标取引用它的全部面板的并集；按面板逐个注册会在第二个面板上
  // 触发「观测点 id 重复」，把 runApp 之前的启动流程打断成白屏。
  final panelsBySource = <String, List<DashboardPanel>>{};
  for (final panel in DashboardService.instance.pagePanels) {
    final sourceId = panel.dataSourceId;
    if (sourceId == null) {
      continue;
    }
    panelsBySource.putIfAbsent(sourceId, () => <DashboardPanel>[]).add(panel);
  }
  for (final entry in panelsBySource.entries) {
    final sourceId = entry.key;
    final source = DashboardCatalog.dataSources[sourceId];
    if (source == null || !source.isPull) {
      continue;
    }
    final point = _pointForPanels(sourceId, entry.value, source);
    final issues = point.validate();
    if (issues.isNotEmpty) {
      AppLogger.instance.warn(
        'Vision',
        '跳过无法迁移的大盘面板 $sourceId：${issues.join('；')}',
      );
      continue;
    }
    if (vision.pointFor(point.id) != null) {
      continue;
    }
    vision.registerPoint(
      point,
      DashboardSourceExecutor(source, producerTerminalId: producerTerminalId),
      alwaysOn: point.builtin,
    );
  }
  // 插件 manifest.vision.points 声明的观测点：新插件直接声明观测点，
  // 不再依赖 dashboard.panels 数据源；安装/卸载后由桥接增删。
  PluginVisionPointBridge.install(
    vision: vision,
    dataDirectory: dataDirectory,
    allowExecution: allowExecution,
  );
  return vision;
}

ObservationPoint _pointForPanels(
  String sourceId,
  List<DashboardPanel> panels,
  DashboardDataSource source,
) {
  final panel = panels.first;
  final interval =
      source.refreshInterval ??
      const Duration(minutes: DashboardService.defaultRefreshMinutes);
  final metrics = <MetricDescriptor>[];
  final seenMetricIds = <String>{};
  for (final item in panels) {
    for (final metricId in item.metricIds) {
      final descriptor = _descriptorFor(sourceId, item, metricId);
      if (seenMetricIds.add(descriptor.id)) {
        metrics.add(descriptor);
      }
    }
  }
  return ObservationPoint(
    id: sourceId,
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

MetricDescriptor _descriptorFor(
  String sourceId,
  DashboardPanel panel,
  String globalMetricId,
) {
  // 执行器按观测点 id（即数据源 id）剥掉指标前缀，描述符的局部 id 必须与它
  // 保持一致；面板 id 只在面板与数据源同名（一对一旧面板）时才等价。
  final localId =
      _stripMetricPrefix(globalMetricId, sourceId) ??
      _stripMetricPrefix(globalMetricId, panel.id) ??
      globalMetricId;
  final visual =
      panel.display == DashboardDisplayKind.text ||
          panel.display == DashboardDisplayKind.status
      ? MetricRole.display
      : MetricRole.gauge;
  final meta = _metricMeta[globalMetricId];
  // 迁移期观测点的指标描述符承担原来 DashboardMetric 的静态元数据（展示名、
  // 单位、量程与阈值分档）；执行器只搬运采样值，不带这些字段，缺了就会退回
  // 裸的局部 id（例如卡片上直接显示 `monthly.usedPercent`）。
  return MetricDescriptor(
    id: localId,
    label: meta?.label ?? localId,
    kind:
        meta?.kind ??
        (visual == MetricRole.display ? MetricKind.text : MetricKind.number),
    role: meta?.role ?? visual,
    unit: meta?.unit ?? '',
    min: meta?.min,
    max: meta?.max,
    polarity: meta?.polarity ?? MetricPolarity.neutral,
    bands: meta?.bands ?? const <MetricBand>[],
  );
}

class _MetricMeta {
  const _MetricMeta(
    this.label, {
    this.kind = MetricKind.number,
    this.role = MetricRole.gauge,
    this.unit = '',
    this.min,
    this.max,
    this.polarity = MetricPolarity.neutral,
    this.bands = const <MetricBand>[],
  });

  final String label;
  final MetricKind kind;
  final MetricRole role;
  final String unit;
  final num? min;
  final num? max;
  final MetricPolarity polarity;
  final List<MetricBand> bands;
}

/// 旧 `DashboardDataSource.refresh()` 返回的 DashboardMetric 元数据镜像。
/// 与 `dashboard_contributions.dart` 里的 label / unit / status 阈值保持一致。
const List<MetricBand> _quotaBands = <MetricBand>[
  MetricBand(at: 75, severity: Severity.warning),
  MetricBand(at: 100, severity: Severity.critical),
];

const Map<String, _MetricMeta> _metricMeta = <String, _MetricMeta>{
  // OpenCode 额度（dashboard_contributions.dart 的 _OpencodeQuotaSource）
  'opencode_quota.rolling.usedPercent': _MetricMeta(
    '5 小时额度',
    unit: '%',
    min: 0,
    max: 100,
    polarity: MetricPolarity.higherIsWorse,
    bands: _quotaBands,
  ),
  'opencode_quota.weekly.usedPercent': _MetricMeta(
    '本周额度',
    unit: '%',
    min: 0,
    max: 100,
    polarity: MetricPolarity.higherIsWorse,
    bands: _quotaBands,
  ),
  'opencode_quota.monthly.usedPercent': _MetricMeta(
    '本月额度',
    unit: '%',
    min: 0,
    max: 100,
    polarity: MetricPolarity.higherIsWorse,
    bands: _quotaBands,
  ),
  // 内置法定工作日（workday_calendar_source.dart）
  'builtin.workday.calendar.nextWorkday': _MetricMeta(
    '最近工作日',
    kind: MetricKind.text,
    role: MetricRole.display,
  ),
  'builtin.workday.calendar.today.isWorkday': _MetricMeta(
    '今天',
    kind: MetricKind.text,
    role: MetricRole.display,
  ),
  'builtin.workday.calendar.coverageEnd': _MetricMeta(
    '数据覆盖至',
    kind: MetricKind.text,
    role: MetricRole.display,
  ),
  'builtin.workday.calendar.dataVersion': _MetricMeta(
    '数据版本',
    kind: MetricKind.text,
    role: MetricRole.display,
  ),
  'builtin.workday.calendar.nextHoliday': _MetricMeta(
    '下一个放假日',
    kind: MetricKind.text,
    role: MetricRole.display,
  ),
};

String? _stripMetricPrefix(String metricId, String prefix) {
  final head = '$prefix.';
  return metricId.startsWith(head) ? metricId.substring(head.length) : null;
}

Duration _stalenessFor(Duration interval) {
  final triple = interval * 3;
  return triple < const Duration(minutes: 5)
      ? const Duration(minutes: 5)
      : triple;
}
