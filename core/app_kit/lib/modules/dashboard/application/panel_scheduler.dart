import '../../../models/task_record.dart';
import '../../task/models/task_outcome.dart';
import '../../task/scheduler/scheduled_job.dart';
import '../../task/scheduler/task_schedule.dart';
import '../../task/scheduler/task_scheduler.dart';

/// 把「拉取型面板刷新」接到通用任务调度器上。
///
/// 大盘只声明刷新意图，真正的到点分发与执行记录都由任务模块负责；取消
/// 选中或隐藏面板时调用 [cancel]，对应任务随之移除。
class PanelScheduler {
  PanelScheduler({
    required this.onRefresh,
    TaskScheduler? scheduler,
    this.jobId = defaultJobId,
    this.owner = defaultOwner,
    this.label = '实时面板刷新',
    this.intervalTriggerName = '定时刷新',
  }) : _scheduler = scheduler ?? TaskScheduler.instance;

  static const String defaultJobId = 'dashboard:refresh';
  static const String defaultOwner = 'dashboard.panel';
  static const String manualJobId = 'dashboard:refresh@manual';

  final TaskScheduler _scheduler;
  final String jobId;
  final String owner;
  final String label;
  final String intervalTriggerName;

  /// 触发一次刷新，[trigger] 是写进执行记录的文案（定时/手动/面板设置…）。
  final Future<TaskOutcome> Function(String trigger) onRefresh;

  bool get isScheduled => _scheduler.jobs.any((job) => job.id == jobId);

  DateTime? get nextRunAt => _scheduler.nextRunAtOf(jobId);

  /// 注册/更新周期刷新任务；间隔不变时保留原来的下次触发时间。
  void schedule({required Duration interval}) {
    if (interval <= Duration.zero) {
      throw ArgumentError.value(interval, 'interval', '刷新间隔必须大于 0');
    }
    _scheduler.register(
      ScheduledJob(
        id: jobId,
        owner: owner,
        label: label,
        schedule: TaskSchedule.interval(interval),
        source: TaskRecordSource.dashboardRefresh,
        // 某个数据源慢时不能把到点提醒堵在队列后面。
        concurrent: true,
        onRun: () => onRefresh(intervalTriggerName),
      ),
    );
  }

  void cancel() {
    _scheduler.unregister(jobId);
  }

  /// 立即刷新一次。
  ///
  /// 已注册周期任务时直接复用；否则临时注册一条一次性任务再立即执行，
  /// 这样执行记录仍然由任务调度器统一写入，大盘不直接碰任务中心。
  Future<TaskOutcome?> runOnce(String trigger) async {
    if (isScheduled) {
      return _scheduler.runNow(jobId);
    }
    _scheduler.register(
      ScheduledJob(
        id: manualJobId,
        owner: owner,
        label: label,
        schedule: TaskSchedule.oneShot(DateTime.now()),
        source: TaskRecordSource.dashboardRefresh,
        onRun: () => onRefresh(trigger),
      ),
    );
    try {
      return await _scheduler.runNow(manualJobId);
    } finally {
      _scheduler.unregister(manualJobId);
    }
  }
}
