import 'package:lgroup_task_core/lgroup_task_core.dart';

import 'task_context.dart';

/// 一条待执行的托管任务。
class TaskSubmission {
  const TaskSubmission({
    required this.spec,
    required this.work,
    this.onCancel,
    this.runId,
  });

  final TaskSpec spec;

  /// 调用方指定的运行 id（如复用 ScriptRun.id）；为空由管理器生成。
  final String? runId;

  /// 实际执行体；返回终态结果，进度/产物通过 [TaskExecutionContext] 上报。
  final Future<TaskOutcome> Function(TaskExecutionContext context) work;

  /// 取消/超时时管理器先调用它让驱动停手，再等待 work 收尾。
  final Future<void> Function()? onCancel;
}

/// 提交后返回的运行句柄：看状态、等终态、或按 runId 取消。
class TaskRunHandle {
  TaskRunHandle({
    required this.runId,
    required this.recordId,
    required this.spec,
    required this.done,
    required this.onCancelRequest,
  });

  final String runId;
  final String? recordId;
  final TaskSpec spec;
  final Future<TaskOutcome> done;
  final Future<RunCancelResult> Function() onCancelRequest;

  Future<RunCancelResult> cancel() => onCancelRequest();
}

/// 队列并发配置。
class TaskQueuePolicyConfig {
  const TaskQueuePolicyConfig({
    this.maxConcurrent = 3,
    this.laneLimits = const <String, int>{
      'process': 4,
      'io': 1,
      'cpu': 1,
      'device': 1,
      'default': 2,
    },
    this.timeoutGrace = const Duration(seconds: 5),
  });

  /// 全局同时运行上限。
  final int maxConcurrent;

  /// 各资源通道的同时运行上限；未知通道取 `default`，未配置 default 时不额外限制。
  final Map<String, int> laneLimits;

  /// 超时/取消后等待驱动收尾的宽限期，超过后强制收口释放通道。
  final Duration timeoutGrace;

  int limitForLane(String lane) {
    final direct = laneLimits[lane];
    if (direct != null && direct > 0) {
      return direct;
    }
    final fallback = laneLimits['default'];
    if (fallback != null && fallback > 0) {
      return fallback;
    }
    return 1 << 30;
  }
}
