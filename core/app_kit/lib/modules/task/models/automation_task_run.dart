import 'package:dobuilder_task_core/dobuilder_task_core.dart';

import 'task_run.dart';
import '../../../models/task/task_status.dart';

/// 一次计划任务的执行实例：在 QuickJS 引擎里跑任务脚本。
///
/// 引擎本身没有可中断的进程句柄，超时由引擎控制，因此 [stop] 不做事；
/// 状态由执行器在关键节点推进（启动 → 运行中 → 成功/失败）。
class AutomationTaskRun extends TaskRun {
  AutomationTaskRun({
    required super.id,
    required super.label,
    required super.startedAt,
    required this.task,
  }) : super(definition: task, initialStatus: TaskStatus.starting);

  final AutomationTask task;

  void markRunning() {
    setStatus(TaskStatus.running);
  }

  void markSucceeded([String? detail]) {
    setStatus(TaskStatus.succeeded, detail: detail);
  }

  void markFailed([String? detail]) {
    setStatus(TaskStatus.failed, detail: detail);
  }

  @override
  Future<void> stop() async {
    // QuickJS 执行是同步等待结果，没有外部可中断句柄。
  }
}
