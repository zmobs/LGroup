import '../core/app_lifecycle_tracker.dart';
import '../core/vault_key_guard.dart';

import 'package:dobuilder_task_core/dobuilder_task_core.dart';

import '../models/device_task_snapshot.dart';
import '../models/task_record.dart';
import '../services/backup/auto_backup_scheduler.dart';
import '../modules/dashboard/application/reminder_service.dart';
import 'automation/task_scheduler.dart';
import '../modules/task/records/task_center_service.dart';

/// 设备任务聚合层：把「将来会跑」「正在跑」「刚跑完」归一化成一份只读快照。
///
/// 不接管任何模块的调度，也不改存储格式；各模块仍是自己数据的唯一来源。
/// 机器人通过这里回答设备状态问题，避免分别去猜每个模块的内部结构。
class DeviceTaskRegistry {
  DeviceTaskRegistry({
    TaskCenterService? taskCenter,
    AutomationTaskScheduler? scheduler,
    this.reminders,
    AutoBackupScheduler? autoBackup,
    DateTime Function()? clock,
  }) : _taskCenter = taskCenter ?? TaskCenterService.instance,
       _scheduler = scheduler ?? AutomationTaskScheduler.instance,
       _autoBackup = autoBackup ?? AutoBackupScheduler.instance,
       _clock = clock ?? DateTime.now;

  static final DeviceTaskRegistry instance = DeviceTaskRegistry();

  final TaskCenterService _taskCenter;
  final AutomationTaskScheduler _scheduler;
  final DiaryReminderService? reminders;
  final AutoBackupScheduler _autoBackup;
  final DateTime Function() _clock;

  Future<TaskSnapshot> snapshot({
    TaskScope scope = TaskScope.all,
    int limit = 50,
  }) async {
    await _taskCenter.load();
    final now = _clock();
    final all = <TaskEntry>[..._plannedEntries(now), ..._recordEntries()];
    // 计数与裁剪只在 TaskSnapshot 里做一次，主终端与无头 agent 共用同一份规则。
    return TaskSnapshot.fromEntries(
      all,
      scope: scope,
      limit: limit,
      generatedAt: now,
    );
  }

  List<TaskEntry> _plannedEntries(DateTime now) {
    final entries = <TaskEntry>[];
    for (final record in _scheduler.records) {
      entries.add(
        TaskEntry(
          id: record.task.id,
          kind: TaskKind.schedule,
          state: TaskState.pending,
          source: TaskRecordSource.automation.label,
          sourceId: TaskRecordSource.automation.id,
          label: record.task.name,
          detail: record.task.enabled ? '已启用' : '已停用',
          triggerAt: record.nextRunAt,
          triggerDescription: _describeTrigger(record.task),
        ),
      );
    }

    final reminderService = reminders;
    if (reminderService != null) {
      // 下一次「需要占用注意力」的时间来自提醒服务，已经包含每日提前提醒
      // 与补跑逻辑，不再按 scheduledAt 自己猜。
      final nextTriggers = reminderService.nextTriggers;
      for (final reminder in reminderService.reminders) {
        // 条件提醒没有确定触发时刻，不进「计划中」；它由提醒中心单独呈现。
        if (reminder.isNotified || reminder.isCondition) {
          continue;
        }
        entries.add(
          TaskEntry(
            id: reminder.id,
            kind: TaskKind.schedule,
            state: TaskState.pending,
            source: TaskRecordSource.reminder.label,
            sourceId: TaskRecordSource.reminder.id,
            label: reminder.message,
            detail: reminder.remindDaily ? '每天提前提醒' : '待触发提醒',
            triggerAt: nextTriggers[reminder.id] ?? reminder.scheduledAt,
            triggerDescription: reminder.remindDaily ? '截止日前每天提醒' : '指定时间',
          ),
        );
      }
    }

    if (_autoBackup.enabled && _autoBackup.times.isNotEmpty) {
      entries.add(
        TaskEntry(
          id: 'autoBackup',
          kind: TaskKind.schedule,
          state: TaskState.pending,
          source: TaskRecordSource.autoBackup.label,
          sourceId: TaskRecordSource.autoBackup.id,
          label: '定时备份',
          detail: '已启用',
          triggerAt: _autoBackup.nextSlotAfter(now),
          triggerDescription: '每天 ${_autoBackup.times.join('、')}',
        ),
      );
    }
    return entries;
  }

  List<TaskEntry> _recordEntries() {
    return [
      for (final record in _taskCenter.records)
        TaskEntry(
          id: record.id,
          kind: TaskKind.record,
          state: record.status.taskState,
          source: record.sourceText,
          sourceId: record.source.id,
          label: record.label,
          detail: _shorten(record.detail),
          progressCompleted: record.progressCompleted,
          progressTotal: record.progressTotal,
          startedAt: record.startedAt,
          finishedAt: record.finishedAt,
          runId: record.runId,
        ),
    ];
  }

  static String _shorten(String text, {int maxLength = 300}) {
    return text.length <= maxLength ? text : '${text.substring(0, maxLength)}…';
  }

  static String _describeTrigger(AutomationTask task) {
    final trigger = task.trigger;
    if (trigger is IntervalTrigger) {
      return '每 ${trigger.normalizedInterval.inMinutes} 分钟';
    }
    if (trigger is DailyTimesTrigger) {
      final weekdays = trigger.weekdays.isEmpty
          ? '每天'
          : '周${trigger.weekdays.join('/')}';
      return '$weekdays ${trigger.times.join('、')}';
    }
    return '按计划触发';
  }

  DeviceRuntimeStatus runtimeStatus() {
    final now = _clock();
    final nextBackup = _autoBackup.enabled
        ? _autoBackup.nextSlotAfter(now)
        : null;
    return DeviceRuntimeStatus(
      processRunning: true,
      lifecycle: AppLifecycleTracker.instance.state.name,
      vaultUnlocked: VaultKeyGuard.isUnlocked,
      automation: <String, Object?>{
        'initialized': _scheduler.initialized,
        'checkIntervalSeconds': _scheduler.checkInterval.inSeconds,
        'lastCheckAt': _scheduler.lastCheckAt?.toIso8601String(),
        'plannedCount': _scheduler.records.length,
      },
      reminders: <String, Object?>{
        'initialized': reminders?.initialized ?? false,
        'pendingCount': reminders?.pendingCount ?? 0,
        // 到点未确认 + 待确认通知：与侧栏角标、托盘角标同一口径。
        'unconfirmedCount': reminders?.unconfirmedCount ?? 0,
        'checkIntervalSeconds': reminders?.checkInterval.inSeconds ?? 0,
        'lastCheckAt': reminders?.lastCheckAt?.toIso8601String(),
      },
      autoBackup: <String, Object?>{
        'initialized': _autoBackup.initialized,
        'enabled': _autoBackup.enabled,
        'times': _autoBackup.times,
        'nextRunAt': nextBackup?.toIso8601String(),
        'lastCheckAt': _autoBackup.lastCheckAt?.toIso8601String(),
      },
      generatedAt: now,
    );
  }
}
