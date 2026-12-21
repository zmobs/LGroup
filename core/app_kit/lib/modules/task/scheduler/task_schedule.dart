/// 调度方式：一次性到点触发，或按固定间隔重复触发。
enum TaskScheduleKind { oneShot, interval }

class TaskSchedule {
  const TaskSchedule.oneShot(DateTime this.runAt)
    : kind = TaskScheduleKind.oneShot,
      interval = null;

  const TaskSchedule.interval(Duration this.interval)
    : kind = TaskScheduleKind.interval,
      runAt = null;

  final TaskScheduleKind kind;

  /// 一次性任务的触发时刻。
  final DateTime? runAt;

  /// 周期任务的触发间隔。
  final Duration? interval;
}
