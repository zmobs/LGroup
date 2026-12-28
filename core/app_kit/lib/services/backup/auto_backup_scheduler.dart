import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../../core/app_logger.dart';
import '../../core/metrics/metric_ids.dart';
import '../../data/app_config.dart';
import '../../data/auto_backup_state_store.dart';
import '../../models/task_record.dart';
import '../../modules/task/models/task_outcome.dart';
import '../../modules/task/records/task_center_service.dart';
import '../../modules/task/scheduler/scheduled_job.dart';
import '../../modules/task/scheduler/task_precondition.dart';
import '../../modules/task/scheduler/task_schedule.dart';
import '../../modules/task/scheduler/task_scheduler.dart';
import 'backup_service.dart';

/// 每天固定时点尝试备份的调度器。
///
/// 每个到点时点注册成一条一次性调度任务，前置条件是 `vault.unlocked`：
/// - 到点未解锁：不写「已跳过」、不标记该时点已处理，保留为延迟任务；
/// - 当天解锁：指标翻转后由 [TaskScheduler] 补跑一次；
/// - 次日零点仍未解锁：按过期收口，写一条「当天未解锁」跳过记录。
///
/// 错过的时点仍按 [catchUpDays] 补记，单次最多处理 [catchUpLimit] 个时点。
/// 时点是否已处理持久化在配置目录的 `auto_backup_state.json`，未执行不标记，
/// 因此跨重启也能在当天解锁后补跑。
typedef AutoBackupSync = Future<bool> Function();

class AutoBackupScheduler extends ChangeNotifier {
  AutoBackupScheduler({
    AppConfig? config,
    Directory? stateDirectory,
    TaskCenterService? taskCenter,
    DateTime Function()? clock,
    this.checkInterval = const Duration(seconds: 30),
    this.catchUpDays = 2,
    this.catchUpLimit = 3,
    AutoBackupSync? syncNow,
    TaskScheduler? scheduler,
  }) : _config = config ?? AppConfig.instance,
       _stateStore = AutoBackupStateStore(
         stateDirectory ?? (config ?? AppConfig.instance).rootDirectory,
       ),
       _taskCenter = taskCenter ?? TaskCenterService.instance,
       _clock = clock ?? DateTime.now,
       _syncOverride = syncNow,
       _taskScheduler = scheduler ?? TaskScheduler.instance;

  /// 生产环境由组合根注入通用调度器；测试应注入共享同一 TaskCenterService
  /// 与时钟的 TaskScheduler，避免落到全局单例。
  static final AutoBackupScheduler instance = AutoBackupScheduler(
    scheduler: TaskScheduler.instance,
  );

  /// 设置页可选的候选时点；默认配置只选中其中一个（每天一次）。
  static const List<String> availableTimes = [
    '08:00',
    '12:00',
    '18:00',
    '00:00',
  ];

  static const String _taskLabel = '定时备份';
  static const Duration _lateThreshold = Duration(minutes: 15);
  static const String _owner = 'backup.auto';

  final AppConfig _config;
  final AutoBackupStateStore _stateStore;
  final TaskCenterService _taskCenter;
  final DateTime Function() _clock;
  final AutoBackupSync? _syncOverride;
  final TaskScheduler _taskScheduler;

  static const String _tickJobId = 'auto_backup:tick';

  final Duration checkInterval;

  /// 向前回溯多少个自然日寻找错过的时点。
  final int catchUpDays;

  /// 单次检查最多处理几个时点，其余只标记已处理。
  final int catchUpLimit;

  Future<void> _stateQueue = Future<void>.value();
  bool _initialized = false;
  bool _checking = false;
  bool _enabled = false;
  bool _disposed = false;
  List<String> _times = const <String>[];
  Set<String> _fired = <String>{};
  final Set<String> _pendingSlots = <String>{};

  /// 最近一次检查到点备份的时间；只在内存，不写盘。
  DateTime? lastCheckAt;

  /// 解锁会话持有的备份服务；锁定时为 null。
  BackupService? _backupService;

  bool get enabled => _enabled;

  bool get initialized => _initialized;

  List<String> get times => List.unmodifiable(_times);

  Set<String> get firedSlots => Set.unmodifiable(_fired);

  /// 已在等待前置条件（解锁）或等待执行的时点 key。
  Set<String> get pendingSlots => Set.unmodifiable(_pendingSlots);

  bool get hasPendingSlot => _pendingSlots.isNotEmpty;

  bool get isChecking => _checking;

  /// 解锁期间持有的备份服务；远程机器人查询备份状态时用。
  BackupService? get backupService => _backupService;

  /// 等待持久化写入完成（测试与优雅退出用）。
  Future<void> get idle => _stateQueue;

  void attach(BackupService? service) {
    _backupService = service;
    _notify();
    if (!_initialized) {
      return;
    }
    unawaited(checkDue());
  }

  void detach() {
    _backupService = null;
    _notify();
  }

  Future<void> initialize() async {
    if (_initialized) {
      return;
    }
    _initialized = true;
    await reloadConfig();
    try {
      _fired = await _stateStore.load();
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'AutoBackup',
        '加载定时备份状态失败',
        error: error,
        stackTrace: stackTrace,
      );
      _fired = <String>{};
    }
    _taskScheduler.register(
      ScheduledJob(
        id: _tickJobId,
        owner: _owner,
        label: _taskLabel,
        schedule: TaskSchedule.interval(checkInterval),
        // 定时检查本身不写任务中心；真正的备份同步由时点任务写。
        record: false,
        // 备份同步可能跑很久，不能阻塞提醒等其它任务。
        concurrent: true,
        timeout: const Duration(hours: 2),
        onRun: () async {
          await checkDue();
          return const TaskOutcome.succeeded();
        },
      ),
    );
    await checkDue();
  }

  /// 设置页修改配置后调用；未初始化的实例也允许调用，不会启动定时器。
  Future<void> reloadConfig() async {
    _enabled = await _config.readAutoBackupEnabled();
    final configured = await _config.readAutoBackupTimes();
    final normalized = <String>{};
    for (final time in configured) {
      final parts = _parseTime(time);
      if (parts == null) {
        continue;
      }
      normalized.add('${_twoDigits(parts.$1)}:${_twoDigits(parts.$2)}');
    }
    _times = normalized.toList()..sort();
    _notify();
  }

  /// [now] 当天及之前 [days] 天内所有已到点的备份时点，按时间升序。
  List<DateTime> slotsUpTo(DateTime now, {int days = 2}) {
    final slots = <DateTime>[];
    final today = DateTime(now.year, now.month, now.day);
    for (var offset = days; offset >= 0; offset--) {
      final day = today.subtract(Duration(days: offset));
      for (final time in _times) {
        final parsed = _parseTime(time);
        if (parsed == null) {
          continue;
        }
        final slot = DateTime(
          day.year,
          day.month,
          day.day,
          parsed.$1,
          parsed.$2,
        );
        if (!slot.isAfter(now)) {
          slots.add(slot);
        }
      }
    }
    slots.sort();
    return slots;
  }

  /// 严格晚于 [from] 的下一次备份时点；没有配置时点时为 null。
  DateTime? nextSlotAfter(DateTime from) {
    DateTime? next;
    for (var offset = 0; offset <= 1; offset++) {
      final day = DateTime(
        from.year,
        from.month,
        from.day,
      ).add(Duration(days: offset));
      for (final time in _times) {
        final parsed = _parseTime(time);
        if (parsed == null) {
          continue;
        }
        final slot = DateTime(
          day.year,
          day.month,
          day.day,
          parsed.$1,
          parsed.$2,
        );
        if (!slot.isAfter(from)) {
          continue;
        }
        if (next == null || slot.isBefore(next)) {
          next = slot;
        }
      }
    }
    return next;
  }

  /// 检查到点备份，把到点时点登记成带解锁前置条件的调度任务。
  /// 返回本次处理（注册或过期）的时点数量。
  Future<int> checkDue({DateTime? at}) async {
    lastCheckAt = at ?? _clock();
    if (!_initialized || !_enabled || _times.isEmpty || _checking) {
      return 0;
    }
    _checking = true;
    try {
      final now = at ?? _clock();
      final due = slotsUpTo(
        now,
        days: catchUpDays,
      ).where((slot) => !_fired.contains(slotKey(slot))).toList();
      if (due.isEmpty) {
        return 0;
      }
      final overflow = due.length > catchUpLimit
          ? due.sublist(0, due.length - catchUpLimit)
          : <DateTime>[];
      final selected = due.sublist(overflow.length);

      // 太久之前的时点只做标记，不再逐条补记，避免长时间未开机时刷屏。
      for (final slot in overflow) {
        await _markFired(slotKey(slot));
      }

      var handled = 0;
      for (final slot in selected) {
        final key = slotKey(slot);
        if (_fired.contains(key) || _pendingSlots.contains(key)) {
          continue;
        }
        final deadline = _slotDeadline(slot);
        if (!now.isBefore(deadline)) {
          await _expireSlot(slot, key);
          handled++;
          continue;
        }
        _registerSlot(slot, deadline);
        handled++;
      }
      if (handled > 0) {
        _notify();
      }
      return handled;
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'AutoBackup',
        '执行定时备份检查失败',
        error: error,
        stackTrace: stackTrace,
      );
      return 0;
    } finally {
      _checking = false;
    }
  }

  void _registerSlot(DateTime slot, DateTime deadline) {
    final key = slotKey(slot);
    _pendingSlots.add(key);
    _taskScheduler.register(
      ScheduledJob(
        id: _slotJobId(key),
        owner: _owner,
        label: '$_taskLabel ${_timeLabel(slot)}',
        schedule: TaskSchedule.oneShot(slot),
        source: TaskRecordSource.autoBackup,
        // 真正的成功/失败/跳过记录由本调度器写入。
        record: false,
        concurrent: true,
        timeout: const Duration(hours: 2),
        precondition: const TaskPrecondition.metric(
          MetricIds.vaultUnlocked,
          description: '个人数据已解锁',
        ),
        deferWhenUnmet: true,
        deferDeadline: deadline,
        onRun: () => _runSlot(slot, key),
        onDeferredExpired: () => _expireSlot(slot, key),
      ),
    );
  }

  Future<TaskOutcome> _runSlot(DateTime slot, String key) async {
    final suffix = _slotSuffix(slot, _clock());
    final sync = _syncOverride;
    final service = _backupService;
    if (sync == null && service == null) {
      // 解锁状态与备份服务 attach 之间存在极短竞态：不标记时点，等下次
      // checkDue 重新登记；通常同一次 attach 后的 checkDue 就会补上。
      _pendingSlots.remove(key);
      _notify();
      return const TaskOutcome.skipped(detail: '未解锁，未执行备份');
    }

    var success = false;
    try {
      success = await (sync ?? service!.syncNow)();
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'AutoBackup',
        '定时备份触发失败：$suffix',
        error: error,
        stackTrace: stackTrace,
      );
    }
    _taskCenter.recordFinished(
      source: TaskRecordSource.autoBackup,
      label: '$_taskLabel $suffix',
      status: success ? TaskStatus.succeeded : TaskStatus.failed,
      detail: success ? '已触发备份同步，详情见备份任务记录' : '备份同步失败，详情见备份任务记录',
    );
    await _markFired(key);
    return const TaskOutcome.succeeded();
  }

  Future<void> _expireSlot(DateTime slot, String key) async {
    final suffix = _slotSuffix(slot, _clock());
    _taskCenter.recordFinished(
      source: TaskRecordSource.autoBackup,
      label: '$_taskLabel $suffix',
      status: TaskStatus.skipped,
      detail: '当天未解锁，未执行备份',
    );
    await _markFired(key);
  }

  Future<void> _markFired(String key) async {
    _fired.add(key);
    _pendingSlots.remove(key);
    _notify();
    final snapshot = Set<String>.of(_fired);
    final pending = _stateQueue.then((_) => _stateStore.save(snapshot));
    _stateQueue = pending.then<void>(
      (_) {},
      onError: (Object error, StackTrace stackTrace) {
        AppLogger.instance.error(
          'AutoBackup',
          '保存定时备份状态失败',
          error: error,
          stackTrace: stackTrace,
        );
      },
    );
    await pending;
  }

  static DateTime _slotDeadline(DateTime slot) {
    return DateTime(slot.year, slot.month, slot.day + 1);
  }

  static String _slotJobId(String key) => 'auto_backup:slot:$key';

  static String _timeLabel(DateTime slot) =>
      '${_twoDigits(slot.hour)}:${_twoDigits(slot.minute)}';

  static String _slotSuffix(DateTime slot, DateTime now) {
    final label = _timeLabel(slot);
    final late = now.difference(slot) > _lateThreshold;
    return late ? '$label（补记）' : label;
  }

  static String slotKey(DateTime slot) {
    return '${slot.year.toString().padLeft(4, '0')}-'
        '${_twoDigits(slot.month)}-${_twoDigits(slot.day)}T'
        '${_twoDigits(slot.hour)}:${_twoDigits(slot.minute)}';
  }

  static (int, int)? _parseTime(String value) {
    final parts = value.trim().split(':');
    if (parts.length != 2) {
      return null;
    }
    final hour = int.tryParse(parts[0]);
    final minute = int.tryParse(parts[1]);
    if (hour == null ||
        minute == null ||
        hour < 0 ||
        hour > 23 ||
        minute < 0 ||
        minute > 59) {
      return null;
    }
    return (hour, minute);
  }

  static String _twoDigits(int value) => value.toString().padLeft(2, '0');

  @override
  void dispose() {
    if (_disposed) {
      return;
    }
    _disposed = true;
    _taskScheduler.unregister(_tickJobId);
    _taskScheduler.unregisterOwner(_owner);
    _backupService = null;
    _pendingSlots.clear();
    super.dispose();
  }

  void _notify() {
    if (!_disposed) {
      notifyListeners();
    }
  }
}
