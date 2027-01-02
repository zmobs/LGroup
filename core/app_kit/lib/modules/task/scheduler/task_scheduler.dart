import 'dart:async';

import 'package:flutter/foundation.dart';

import 'package:lgroup_task_core/lgroup_task_core.dart';

import '../../../core/app_logger.dart';
import '../../../core/metrics/metric_registry.dart';
import '../../../models/task_record.dart';
import '../runtime/task_manager.dart';
import '../runtime/task_submission.dart';
import 'scheduled_job.dart';
import 'task_schedule.dart';

/// 通用任务调度器。
///
/// 只持有内存中的待触发任务，到点分发并写执行记录；业务定义仍由各模块
/// 自己持久化，应用启动后再重新注册。高频连续数据流不进入这里。
///
/// 前置条件：[ScheduledJob.precondition] 引用 [MetricRegistry] 里的布尔指标；
/// 到点不满足且 [ScheduledJob.deferWhenUnmet] 为真时进入内存延迟队列，指标
/// 满足后由 [_flushDeferred] 补跑一次；超过截止时刻按过期跳过。延迟队列不
/// 落盘，跨重启需要业务方保持「未执行就不标记时点已处理」。
class TaskScheduler extends ChangeNotifier {
  TaskScheduler({
    TaskManager? taskCenter,
    TaskManager? taskManager,
    DateTime Function()? clock,
    MetricRegistry? metrics,
    this.tickInterval = const Duration(seconds: 1),
  }) : _taskCenter = taskManager ?? taskCenter ?? TaskManager.instance,
       _clock = clock ?? DateTime.now,
       _metrics = metrics ?? MetricRegistry.instance {
    _metrics.addListener(_handleMetricChange);
  }

  static final TaskScheduler instance = TaskScheduler();

  final TaskManager _taskCenter;
  final DateTime Function() _clock;
  final MetricRegistry _metrics;
  final Duration tickInterval;

  final Map<String, ScheduledJob> _jobs = <String, ScheduledJob>{};
  final Map<String, DateTime> _nextRunAt = <String, DateTime>{};
  final Set<String> _running = <String>{};
  final Map<String, _DeferredEntry> _deferred = <String, _DeferredEntry>{};
  Timer? _timer;
  bool _paused = false;
  bool _checking = false;
  bool _flushingDeferred = false;
  bool _disposed = false;

  List<ScheduledJob> get jobs => List.unmodifiable(_jobs.values);

  bool get isRunning => _timer != null;

  bool get paused => _paused;

  bool get isChecking => _checking;

  DateTime? nextRunAtOf(String id) => _nextRunAt[id];

  /// 当前处于延迟等待中的任务 id（只读调试/测试用）。
  Set<String> get deferredJobIds => Set<String>.unmodifiable(_deferred.keys);

  bool isDeferred(String id) => _deferred.containsKey(id);

  DateTime? nextDueAt() {
    DateTime? earliest;
    for (final value in _nextRunAt.values) {
      if (earliest == null || value.isBefore(earliest)) {
        earliest = value;
      }
    }
    return earliest;
  }

  bool isJobRunning(String id) => _running.contains(id);

  /// 启动周期轮询；重复调用无副作用。
  void start() {
    if (_disposed || _timer != null) {
      return;
    }
    _paused = false;
    _timer = Timer.periodic(tickInterval, (_) => unawaited(checkDue()));
  }

  /// 停止周期轮询，但保留已注册任务。
  void stop() {
    _timer?.cancel();
    _timer = null;
  }

  /// 暂停分发；手动 [checkDue] 也返回 0，恢复后继续。
  void pause() {
    _paused = true;
    stop();
  }

  void resume() {
    _paused = false;
    start();
  }

  /// 注册或覆盖一条任务，返回下次触发时间。
  ///
  /// 同一 id 的周期任务在间隔未变时保留原来的下次触发时间，避免设置页
  /// 每次刷新都把等待时间重新推后。
  DateTime register(ScheduledJob job) {
    if (job.id.isEmpty) {
      throw ArgumentError.value(job.id, 'id', '任务 id 不能为空');
    }
    final now = _clock();
    final existing = _jobs[job.id];
    final schedule = job.schedule;
    final DateTime next;
    switch (schedule.kind) {
      case TaskScheduleKind.oneShot:
        next = schedule.runAt!;
        break;
      case TaskScheduleKind.interval:
        final interval = schedule.interval!;
        if (interval <= Duration.zero) {
          throw ArgumentError.value(interval, 'interval', '间隔必须大于 0');
        }
        final previous = existing?.schedule;
        final sameInterval =
            previous != null &&
            previous.kind == TaskScheduleKind.interval &&
            previous.interval == interval;
        next = sameInterval
            ? (_nextRunAt[job.id] ?? now.add(interval))
            : now.add(interval);
        break;
    }
    _jobs[job.id] = job;
    _nextRunAt[job.id] = next;
    final deferred = _deferred[job.id];
    if (deferred != null) {
      // 重新注册同一延迟任务时保留原截止时刻，仅更新执行体。
      _deferred[job.id] = _DeferredEntry(
        job: job,
        dueAt: deferred.dueAt,
        deadline: job.deferDeadline ?? deferred.deadline,
      );
    }
    _notify();
    return next;
  }

  bool unregister(String id) {
    final removed = _jobs.remove(id) != null;
    _nextRunAt.remove(id);
    _running.remove(id);
    _deferred.remove(id);
    if (removed) {
      _notify();
    }
    return removed;
  }

  /// 取消某个模块注册的全部任务，例如数据目录切换或模块停用。
  void unregisterOwner(String owner) {
    final ids = <String>{
      for (final entry in _jobs.entries)
        if (entry.value.owner == owner) entry.key,
      for (final entry in _deferred.entries)
        if (entry.value.job.owner == owner) entry.key,
    };
    if (ids.isEmpty) {
      return;
    }
    for (final id in ids) {
      _jobs.remove(id);
      _nextRunAt.remove(id);
      _running.remove(id);
      _deferred.remove(id);
    }
    _notify();
  }

  /// 检查到点任务并逐个执行，返回本次分发数（含跳过/延迟）。
  Future<int> checkDue({DateTime? at}) async {
    if (_disposed || _paused || _checking) {
      return 0;
    }
    _checking = true;
    final now = at ?? _clock();
    var count = 0;
    try {
      await _flushDeferred(now);
      final due = [
        for (final entry in _nextRunAt.entries)
          if (_jobs.containsKey(entry.key) &&
              !_deferred.containsKey(entry.key) &&
              !entry.value.isAfter(now))
            entry.key,
      ]..sort((a, b) => _nextRunAt[a]!.compareTo(_nextRunAt[b]!));

      for (final id in due) {
        final job = _jobs[id];
        final dueAt = _nextRunAt[id];
        if (job == null || dueAt == null || dueAt.isAfter(now)) {
          continue;
        }
        if (_running.contains(id)) {
          _advance(job, now);
          _recordSkipped(job, '上一次执行尚未结束');
        } else if (job.precondition != null &&
            !job.precondition!.isSatisfied(_metrics)) {
          await _handleUnmetPrecondition(job, dueAt, now);
        } else {
          _advance(job, now);
          if (job.concurrent) {
            // 长任务不阻塞同轮其它任务；执行记录/异常仍由 _execute 收口。
            unawaited(_execute(job));
          } else {
            await _execute(job);
          }
        }
        count++;
      }
    } finally {
      _checking = false;
    }
    if (count > 0) {
      _notify();
    }
    return count;
  }

  /// 立即执行一条任务；一次性任务执行后移除。
  ///
  /// 显式手动执行不检查前置条件（作为用户主动绕过），并清掉该任务的延迟等待。
  /// 任务不存在时返回 null。上一次还没结束时返回 skipped 并写记录。
  Future<TaskOutcome?> runNow(String id) async {
    final job = _jobs[id];
    if (job == null) {
      return null;
    }
    _deferred.remove(id);
    _advance(job, _clock());
    if (_running.contains(id)) {
      const outcome = TaskOutcome.skipped(detail: '上一次执行尚未结束');
      _recordSkipped(job, outcome.detail);
      return outcome;
    }
    return _execute(job);
  }

  Future<void> _handleUnmetPrecondition(
    ScheduledJob job,
    DateTime dueAt,
    DateTime now,
  ) async {
    final precondition = job.precondition!;
    if (!job.deferWhenUnmet) {
      _advance(job, now);
      _recordSkipped(job, '前置条件未满足：${precondition.describe()}');
      return;
    }
    final deadline = job.deferDeadline ?? dueAt.add(const Duration(hours: 24));
    if (!now.isBefore(deadline)) {
      _advance(job, now);
      _recordSkipped(job, '前置条件未满足，已过期');
      await job.onDeferredExpired?.call();
      return;
    }
    if (job.schedule.kind == TaskScheduleKind.oneShot) {
      _nextRunAt[job.id] = deadline;
    } else {
      _advance(job, now);
    }
    _deferred[job.id] = _DeferredEntry(
      job: job,
      dueAt: dueAt,
      deadline: deadline,
    );
    _notify();
  }

  void _handleMetricChange() {
    if (_disposed || _paused) {
      return;
    }
    unawaited(_flushDeferred(_clock()));
  }

  Future<void> _flushDeferred(DateTime now) async {
    if (_disposed || _paused || _flushingDeferred || _deferred.isEmpty) {
      return;
    }
    _flushingDeferred = true;
    try {
      final ids = _deferred.keys.toList();
      for (final id in ids) {
        if (_disposed) {
          return;
        }
        final entry = _deferred[id];
        if (entry == null) {
          continue;
        }
        if (!now.isBefore(entry.deadline)) {
          _deferred.remove(id);
          final job = entry.job;
          _removeOneShot(job.id, job.schedule);
          _recordSkipped(job, '前置条件未满足，已过期');
          await job.onDeferredExpired?.call();
          _notify();
          continue;
        }
        final precondition = entry.job.precondition;
        if (precondition == null || !precondition.isSatisfied(_metrics)) {
          continue;
        }
        if (_running.contains(id)) {
          continue;
        }
        _deferred.remove(id);
        final job = entry.job;
        _removeOneShot(job.id, job.schedule);
        if (job.concurrent) {
          unawaited(_execute(job));
        } else {
          await _execute(job);
        }
      }
    } finally {
      _flushingDeferred = false;
    }
  }

  void _removeOneShot(String id, TaskSchedule schedule) {
    if (schedule.kind == TaskScheduleKind.oneShot) {
      _jobs.remove(id);
      _nextRunAt.remove(id);
    }
  }

  void _advance(ScheduledJob job, DateTime from) {
    if (job.schedule.kind == TaskScheduleKind.oneShot) {
      _jobs.remove(job.id);
      _nextRunAt.remove(job.id);
      return;
    }
    _nextRunAt[job.id] = from.add(job.schedule.interval!);
    _notify();
  }

  Future<TaskOutcome> _execute(ScheduledJob job) async {
    _running.add(job.id);
    final source = job.source ?? TaskRecordSource(job.owner, job.owner);
    final submission = TaskSubmission(
      spec: TaskSpec(
        label: job.label,
        sourceId: source.id,
        sourceLabel: source.label,
        definitionId: job.id,
        detail: '',
        priority: job.priority,
        lane: job.lane,
        timeout: job.timeout,
        cancelable: false,
        queuePolicy: TaskQueuePolicy.skipIfRunning,
        record: job.record,
      ),
      work: (context) => job.onRun(),
    );
    TaskOutcome outcome;
    try {
      final handle = await _taskCenter.submit(submission);
      outcome = await handle.done;
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'TaskScheduler',
        '任务 ${job.id} 执行失败',
        error: error,
        stackTrace: stackTrace,
      );
      outcome = TaskOutcome.failed(detail: '$error');
      if (job.record) {
        _taskCenter.recordFinished(
          source: source,
          label: job.label,
          status: TaskStatus.failed,
          detail: outcome.detail,
        );
      }
    } finally {
      _running.remove(job.id);
      _notify();
    }
    return outcome;
  }

  void _recordSkipped(ScheduledJob job, String detail) {
    if (!job.record) {
      return;
    }
    _taskCenter.recordFinished(
      source: job.source ?? TaskRecordSource(job.owner, job.owner),
      label: job.label,
      status: TaskStatus.skipped,
      detail: detail,
    );
  }

  void _notify() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _metrics.removeListener(_handleMetricChange);
    stop();
    _jobs.clear();
    _nextRunAt.clear();
    _running.clear();
    _deferred.clear();
    super.dispose();
  }
}

class _DeferredEntry {
  const _DeferredEntry({
    required this.job,
    required this.dueAt,
    required this.deadline,
  });

  final ScheduledJob job;
  final DateTime dueAt;
  final DateTime deadline;
}
