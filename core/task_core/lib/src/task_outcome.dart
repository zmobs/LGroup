/// 一次任务执行的结果；管理器与调度器据此收口状态。
class TaskOutcome {
  const TaskOutcome.succeeded({this.detail = ''})
    : status = TaskOutcomeStatus.succeeded;

  const TaskOutcome.skipped({this.detail = ''})
    : status = TaskOutcomeStatus.skipped;

  const TaskOutcome.failed({this.detail = ''})
    : status = TaskOutcomeStatus.failed;

  const TaskOutcome.cancelled({this.detail = ''})
    : status = TaskOutcomeStatus.cancelled;

  const TaskOutcome.timeout({this.detail = ''})
    : status = TaskOutcomeStatus.timeout;

  final TaskOutcomeStatus status;
  final String detail;

  bool get isSucceeded => status == TaskOutcomeStatus.succeeded;
  bool get isSkipped => status == TaskOutcomeStatus.skipped;
  bool get isFailed => status == TaskOutcomeStatus.failed;
  bool get isCancelled => status == TaskOutcomeStatus.cancelled;
  bool get isTimeout => status == TaskOutcomeStatus.timeout;
}

enum TaskOutcomeStatus { succeeded, skipped, failed, cancelled, timeout }
