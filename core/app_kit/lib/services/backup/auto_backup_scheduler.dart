import 'dart:async';
import 'dart:io';

import '../../core/app_logger.dart';
import '../../data/app_config.dart';
import '../../data/auto_backup_state_store.dart';
import '../../models/task_record.dart';
import '../../modules/task/models/task_outcome.dart';
import '../../modules/task/records/task_center_service.dart';
import '../../modules/task/scheduler/scheduled_job.dart';
import '../../modules/task/scheduler/task_schedule.dart';
import '../../modules/task/scheduler/task_scheduler.dart';
import 'backup_service.dart';

/// 每天固定时点尝试备份的调度器。
///
/// 只在应用运行时用轮询检查时点；错过的时点在下次启动时补记一次，并按
/// [catchUpLimit] 限制单次补记数量，避免长时间未开机时刷屏。未解锁时无法
/// 访问数据库和备份密钥，因此只写一条「已跳过」记录，由用户解锁后手动补做。
typedef AutoBackupSync = Future<bool> Function();

class AutoBackupScheduler {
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
       _taskScheduler = scheduler;

  /// 生产环境由组合根注入通用调度器，复用唯一 tick 源；测试不注入时
  /// 保持原有的独立 Timer，便于直接调用 checkDue。
  static final AutoBackupScheduler instance = AutoBackupScheduler(
    scheduler: TaskScheduler.instance,
  );

  /// 可选的固定备份时点；用户可以在设置里取消其中几个。
  static const List<String> defaultTimes = ['08:00', '16:00', '00:00'];

  static const String _taskLabel = '定时备份';
  static const Duration _lateThreshold = Duration(minutes: 15);

  final AppConfig _config;
  final AutoBackupStateStore _stateStore;
  final TaskCenterService _taskCenter;
  final DateTime Function() _clock;
  final AutoBackupSync? _syncOverride;
  final TaskScheduler? _taskScheduler;

  static const String _tickJobId = 'auto_backup:tick';

  final Duration checkInterval;

  /// 向前回溯多少个自然日寻找错过的时点。
  final int catchUpDays;

  /// 单次检查最多补记几个时点，其余只标记已处理。
  final int catchUpLimit;

  Timer? _timer;
  Future<void> _stateQueue = Future<void>.value();
  bool _initialized = false;
  bool _checking = false;
  bool _enabled = false;
  List<String> _times = [...defaultTimes];
  Set<String> _fired = <String>{};

  /// 最近一次检查到点备份的时间；只在内存，不写盘。
  DateTime? lastCheckAt;

  /// 解锁会话持有的备份服务；锁定时为 null。
  BackupService? _backupService;

  bool get enabled => _enabled;

  bool get initialized => _initialized;

  List<String> get times => List.unmodifiable(_times);

  Set<String> get firedSlots => Set.unmodifiable(_fired);

  bool get isChecking => _checking;

  /// 解锁期间持有的备份服务；远程机器人查询备份状态时用。
  BackupService? get backupService => _backupService;

  void attach(BackupService? service) {
    _backupService = service;
  }

  void detach() {
    _backupService = null;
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
    _timer ??= _taskScheduler == null
        ? Timer.periodic(checkInterval, (_) => unawaited(checkDue()))
        : null;
    _taskScheduler?.register(
      ScheduledJob(
        id: _tickJobId,
        owner: 'backup.auto',
        label: _taskLabel,
        schedule: TaskSchedule.interval(checkInterval),
        // 定时检查本身不写任务中心；真正的备份同步由 BackupService 写。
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

  /// 检查到点备份。返回本次处理的时点数量。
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
      for (final slot in selected) {
        await _handleSlot(slot, now);
        await _markFired(slotKey(slot));
      }
      return selected.length;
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

  Future<void> _handleSlot(DateTime slot, DateTime now) async {
    final timeLabel = '${_twoDigits(slot.hour)}:${_twoDigits(slot.minute)}';
    final late = now.difference(slot) > _lateThreshold;
    final suffix = late ? '$timeLabel（补记）' : timeLabel;
    final sync = _syncOverride;
    final service = _backupService;
    if (sync == null && service == null) {
      _taskCenter.recordFinished(
        source: TaskRecordSource.autoBackup,
        label: '$_taskLabel $suffix',
        status: TaskStatus.skipped,
        detail: '未解锁，未执行备份；解锁后可在备份页手动同步',
      );
      return;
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
  }

  Future<void> _markFired(String key) async {
    _fired.add(key);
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
    return pending;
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

  Future<void> dispose() async {
    _timer?.cancel();
    _timer = null;
    _taskScheduler?.unregister(_tickJobId);
    detach();
    await _stateQueue;
  }
}
