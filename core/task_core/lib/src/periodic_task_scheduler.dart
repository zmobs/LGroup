import 'dart:async';

/// 一条注册到通用周期调度器的系统级周期任务。
///
/// 与用户自定义的 [AutomationTask] 区分：周期任务只活在当前进程内存里，
/// 不写盘、不进任务中心；业务模块在启动时注册、退出时注销。
class PeriodicTask {
  const PeriodicTask({
    required this.id,
    required this.owner,
    required this.label,
    required this.interval,
    required this.onRun,
    this.timeout = const Duration(minutes: 2),
    this.runOnStart = false,
    this.concurrent = false,
  });

  /// 全局唯一且稳定的任务 id；重复注册会覆盖同 id 任务。
  final String id;

  /// 归属模块，用于诊断与按模块批量注销。
  final String owner;
  final String label;

  /// 触发间隔，必须大于 0。
  final Duration interval;

  /// 单次执行体；异常与超时由调度器收口，不会打断其它任务。
  final Future<void> Function() onRun;

  /// 单次执行上限，超时按失败上报。
  final Duration timeout;

  /// 首次注册后是否立即触发一次（而不是等一个间隔）。
  final bool runOnStart;

  /// 是否与同轮其它任务并行执行；长任务（如网络同步）设为 true，
  /// 避免阻塞后续到点任务。默认串行执行。
  final bool concurrent;
}

/// 宿主进程内的通用周期性任务注册与调度器。
///
/// 统一负责定时扫描、到点分发、防重入、超时与异常收口；不依赖 Flutter，
/// 供无头 worker 与其它纯 Dart 宿主共用。主终端的 Flutter 宿主使用
/// `TaskScheduler`（同一套注册/调度语义，另带任务中心执行记录）。
class PeriodicTaskScheduler {
  PeriodicTaskScheduler({
    DateTime Function()? clock,
    this.tickInterval = const Duration(seconds: 1),
    this.onError,
  }) : _clock = clock ?? DateTime.now;

  final DateTime Function() _clock;
  final Duration tickInterval;

  /// 执行失败 / 超时的日志出口；不传时静默吞掉，不影响调度循环。
  final void Function(String message, {Object? error, StackTrace? stackTrace})?
  onError;

  final Map<String, PeriodicTask> _tasks = <String, PeriodicTask>{};
  final Map<String, DateTime> _nextRunAt = <String, DateTime>{};
  final Set<String> _running = <String>{};
  Timer? _timer;
  bool _paused = false;
  bool _checking = false;
  bool _disposed = false;

  List<PeriodicTask> get tasks =>
      List<PeriodicTask>.unmodifiable(_tasks.values);

  bool get isRunning => _timer != null;

  bool get paused => _paused;

  DateTime? nextRunAtOf(String id) => _nextRunAt[id];

  bool isJobRunning(String id) => _running.contains(id);

  /// 启动周期扫描；重复调用无副作用。首次启动会立刻检查一次到期任务。
  void start() {
    if (_disposed || _timer != null) {
      return;
    }
    _paused = false;
    _timer = Timer.periodic(tickInterval, (_) {
      unawaited(checkDue());
    });
    unawaited(checkDue());
  }

  /// 停止周期扫描，但保留已注册任务。
  void stop() {
    _timer?.cancel();
    _timer = null;
  }

  void pause() {
    _paused = true;
    stop();
  }

  void resume() {
    _paused = false;
    start();
  }

  /// 注册或覆盖一条周期任务，返回下次触发时间。
  ///
  /// 同一 id 且间隔未变时保留原下次触发时间，避免重复注册把等待重新推后；
  /// [PeriodicTask.runOnStart] 只在首次注册（或间隔变化）时立即触发。
  DateTime register(PeriodicTask task) {
    if (task.id.isEmpty) {
      throw ArgumentError.value(task.id, 'id', '任务 id 不能为空');
    }
    if (task.interval <= Duration.zero) {
      throw ArgumentError.value(task.interval, 'interval', '间隔必须大于 0');
    }
    final now = _clock();
    final existing = _tasks[task.id];
    final previous = _nextRunAt[task.id];
    final sameInterval = existing != null && existing.interval == task.interval;
    final DateTime next;
    if (sameInterval && previous != null) {
      next = previous;
    } else if (task.runOnStart) {
      next = now;
    } else {
      next = now.add(task.interval);
    }
    _tasks[task.id] = task;
    _nextRunAt[task.id] = next;
    return next;
  }

  bool unregister(String id) {
    final removed = _tasks.remove(id) != null;
    _nextRunAt.remove(id);
    _running.remove(id);
    return removed;
  }

  /// 注销某个模块注册的全部任务，例如模块停用或数据目录切换。
  void unregisterOwner(String owner) {
    final ids = <String>[
      for (final entry in _tasks.entries)
        if (entry.value.owner == owner) entry.key,
    ];
    for (final id in ids) {
      _tasks.remove(id);
      _nextRunAt.remove(id);
      _running.remove(id);
    }
  }

  /// 检查到点任务并逐个执行，返回本次分发数（含因上次未结束而跳过的任务）。
  Future<int> checkDue({DateTime? at}) async {
    if (_disposed || _paused || _checking) {
      return 0;
    }
    _checking = true;
    final now = at ?? _clock();
    var count = 0;
    try {
      final due = <String>[
        for (final entry in _nextRunAt.entries)
          if (_tasks.containsKey(entry.key) && !entry.value.isAfter(now))
            entry.key,
      ]..sort((a, b) => _nextRunAt[a]!.compareTo(_nextRunAt[b]!));
      for (final id in due) {
        final task = _tasks[id];
        final dueAt = _nextRunAt[id];
        if (task == null || dueAt == null || dueAt.isAfter(now)) {
          continue;
        }
        _nextRunAt[id] = now.add(task.interval);
        if (_running.contains(id)) {
          count++;
          continue;
        }
        if (task.concurrent) {
          unawaited(_execute(task));
        } else {
          await _execute(task);
        }
        count++;
      }
    } finally {
      _checking = false;
    }
    return count;
  }

  Future<void> _execute(PeriodicTask task) async {
    _running.add(task.id);
    try {
      await task.onRun().timeout(task.timeout);
    } catch (error, stackTrace) {
      onError?.call(
        '周期任务 ${task.id} 执行失败',
        error: error,
        stackTrace: stackTrace,
      );
    } finally {
      _running.remove(task.id);
    }
  }

  void dispose() {
    _disposed = true;
    stop();
    _tasks.clear();
    _nextRunAt.clear();
    _running.clear();
  }
}
