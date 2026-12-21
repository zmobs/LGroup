import 'package:dobuilder_reminder_core/dobuilder_reminder_core.dart';
import 'package:dobuilder_task_core/dobuilder_task_core.dart';

import 'dashboard_snapshot.dart';

/// 模块能力执行失败：带稳定错误码，由描述符映射成 `CapabilityResult`。
class ModuleBackendException implements Exception {
  const ModuleBackendException(this.code, this.message);

  final String code;
  final String message;

  @override
  String toString() => message;
}

/// 三个内置模块的数据访问面。
///
/// agent 用文件/提醒库实现，Flutter 用现有 service 实现；能力描述符只依赖这个
/// 接口，因此两边执行的是同一套参数校验与错误码。
abstract class ModuleBackends {
  Future<List<Reminder>> listReminders({
    ReminderStatus? status,
    ReminderKind? kind,
    int limit = 50,
  });

  Future<Reminder> createReminder(ReminderRequest request);

  /// 本机设备标识（`dev_<hex>`）；读不到返回 null。
  ///
  /// 新建提醒时用作默认 `runOn` 绑定：缺省只让创建它的这台设备触发。
  Future<String?> localDeviceId();

  Future<Reminder> acknowledgeReminder(String id);

  Future<bool> cancelReminder(String id);

  /// 任务中心快照；没有数据时返回 null（CLI 会给出可读提示）。
  Future<TaskSnapshot?> taskSnapshot();

  /// 停用 / 启用本机的一条计划任务定义，返回更新后的记录。
  ///
  /// 只改本机 `automation_tasks.json`：停用清空 `nextRunAt`，启用按当前时间
  /// 重算（不补跑）。找不到定义抛 [ModuleBackendException]。
  Future<AutomationTaskRecord> setTaskEnabled(String id, bool enabled);

  /// 取消本机登记表里正在运行的一个实例。
  ///
  /// `runId` 精确指定，或 `taskId` 按任务定义查唯一运行；只查本进程，别的
  /// 设备 / 别的宿主进程里跑的运行查不到，返回 `notFound`。
  Future<RunCancelResult> cancelTaskRun({String? runId, String? taskId});

  /// 数据大盘快照；没有数据时返回 null。
  Future<DashboardSnapshotDocument?> dashboardSnapshot();
}
