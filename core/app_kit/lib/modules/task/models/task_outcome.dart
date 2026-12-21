/// 一次任务分发的结果；调度器据此写执行记录。
enum TaskOutcomeStatus { succeeded, skipped, failed }

class TaskOutcome {
  const TaskOutcome.succeeded({this.detail = ''})
    : status = TaskOutcomeStatus.succeeded;

  const TaskOutcome.skipped({this.detail = ''})
    : status = TaskOutcomeStatus.skipped;

  const TaskOutcome.failed({this.detail = ''})
    : status = TaskOutcomeStatus.failed;

  final TaskOutcomeStatus status;
  final String detail;

  bool get isSucceeded => status == TaskOutcomeStatus.succeeded;
  bool get isSkipped => status == TaskOutcomeStatus.skipped;
  bool get isFailed => status == TaskOutcomeStatus.failed;
}
