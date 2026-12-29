import 'dart:io';

import 'package:lgroup_capability_core/capability_core.dart';
import 'package:lgroup_reminder_core/lgroup_reminder_core.dart';
import 'package:lgroup_task_core/lgroup_task_core.dart';

import 'dashboard_snapshot.dart';
import 'local_device_id.dart';
import 'module_backends.dart';
import 'snapshot_store.dart';

/// agent / CLI 的文件实现：提醒走 `ReminderCenter`，任务与数据大盘读快照。
///
/// 任务快照由主力端导出到 `<data>/tasks/snapshot.json`，数据大盘导出到
/// `<data>/dashboard/snapshot.json`；缺失时返回 null，由描述符转成可读错误。
class FileModuleBackends implements ModuleBackends {
  FileModuleBackends({
    required this.dataDirectory,
    Directory? snapshotDirectory,
    ReminderCenter? reminders,
    AutomationTaskStore? automationTasks,
    RunRegistry? runs,
    DateTime Function()? clock,
    this.onRemindersChanged,
  }) : _clock = clock ?? DateTime.now,
       _reminders =
           reminders ??
           ReminderCenter(
             store: ReminderStore(
               ReminderStore.defaultFile(dataDirectory.path),
             ),
           ),
       _taskStore =
           automationTasks ?? AutomationTaskStore(rootDirectory: dataDirectory),
       _runs = runs ?? RunRegistry.instance,
       _snapshots = ModuleSnapshotStore(snapshotDirectory ?? dataDirectory);

  final Directory dataDirectory;
  final DateTime Function() _clock;

  /// 本机提醒被写能力（新建 / 确认 / 取消）改动后的回调：daemon 用它触发
  /// 账号同步的防抖推送；主终端 / 一次性 CLI 不传。
  final void Function()? onRemindersChanged;
  final ReminderCenter _reminders;
  final AutomationTaskStore _taskStore;
  final RunRegistry _runs;
  final ModuleSnapshotStore _snapshots;

  @override
  Future<List<Reminder>> listReminders({
    ReminderStatus? status,
    ReminderKind? kind,
    int limit = 50,
  }) => _reminders.list(status: status, kind: kind, limit: limit);

  @override
  Future<Reminder> createReminder(ReminderRequest request) async {
    final reminder = await _reminders.add(
      title: request.message,
      kind: ReminderKind.timer,
      source: 'module',
      scheduledAt: request.scheduledAt,
      remindDaily: request.remindDaily,
      runOn: request.runOn,
      delivery: request.delivery,
    );
    onRemindersChanged?.call();
    return reminder;
  }

  /// 文件损坏或读不到：新提醒不绑定触发范围（按旧语义运行）。
  @override
  Future<String?> localDeviceId() => readLocalDeviceId(dataDirectory);

  @override
  Future<Reminder> acknowledgeReminder(String id) async {
    final reminder = await _reminders.ack(id);
    onRemindersChanged?.call();
    return reminder;
  }

  @override
  Future<bool> cancelReminder(String id) async {
    final removed = await _reminders.cancel(id);
    if (removed) {
      onRemindersChanged?.call();
    }
    return removed;
  }

  @override
  Future<TaskSnapshot?> taskSnapshot() async {
    final raw = await _snapshots.read('tasks');
    if (raw == null) {
      return null;
    }
    final nested = raw['snapshot'];
    return TaskSnapshot.fromJson(nested is Map ? nested : raw);
  }

  /// 停用 / 启用本机 `automation_tasks.json` 里的计划任务定义。
  ///
  /// 只改本机文件：任务定义不参与账号同步，也不存在「别的设备上的同一任务」。
  /// 若 Flutter 界面进程同时开着，它内存里的调度会在下次 reload / 重启时
  /// 读到新定义（CLI 进程不持有界面进程的调度器）。
  @override
  Future<AutomationTaskRecord> setTaskEnabled(String id, bool enabled) async {
    if (!await _taskStore.file.exists()) {
      throw const ModuleBackendException(
        CapabilityErrorCodes.notInstalled,
        '本机还没有计划任务定义',
      );
    }
    final records = await _taskStore.load();
    final index = records.indexWhere((record) => record.task.id == id);
    if (index < 0) {
      throw ModuleBackendException(CapabilityErrorCodes.failed, '找不到任务：$id');
    }
    final current = records[index];
    final task = current.task.copyWith(enabled: enabled);
    final DateTime? nextRunAt;
    if (!enabled) {
      nextRunAt = null;
    } else if (current.task.enabled && current.nextRunAt != null) {
      // 已启用且已有下次触发时间：保持幂等，不把等待中的时间推后。
      nextRunAt = current.nextRunAt;
    } else {
      nextRunAt = task.trigger.nextRunAfter(_clock());
    }
    final updated = AutomationTaskRecord(
      task: task,
      lastRunAt: current.lastRunAt,
      nextRunAt: nextRunAt,
    );
    records[index] = updated;
    await _taskStore.save(records);
    return updated;
  }

  @override
  Future<RunCancelResult> cancelTaskRun({String? runId, String? taskId}) {
    // CLI 进程只看得见自己起的运行；daemon 作为宿主时则是 daemon 进程的登记表。
    return _runs.cancel(runId: runId, definitionId: taskId);
  }

  @override
  Future<DashboardSnapshotDocument?> dashboardSnapshot() async {
    final raw = await _snapshots.read('dashboard');
    if (raw == null) {
      return null;
    }
    return DashboardSnapshotDocument.fromJson(raw);
  }

  /// 当前时钟，供宿主构造提醒兜底。
  DateTime now() => _clock();
}
