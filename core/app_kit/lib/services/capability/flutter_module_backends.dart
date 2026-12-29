import 'package:lgroup_capability_core/capability_core.dart';
import 'package:lgroup_module_core/lgroup_module_core.dart';
import 'package:lgroup_reminder_core/lgroup_reminder_core.dart';
import 'package:lgroup_task_core/lgroup_task_core.dart';

import '../../data/core_reminder_repository.dart';
import '../../modules/dashboard/application/dashboard_service.dart';
import '../../modules/dashboard/application/reminder_service.dart';
import '../../modules/task/records/task_center_service.dart';
import '../../modules/task/records/task_snapshot_export.dart';
import '../automation/task_scheduler.dart';

/// Flutter 侧的模块 backends：直接调现有 service，与 CLI 读同一份内核/快照。
///
/// 页面仍订阅 service 做实时刷新；这里只把 service 的方法适配成能力执行器，
/// 保证 UI 按钮与 `cap invoke` 走同一个实现。
class FlutterModuleBackends implements ModuleBackends {
  FlutterModuleBackends({
    required this.reminders,
    TaskCenterService? taskCenter,
    DashboardService? dashboard,
    this.automationTasks,
    RunRegistry? runs,
  }) : _taskCenter = taskCenter ?? TaskCenterService.instance,
       _dashboard = dashboard ?? DashboardService.instance,
       _runs = runs ?? RunRegistry.instance;

  final ReminderService? reminders;
  final TaskCenterService _taskCenter;
  final DashboardService _dashboard;
  final RunRegistry _runs;

  /// 计划任务调度器；未注入时退回全局单例（主终端运行时使用）。
  final AutomationTaskScheduler? automationTasks;

  AutomationTaskScheduler get _scheduler =>
      automationTasks ?? AutomationTaskScheduler.instance;

  ReminderService get _requireReminders {
    final service = reminders;
    if (service == null) {
      throw const ModuleBackendException(
        CapabilityErrorCodes.notInstalled,
        '当前宿主没有提醒服务',
      );
    }
    return service;
  }

  @override
  Future<List<Reminder>> listReminders({
    ReminderStatus? status,
    ReminderKind? kind,
    int limit = 50,
  }) async {
    final items = <Reminder>[];
    for (final reminder in _requireReminders.reminders) {
      final core = CoreReminderRepository.toCore(reminder);
      if (status != null && core.status != status) {
        continue;
      }
      if (kind != null && core.kind != kind) {
        continue;
      }
      items.add(core);
      if (items.length >= limit) {
        break;
      }
    }
    return items;
  }

  @override
  Future<Reminder> createReminder(ReminderRequest request) async {
    final reminder = await _requireReminders.addReminder(
      scheduledAt: request.scheduledAt,
      message: request.message,
      remindDaily: request.remindDaily,
      runOn: request.runOn,
      delivery: request.delivery,
    );
    return CoreReminderRepository.toCore(reminder);
  }

  @override
  Future<String?> localDeviceId() async => _requireReminders.deviceId;

  @override
  Future<Reminder> acknowledgeReminder(String id) async {
    final updated = await _requireReminders.markDone(id);
    if (updated == null) {
      throw ModuleBackendException(CapabilityErrorCodes.failed, '找不到提醒：$id');
    }
    return CoreReminderRepository.toCore(updated);
  }

  @override
  Future<bool> cancelReminder(String id) async {
    final service = _requireReminders;
    for (final item in service.reminders) {
      if (item.id != id) {
        continue;
      }
      // 条件提醒的定义归规则编辑器管理，不能用 reminder.cancel 删掉而留下状态。
      if (item.isCondition) {
        throw ModuleBackendException(
          CapabilityErrorCodes.invalidArguments,
          '条件提醒请在千里眼的条件规则里删除',
        );
      }
      await service.removeReminder(id);
      return true;
    }
    return false;
  }

  @override
  Future<TaskSnapshot?> taskSnapshot() async {
    return TaskSnapshot.all(
      _taskCenter.records.map(TaskSnapshotExporter.toEntry),
      limit: 200,
    );
  }

  @override
  Future<AutomationTaskRecord> setTaskEnabled(String id, bool enabled) async {
    final scheduler = _scheduler;
    if (!scheduler.initialized) {
      await scheduler.initialize();
    }
    AutomationTaskRecord? existing;
    for (final record in scheduler.records) {
      if (record.task.id == id) {
        existing = record;
        break;
      }
    }
    if (existing == null) {
      throw ModuleBackendException(CapabilityErrorCodes.failed, '找不到任务：$id');
    }
    await scheduler.upsertTask(existing.task.copyWith(enabled: enabled));
    // upsertTask 可能按当前时间重算 nextRunAt，回读更新后的记录。
    for (final record in scheduler.records) {
      if (record.task.id == id) {
        return record;
      }
    }
    throw ModuleBackendException(
      CapabilityErrorCodes.failed,
      '任务状态更新后读取失败：$id',
    );
  }

  @override
  Future<RunCancelResult> cancelTaskRun({String? runId, String? taskId}) {
    // 只查当前进程（主终端 / Flutter 分身界面进程）的运行登记表。
    return _runs.cancel(runId: runId, definitionId: taskId);
  }

  @override
  Future<DashboardSnapshotDocument?> dashboardSnapshot() async {
    final snapshot = _dashboard.snapshot;
    return DashboardSnapshotDocument(
      generatedAt: DateTime.now(),
      lastRefresh: snapshot.lastRefresh,
      nextRefreshAt: snapshot.nextRefreshAt,
      refreshing: snapshot.refreshing,
      panels: <DashboardPanelInfo>[
        for (final panel in snapshot.panels)
          DashboardPanelInfo(
            id: panel.id,
            title: panel.title,
            description: panel.description,
            group: panel.group,
            ownerId: panel.ownerId,
            priority: panel.priority,
            display: panel.display.name,
            metricIds: panel.metricIds,
            dataSourceId: panel.dataSourceId,
          ),
      ],
      metrics: snapshot.metrics,
      results: snapshot.results,
    );
  }
}
