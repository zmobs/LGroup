import 'dart:async';

import 'package:dobuilder_task_core/dobuilder_task_core.dart';
import 'package:flutter/foundation.dart';

import '../../core/app_logger.dart';
import '../../data/app_config.dart';
import '../../modules/task/models/task_outcome.dart';
import '../../modules/task/scheduler/scheduled_job.dart';
import '../../modules/task/scheduler/task_schedule.dart';
import '../../modules/task/scheduler/task_scheduler.dart';
import '../apps/app_invocation_service.dart';
import 'automation_engine.dart';
import 'task_runner.dart';

/// 执行一条任务的回调；生产环境走 [AutomationTaskRunner]，测试可注入假实现。
typedef AutomationTaskExecutor = Future<AutomationRunResult> Function(
  AutomationTask task,
);

void _warnStore(String message, Object? error, StackTrace? stackTrace) {
  AppLogger.instance.warn(
    'Automation',
    message,
    error: error,
    stackTrace: stackTrace,
  );
}

/// 自动化任务的定时调度器。
///
/// 只在应用运行期间轮询；关闭窗口/退出后不会触发，下次启动时对已到期任务
/// 只补跑一次（不按错过的周期逐次补跑），避免长时间未开机后刷屏。
class AutomationTaskScheduler extends ChangeNotifier {
  AutomationTaskScheduler({
    AutomationTaskStore? store,
    this.executor,
    DateTime Function()? clock,
    this.checkInterval = const Duration(seconds: 30),
    TaskScheduler? scheduler,
  }) : _store =
           store ??
           AutomationTaskStore(
             rootDirectory: AppConfig.instance.rootDirectory,
             onWarn: _warnStore,
           ),
       _clock = clock ?? DateTime.now,
       _taskScheduler = scheduler;

  static final AutomationTaskScheduler instance = AutomationTaskScheduler(
    scheduler: TaskScheduler.instance,
  );

  static const String _tickJobId = 'automation:tick';

  final AutomationTaskStore _store;
  final AutomationTaskExecutor? executor;
  final DateTime Function() _clock;
  final Duration checkInterval;
  final TaskScheduler? _taskScheduler;

  final List<AutomationTaskRecord> _records = <AutomationTaskRecord>[];
  AutomationTaskRunner? _runner;
  Timer? _timer;
  bool _initialized = false;
  bool _checking = false;
  bool _disposed = false;
  void Function(String title, String body)? _notifier;
  Future<String> Function(String dateKey)? _diaryContentReader;
  AppInvocationService? Function()? _appInvocationProvider;

  /// 最近一次检查到期任务的时间；只在内存，不写盘。
  DateTime? lastCheckAt;

  bool get initialized => _initialized;

  List<AutomationTaskRecord> get records =>
      List<AutomationTaskRecord>.unmodifiable(_records);

  /// 应用内通知通道；UI 启动后注入，`app.notify` 才有地方可去。
  void Function(String title, String body)? get notifier => _notifier;

  set notifier(void Function(String title, String body)? value) {
    if (identical(_notifier, value)) {
      return;
    }
    _notifier = value;
    // 下一条任务会用新的通知通道创建 runner。
    _runner = null;
  }

  /// 日记只读数据源；应用启动后注入，`app.diary.read` 才有数据可取。
  Future<String> Function(String dateKey)? get diaryContentReader =>
      _diaryContentReader;

  set diaryContentReader(Future<String> Function(String dateKey)? value) {
    if (identical(_diaryContentReader, value)) {
      return;
    }
    _diaryContentReader = value;
    // 下一条任务会用新的数据源创建 runner。
    _runner = null;
  }

  /// 外部应用调用服务；应用启动后注入，任务授权 `apps` 后脚本才能调用。
  AppInvocationService? Function()? get appInvocationProvider =>
      _appInvocationProvider;

  set appInvocationProvider(AppInvocationService? Function()? value) {
    if (identical(_appInvocationProvider, value)) {
      return;
    }
    _appInvocationProvider = value;
    // 下一条任务会用新的调用服务创建 runner。
    _runner = null;
  }

  AutomationTaskExecutor get _runTask =>
      executor ??
      (_runner ??= AutomationTaskRunner(
        notifier: _notifier,
        diaryContentReader: _diaryContentReader,
        appInvocationProvider: _appInvocationProvider,
      )).run;

  DateTime? nextRunAtOf(String id) {
    for (final record in _records) {
      if (record.task.id == id) {
        return record.nextRunAt;
      }
    }
    return null;
  }

  Future<void> initialize() async {
    if (_initialized) {
      return;
    }
    _initialized = true;
    await _load();
    if (_taskScheduler == null) {
      _timer ??= Timer.periodic(checkInterval, (_) => unawaited(checkDue()));
    } else {
      _taskScheduler.register(
        ScheduledJob(
          id: _tickJobId,
          owner: 'automation',
          label: '自动化任务检查',
          schedule: TaskSchedule.interval(checkInterval),
          // 自动化任务有自己的运行记录；轮询本身不写任务中心。
          record: false,
          // 脚本可能长跑，不能阻塞提醒等其它任务。
          concurrent: true,
          timeout: const Duration(hours: 2),
          onRun: () async {
            await checkDue();
            return const TaskOutcome.succeeded();
          },
        ),
      );
    }
    await checkDue();
    _notify();
  }

  /// 设置页/任务页修改定义后调用，重新读取并立即检查一次到期任务。
  Future<void> reload() async {
    if (!_initialized) {
      await initialize();
      return;
    }
    await _load();
    await checkDue();
    _notify();
  }

  /// 新增或覆盖一条任务。新任务的第一次触发是触发定义给出的下一个时点；
  /// 时点型触发按日历对齐，间隔型触发为「现在 + 间隔」。
  Future<void> upsertTask(AutomationTask task) async {
    final index = _records.indexWhere((item) => item.task.id == task.id);
    final existing = index >= 0 ? _records[index] : null;
    final now = _clock();

    DateTime? next;
    if (task.enabled) {
      next = existing?.nextRunAt;
      final triggerChanged =
          existing != null && existing.task.trigger != task.trigger;
      if (existing == null || next == null || triggerChanged) {
        next = task.trigger.nextRunAfter(now);
      }
    }

    final record = AutomationTaskRecord(
      task: task,
      lastRunAt: existing?.lastRunAt,
      nextRunAt: next,
    );
    if (index >= 0) {
      _records[index] = record;
    } else {
      _records.add(record);
    }
    await _persist();
    _notify();
  }

  Future<bool> removeTask(String id) async {
    final before = _records.length;
    _records.removeWhere((record) => record.task.id == id);
    if (_records.length == before) {
      return false;
    }
    await _persist();
    _notify();
    return true;
  }

  /// 立即执行一条任务（不论是否到期）。返回 null 表示任务不存在。
  Future<AutomationRunResult?> runNow(String id) async {
    final index = _records.indexWhere((record) => record.task.id == id);
    if (index < 0) {
      return null;
    }
    final record = _records[index];
    final now = _clock();
    _records[index] = AutomationTaskRecord(
      task: record.task,
      lastRunAt: now,
      nextRunAt: record.task.enabled
          ? record.task.trigger.nextRunAfter(now)
          : null,
    );
    await _persist();
    _notify();
    return _runTask(record.task);
  }

  /// 检查一次到期任务，返回本次触发的任务数。
  Future<int> checkDue({DateTime? at}) async {
    lastCheckAt = at ?? _clock();
    if (!_initialized || _checking) {
      return 0;
    }
    _checking = true;
    var count = 0;
    try {
      final now = at ?? _clock();
      final due = _records
          .where(
            (record) =>
                record.task.enabled &&
                record.nextRunAt != null &&
                !record.nextRunAt!.isAfter(now),
          )
          .toList();
      for (final record in due) {
        final index = _records.indexWhere(
          (item) => item.task.id == record.task.id,
        );
        if (index < 0) {
          continue;
        }
        // 先把下一轮时间写盘再执行：执行中崩溃也不会重复触发同一轮。
        // 错过多个周期时只补跑一次，下一次按触发定义从「现在」对齐重算。
        _records[index] = AutomationTaskRecord(
          task: record.task,
          lastRunAt: now,
          nextRunAt: record.task.trigger.nextRunAfter(now),
        );
        await _persist();
        try {
          await _runTask(record.task);
        } catch (error, stackTrace) {
          // 单条失败不阻塞后续任务；失败详情由执行器写进任务中心。
          AppLogger.instance.error(
            'Automation',
            '任务 ${record.task.id} 触发失败',
            error: error,
            stackTrace: stackTrace,
          );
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

  Future<void> _load() async {
    final loaded = await _store.load();
    _records
      ..clear()
      ..addAll(loaded);

    final now = _clock();
    var changed = false;
    for (var index = 0; index < _records.length; index++) {
      final record = _records[index];
      if (!record.task.enabled) {
        if (record.nextRunAt != null) {
          _records[index] = AutomationTaskRecord(
            task: record.task,
            lastRunAt: record.lastRunAt,
          );
          changed = true;
        }
        continue;
      }
      if (record.nextRunAt == null) {
        _records[index] = AutomationTaskRecord(
          task: record.task,
          lastRunAt: record.lastRunAt,
          nextRunAt: record.task.trigger.nextRunAfter(now),
        );
        changed = true;
      }
    }
    if (changed) {
      await _persist();
    }
  }

  Future<void> _persist() async {
    try {
      await _store.save(List<AutomationTaskRecord>.from(_records));
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Automation',
        '保存自动化任务状态失败',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }

  void _notify() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _timer?.cancel();
    _timer = null;
    _taskScheduler?.unregister(_tickJobId);
    _initialized = false;
    super.dispose();
  }
}
