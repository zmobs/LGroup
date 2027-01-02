import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:lgroup_calendar_core/lgroup_calendar_core.dart';
import 'package:lgroup_task_core/lgroup_task_core.dart'
    show TaskPriority, TaskQueuePolicy, TaskSpec;
import 'package:lgroup_vision_core/lgroup_vision_core.dart';
import 'package:flutter/foundation.dart';

import '../../../core/app_logger.dart';
import '../../task/models/task_outcome.dart';
import '../../task/runtime/task_context.dart';
import '../../task/runtime/task_manager.dart';
import '../../task/runtime/task_submission.dart';
import '../../task/scheduler/scheduled_job.dart';
import '../../task/scheduler/task_schedule.dart';
import '../../task/scheduler/task_scheduler.dart';
import '../domain/dashboard_metric.dart';
import '../domain/dashboard_refresh_result.dart';

/// 千里眼常驻采集服务。
///
/// 唯一负责调度、采集、缓存与新鲜度；UI、规则与 CLI 只读结果。周期按观测点
/// 自己的 `nextDueAt` 扫描，不再每个面板注册一条刷新任务。
class VisionService extends ChangeNotifier {
  VisionService({
    TaskScheduler? scheduler,
    TaskManager? taskManager,
    this.cacheDirectory,
    DateTime Function()? clock,
    this.tickInterval = const Duration(seconds: 5),
    this.maxConcurrent = 3,
    this.producerTerminalId,
    WorkdayCalendar? workdayCalendar,
  }) : _scheduler = scheduler ?? TaskScheduler.instance,
       _taskManager = taskManager ?? TaskManager.instance,
       _clock = clock ?? DateTime.now,
       _workdayCalendar = workdayCalendar ?? HolidayDataSet.weekdayFallback();

  static const String jobId = 'vision:service';
  static const String owner = 'vision';
  static const String taskSourceId = 'vision';
  static const String taskSourceLabel = '千里眼';

  final TaskScheduler _scheduler;
  final TaskManager _taskManager;
  Directory? cacheDirectory;
  final DateTime Function() _clock;
  final Duration tickInterval;
  final int maxConcurrent;
  final String? producerTerminalId;
  WorkdayCalendar _workdayCalendar;

  final Map<String, _RegisteredPoint> _points = <String, _RegisteredPoint>{};
  final Map<String, Set<String>> _metricIndex = <String, Set<String>>{};
  final Set<String> _visiblePoints = <String>{};
  final Set<String> _ruleMetricIds = <String>{};
  final Set<String> _dependencyPoints = <String>{};
  final Map<String, Map<String, Object?> Function()> _dataProviders =
      <String, Map<String, Object?> Function()>{};
  final Set<String> _inFlight = <String>{};

  bool _started = false;
  bool _checking = false;

  List<ObservationPoint> get points {
    final list =
        <ObservationPoint>[for (final entry in _points.values) entry.point]
          ..sort((a, b) {
            final byPriority = a.priority.compareTo(b.priority);
            return byPriority != 0 ? byPriority : a.id.compareTo(b.id);
          });
    return List<ObservationPoint>.unmodifiable(list);
  }

  Map<String, ObservationSnapshot> get snapshots =>
      Map.unmodifiable(<String, ObservationSnapshot>{
        for (final entry in _points.entries)
          if (entry.value.snapshot != null) entry.key: entry.value.snapshot!,
      });

  ObservationSnapshot? snapshotFor(String pointId) =>
      _points[pointId]?.snapshot;

  ObservationPoint? pointFor(String pointId) => _points[pointId]?.point;

  DateTime? nextDueAtFor(String pointId) => _points[pointId]?.nextDueAt;

  /// 注册观测点的结构化附加数据导出器（指标之外的原始数据，例如工作日
  /// 数据包的 holidays/workdays）；插件通过 `plugin.vision.get` 读取时一并返回。
  void registerPointData(
    String pointId,
    Map<String, Object?> Function() provider,
  ) {
    _dataProviders[pointId] = provider;
  }

  /// 插件 `vision.dependsOn` 声明的依赖点集合：依赖方存在就保持这些点有需求。
  void setDependencyPoints(Iterable<String> pointIds) {
    final next = <String>{for (final id in pointIds) id};
    if (_setEquals(_dependencyPoints, next)) {
      return;
    }
    _dependencyPoints
      ..clear()
      ..addAll(next);
    final now = _clock();
    for (final entry in _points.values) {
      if (entry.nextDueAt == null && _hasDemand(entry)) {
        _scheduleNext(entry, now, initial: true);
      }
    }
    unawaited(runDue());
  }

  /// 给插件脚本的只读观测点查询结果；插件按声明依赖调用。
  ///
  /// [refresh] 为 true 时先触发一次采集（仍受并发与超时保护），再返回最新结果。
  /// 观测点不存在或尚无结果时返回 null，调用方据此给出「依赖未就绪」。
  Future<Map<String, Object?>?> snapshotPayload(
    String pointId, {
    bool refresh = false,
  }) async {
    if (refresh && _points.containsKey(pointId)) {
      await refreshPoint(pointId);
    }
    final entry = _points[pointId];
    final snapshot = entry?.snapshot;
    if (entry == null || snapshot == null) {
      return null;
    }
    final now = _clock();
    final stale = snapshot.isStaleAt(now, entry.point.stalenessTtl);
    final descriptors = <String, MetricDescriptor>{
      for (final metric in entry.point.metrics) metric.id: metric,
    };
    final metrics = <String, Object?>{
      for (final item in snapshot.metrics.entries)
        item.key: <String, Object?>{
          'value': item.value.value,
          'display': item.value.display,
          if (descriptors[item.key] != null) ...<String, Object?>{
            'label': descriptors[item.key]!.label,
            'kind': descriptors[item.key]!.kind.wire,
            'unit': descriptors[item.key]!.unit,
          },
          ...item.value.toJson(),
        },
    };
    final data = _dataProviders[pointId]?.call();
    return <String, Object?>{
      'pointId': pointId,
      'title': entry.point.title,
      'observedAt': snapshot.observedAt.toIso8601String(),
      'freshness': stale ? Freshness.stale.wire : snapshot.freshness.wire,
      'stale': stale,
      'error': snapshot.error,
      'metrics': metrics,
      'data': ?data,
    };
  }

  /// 所有观测点里最近的一次到点时间。
  DateTime? get nextDueAt {
    DateTime? earliest;
    for (final entry in _points.values) {
      final due = entry.nextDueAt;
      if (due == null) {
        continue;
      }
      if (earliest == null || due.isBefore(earliest)) {
        earliest = due;
      }
    }
    return earliest;
  }

  bool get isStarted => _started;

  /// 最近一次采集时间，没有结果时为 null。
  DateTime? get lastRefresh {
    DateTime? latest;
    for (final entry in _points.values) {
      final observedAt = entry.snapshot?.observedAt;
      if (observedAt == null) {
        continue;
      }
      if (latest == null || observedAt.isAfter(latest)) {
        latest = observedAt;
      }
    }
    return latest;
  }

  Future<void> updateDirectory(Directory directory) async {
    cacheDirectory = directory;
    _cachedSnapshots.clear();
    for (final entry in _points.values) {
      entry.snapshot = null;
      entry.nextDueAt = null;
    }
    await _loadCache();
    final now = _clock();
    for (final entry in _points.values) {
      _applyCachedSnapshot(entry);
      _scheduleNext(entry, now, initial: true);
    }
    notifyListeners();
    unawaited(runDue());
  }

  /// 日历数据更新后重新计算下一次触发，并立即补跑已到点的规则。
  void notifyCalendarUpdated(WorkdayCalendar calendar) {
    _workdayCalendar = calendar;
    final now = _clock();
    for (final entry in _points.values) {
      if (entry.point.schedule.kind != ScheduleKind.calendar) {
        continue;
      }
      entry.nextDueAt = entry.point.schedule.nextOccurrence(
        now,
        workdays: _workdayCalendar,
      );
    }
    notifyListeners();
    unawaited(runDue());
  }

  void registerPoint(
    ObservationPoint point,
    ObservationExecutor executor, {
    bool alwaysOn = false,
  }) {
    final issues = point.validate();
    if (issues.isNotEmpty) {
      throw ArgumentError('观测点 ${point.id} 不合法：${issues.join('；')}');
    }
    if (_points.containsKey(point.id)) {
      throw StateError('观测点 id 重复：${point.id}');
    }
    final registered = _RegisteredPoint(
      point: point,
      executor: executor,
      alwaysOn: alwaysOn,
    );
    _points[point.id] = registered;
    for (final globalId in point.globalMetricIds) {
      _metricIndex.putIfAbsent(globalId, () => <String>{}).add(point.id);
    }
    if (_started) {
      _applyCachedSnapshot(registered);
      _scheduleNext(registered, _clock(), initial: true);
      unawaited(runDue());
    }
    notifyListeners();
  }

  void unregisterPoint(String pointId) {
    final removed = _points.remove(pointId);
    if (removed == null) {
      return;
    }
    for (final globalId in removed.point.globalMetricIds) {
      final owners = _metricIndex[globalId];
      owners?.remove(pointId);
      if (owners != null && owners.isEmpty) {
        _metricIndex.remove(globalId);
      }
    }
    // 无论是否 start 过都调一次 stop：执行器可能在 fetch/lazy 路径上持有了
    // 资源（例如插件观测点的 QuickJS 引擎），stop 是幂等的，注销时必须兜住。
    unawaited(
      removed.executor.stop(removed.point).catchError((Object error) {
        AppLogger.instance.warn('Vision', '停止观测点 $pointId 失败', error: error);
      }),
    );
    notifyListeners();
  }

  /// 页面可见的观测点；页面切走、最小化都不影响规则需求的点。
  void setVisiblePoints(Iterable<String> pointIds) {
    final next = <String>{for (final id in pointIds) id};
    if (_setEquals(_visiblePoints, next)) {
      return;
    }
    _visiblePoints
      ..clear()
      ..addAll(next);
    final now = _clock();
    for (final entry in _points.values) {
      if (entry.nextDueAt == null && _hasDemand(entry)) {
        _scheduleNext(entry, now, initial: true);
      }
    }
    unawaited(runDue());
  }

  /// 条件提醒引用的指标；只要规则启用，对应观测点就保持采集。
  void setRuleMetricIds(Iterable<String> metricIds) {
    final next = <String>{for (final id in metricIds) id};
    if (_setEquals(_ruleMetricIds, next)) {
      return;
    }
    _ruleMetricIds
      ..clear()
      ..addAll(next);
    final now = _clock();
    for (final entry in _points.values) {
      if (entry.nextDueAt == null && _hasDemand(entry)) {
        _scheduleNext(entry, now, initial: true);
      }
    }
    unawaited(runDue());
  }

  Future<void> start() async {
    if (_started) {
      return;
    }
    _started = true;
    await _loadCache();
    for (final entry in _points.values) {
      _applyCachedSnapshot(entry);
      _scheduleNext(entry, _clock(), initial: true);
    }
    _scheduler.register(
      ScheduledJob(
        id: jobId,
        owner: owner,
        label: '千里眼采集',
        schedule: TaskSchedule.interval(tickInterval),
        source: null,
        // 每 5 秒一次的扫描不写任务中心；异常按状态边沿另记。
        record: false,
        concurrent: true,
        // 扫描本身是轻量定时器，避开观测任务占用的 default 通道。
        lane: 'process',
        priority: TaskPriority.high,
        onRun: () async {
          await runDue();
          return const TaskOutcome.succeeded(detail: '千里眼扫描完成');
        },
      ),
    );
    _scheduler.start();
    notifyListeners();
    await runDue();
  }

  Future<void> stop() async {
    if (!_started) {
      return;
    }
    _started = false;
    _scheduler.unregister(jobId);
    for (final entry in _points.values) {
      if (!entry.started) {
        continue;
      }
      entry.started = false;
      try {
        await entry.executor.stop(entry.point);
      } catch (error) {
        AppLogger.instance.warn(
          'Vision',
          '停止观测点 ${entry.point.id} 失败',
          error: error,
        );
      }
    }
    notifyListeners();
  }

  Future<void> runDue({DateTime? at}) async {
    if (!_started || _checking) {
      return;
    }
    _checking = true;
    try {
      final now = at ?? _clock();
      final due = <_RegisteredPoint>[
        for (final entry in _points.values)
          if (entry.nextDueAt != null &&
              !entry.nextDueAt!.isAfter(now) &&
              _hasDemand(entry) &&
              !_inFlight.contains(entry.point.id))
            entry,
      ]..sort((a, b) => a.nextDueAt!.compareTo(b.nextDueAt!));
      for (final entry in due) {
        if (_inFlight.length >= maxConcurrent) {
          break;
        }
        unawaited(refreshPoint(entry.point.id));
      }
    } finally {
      _checking = false;
    }
  }

  /// 手动刷新或规则首次启用时强制采集一次。
  ///
  /// 采集本身交给任务模块统一托管（优先级、通道限流、超时与去重），
  /// 千里眼只负责结果落快照、失败退避与缓存。
  Future<void> refreshPoint(String pointId) async {
    final entry = _points[pointId];
    if (entry == null || !_inFlight.add(pointId)) {
      return;
    }
    final point = entry.point;
    entry.lastStartedAt = _clock();
    ObservationSnapshot? fetched;
    Object? failure;
    StackTrace? failureStack;
    try {
      final handle = await _taskManager.submit(
        TaskSubmission(
          spec: TaskSpec(
            label: point.title,
            sourceId: taskSourceId,
            sourceLabel: taskSourceLabel,
            definitionId: 'vision:${point.id}',
            detail: point.description,
            priority: _priorityOf(point.cost),
            lane: 'default',
            timeout: point.timeout,
            cancelable: false,
            queuePolicy: TaskQueuePolicy.skipIfRunning,
            // 周期观测不写任务台账，避免高频采集刷屏。
            record: false,
          ),
          work: (TaskExecutionContext context) async {
            try {
              if (!entry.started) {
                await entry.executor.start(point);
                entry.started = true;
              }
              final snapshot = await entry.executor
                  .fetch(point)
                  .timeout(point.timeout);
              if (snapshot.pointId != point.id) {
                throw StateError('观测点 ${point.id} 返回了 ${snapshot.pointId} 的结果');
              }
              fetched = snapshot;
              return const TaskOutcome.succeeded();
            } catch (error, stackTrace) {
              failure = error;
              failureStack = stackTrace;
              return TaskOutcome.failed(detail: '$error');
            }
          },
        ),
      );
      final outcome = await handle.done;
      if (outcome.isSkipped) {
        return;
      }
      if (outcome.isSucceeded && fetched != null) {
        entry.snapshot = fetched;
        entry.failures = 0;
        _scheduleNext(entry, _clock(), initial: false, success: true);
        await _writeCache(entry);
        return;
      }
      await _recordFailure(
        entry,
        failure ?? StateError(outcome.detail),
        failureStack,
      );
    } catch (error, stackTrace) {
      await _recordFailure(entry, error, stackTrace);
    } finally {
      _inFlight.remove(pointId);
      notifyListeners();
    }
  }

  Future<void> _recordFailure(
    _RegisteredPoint entry,
    Object error,
    StackTrace? stackTrace,
  ) async {
    entry.failures += 1;
    AppLogger.instance.warn(
      'Vision',
      '观测点 ${entry.point.id} 采集失败',
      error: error,
      stackTrace: stackTrace,
    );
    final previous = entry.snapshot;
    entry.snapshot = ObservationSnapshot(
      pointId: entry.point.id,
      observedAt: previous?.observedAt ?? _clock(),
      metrics: previous?.metrics ?? const <String, MetricSample>{},
      freshness: Freshness.error,
      error: '$error',
      producerTerminalId: producerTerminalId,
      checksum: previous?.checksum,
    );
    _scheduleNext(entry, _clock(), initial: false, success: false);
    await _writeCache(entry);
  }

  static TaskPriority _priorityOf(ObservationCost cost) {
    return switch (cost) {
      ObservationCost.high => TaskPriority.high,
      ObservationCost.normal => TaskPriority.normal,
      ObservationCost.low => TaskPriority.low,
    };
  }

  Future<void> refreshAll({bool onlyVisible = false}) async {
    final targets = <_RegisteredPoint>[
      for (final entry in _points.values)
        if (!onlyVisible || _hasDemand(entry)) entry,
    ];
    for (var index = 0; index < targets.length; index += maxConcurrent) {
      final end = (index + maxConcurrent).clamp(0, targets.length);
      await Future.wait(<Future<void>>[
        for (final entry in targets.sublist(index, end))
          refreshPoint(entry.point.id),
      ]);
    }
  }

  /// 测试与切换目录时等待在途采集结束。
  Future<void> waitForIdle() async {
    while (_inFlight.isNotEmpty) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
  }

  bool isStale(String pointId, {DateTime? at}) {
    final entry = _points[pointId];
    final snapshot = entry?.snapshot;
    if (entry == null || snapshot == null) {
      return true;
    }
    return snapshot.isStaleAt(at ?? _clock(), entry.point.stalenessTtl);
  }

  /// 转换给现有数据大盘/规则引擎的指标形状。
  Map<String, DashboardMetric> get dashboardMetrics {
    final result = <String, DashboardMetric>{};
    for (final entry in _points.values) {
      final snapshot = entry.snapshot;
      if (snapshot == null) {
        continue;
      }
      final descriptors = <String, MetricDescriptor>{
        for (final metric in entry.point.metrics) metric.id: metric,
      };
      for (final sample in snapshot.metrics.entries) {
        final descriptor = descriptors[sample.key];
        final globalId = entry.point.globalMetricId(sample.key);
        final severity = descriptor?.severityOf(sample.value) ?? Severity.ok;
        final freshness = snapshot.isStaleAt(_clock(), entry.point.stalenessTtl)
            ? Freshness.stale
            : snapshot.freshness;
        result[globalId] = DashboardMetric(
          id: globalId,
          label: descriptor?.label ?? sample.key.split('.').last,
          value: sample.value.number,
          unit: descriptor?.unit ?? '',
          ratio: descriptor?.ratioOf(sample.value),
          text:
              sample.value.text ??
              (sample.value.number == null
                  ? (descriptor?.labelOf(sample.value) ?? sample.value.display)
                  : ''),
          status: _statusOf(freshness, severity),
          updatedAt: snapshot.observedAt,
        );
      }
    }
    return Map<String, DashboardMetric>.unmodifiable(result);
  }

  Map<String, DashboardRefreshResult> get dashboardResults {
    final result = <String, DashboardRefreshResult>{};
    for (final entry in _points.values) {
      final snapshot = entry.snapshot;
      if (snapshot == null) {
        continue;
      }
      final stale = snapshot.isStaleAt(_clock(), entry.point.stalenessTtl);
      result[entry.point.id] = DashboardRefreshResult(
        ok: snapshot.freshness == Freshness.fresh && !stale,
        message: stale
            ? '观察中断'
            : snapshot.error ??
                  (snapshot.freshness == Freshness.fresh ? '已刷新' : '暂无数据'),
        duration: Duration.zero,
        metrics: <String, DashboardMetric>{
          for (final metric in dashboardMetrics.entries)
            if (metric.key.startsWith('${entry.point.id}.'))
              metric.key: metric.value,
        },
      );
    }
    return Map<String, DashboardRefreshResult>.unmodifiable(result);
  }

  bool _hasDemand(_RegisteredPoint entry) {
    if (entry.alwaysOn || entry.point.builtin) {
      return true;
    }
    if (_visiblePoints.contains(entry.point.id)) {
      return true;
    }
    if (_dependencyPoints.contains(entry.point.id)) {
      return true;
    }
    for (final metricId in _ruleMetricIds) {
      if (metricId.startsWith('${entry.point.id}.')) {
        return true;
      }
      if (_metricIndex[metricId]?.contains(entry.point.id) ?? false) {
        return true;
      }
    }
    return false;
  }

  void _scheduleNext(
    _RegisteredPoint entry,
    DateTime now, {
    required bool initial,
    bool? success,
  }) {
    final schedule = entry.point.schedule;
    if (schedule.kind == ScheduleKind.manual) {
      entry.nextDueAt = null;
      return;
    }
    if (schedule.kind == ScheduleKind.interval) {
      final base = entry.point.schedule.interval!;
      final exponent = entry.failures > 5 ? 5 : entry.failures;
      final factor = entry.failures > 0 ? 1 << exponent : 1;
      var delay = base * factor;
      if (delay > const Duration(hours: 1)) {
        delay = const Duration(hours: 1);
      }
      if (initial && entry.snapshot == null) {
        entry.nextDueAt = now;
      } else if (initial) {
        final fromCache = entry.snapshot!.observedAt.add(base);
        entry.nextDueAt = fromCache.isAfter(now) ? fromCache : now;
      } else {
        entry.nextDueAt = now.add(delay);
      }
      return;
    }
    entry.nextDueAt = schedule.nextOccurrence(now, workdays: _workdayCalendar);
  }

  void _applyCachedSnapshot(_RegisteredPoint entry) {
    final cached = _cachedSnapshots[entry.point.id];
    if (cached != null && entry.snapshot == null) {
      entry.snapshot = cached;
    }
  }

  final Map<String, ObservationSnapshot> _cachedSnapshots =
      <String, ObservationSnapshot>{};

  Future<void> _loadCache() async {
    final directory = cacheDirectory;
    if (directory == null) {
      return;
    }
    final cacheRoot = Directory(_cachePath(directory));
    if (!await cacheRoot.exists()) {
      return;
    }
    await for (final entity in cacheRoot.list()) {
      if (entity is! File || !entity.path.endsWith('.json')) {
        continue;
      }
      try {
        final decoded = jsonDecode(await entity.readAsString());
        if (decoded is! Map) {
          continue;
        }
        final snapshot = ObservationSnapshot.fromJson(decoded['snapshot']);
        if (snapshot != null) {
          _cachedSnapshots[snapshot.pointId] = snapshot;
        }
      } catch (error) {
        AppLogger.instance.warn(
          'Vision',
          '读取观测缓存失败：${entity.path}',
          error: error,
        );
      }
    }
  }

  Future<void> _writeCache(_RegisteredPoint entry) async {
    final directory = cacheDirectory;
    final snapshot = entry.snapshot;
    if (directory == null || snapshot == null) {
      return;
    }
    try {
      final cacheRoot = Directory(_cachePath(directory));
      await cacheRoot.create(recursive: true);
      final file = File('${cacheRoot.path}/${_safeName(entry.point.id)}.json');
      final temp = File('${file.path}.tmp');
      await temp.writeAsString(
        jsonEncode(<String, Object?>{
          'savedAt': _clock().toIso8601String(),
          'snapshot': snapshot.toJson(),
        }),
        flush: true,
      );
      if (await file.exists()) {
        await file.delete();
      }
      await temp.rename(file.path);
    } catch (error) {
      AppLogger.instance.warn(
        'Vision',
        '写入观测缓存失败：${entry.point.id}',
        error: error,
      );
    }
  }

  static String _cachePath(Directory directory) =>
      '${directory.path}${Platform.pathSeparator}vision${Platform.pathSeparator}cache';

  static String _safeName(String value) =>
      value.replaceAll(RegExp(r'[^a-zA-Z0-9._-]'), '_');

  static bool _setEquals(Set<String> a, Set<String> b) =>
      a.length == b.length && a.containsAll(b);

  static DashboardMetricStatus _statusOf(
    Freshness freshness,
    Severity severity,
  ) {
    if (freshness == Freshness.error) {
      return DashboardMetricStatus.error;
    }
    if (freshness == Freshness.unsupported || freshness == Freshness.stale) {
      return DashboardMetricStatus.unavailable;
    }
    if (severity == Severity.critical) {
      return DashboardMetricStatus.error;
    }
    if (severity == Severity.warning) {
      return DashboardMetricStatus.warning;
    }
    return DashboardMetricStatus.normal;
  }

  @override
  void dispose() {
    unawaited(stop());
    super.dispose();
  }
}

class _RegisteredPoint {
  _RegisteredPoint({
    required this.point,
    required this.executor,
    required this.alwaysOn,
  });

  final ObservationPoint point;
  final ObservationExecutor executor;
  final bool alwaysOn;
  ObservationSnapshot? snapshot;
  DateTime? lastStartedAt;
  DateTime? nextDueAt;
  int failures = 0;
  bool started = false;
}
