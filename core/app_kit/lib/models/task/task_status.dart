import 'package:lgroup_task_core/lgroup_task_core.dart';

/// 任务生命周期状态。
///
/// 覆盖「待开始 → 启动中 → 运行中 → 正在退出 → 已退出」的完整过程。
/// 一次性任务与计划任务的每次执行共用这一套状态，任务中心、任务页和调度器
/// 不再各自维护一套相似但不等价的枚举。
///
/// - [pending]：已提交、在队列中等待启动；`TaskManager.submit` 会先写入
///   pending 记录，真正开始执行后再迁移到 starting / running。它不属于
///   [isActive]，但仍在进行中分区且可被取消。
/// - [starting]：已触发，正在准备执行环境（创建进程 / 装配权限）。
/// - [running]：正在执行。
/// - [stopping]：已请求停止，等待资源释放。
/// - [succeeded] / [failed] / [cancelled]：已退出的三种终态。
/// - [timeout]：执行超时，按失败展示但单独区分。
/// - [skipped]：到达触发点但未执行（例如应用没开、条件不满足）。
enum TaskStatus {
  pending,
  starting,
  running,
  stopping,
  succeeded,
  failed,
  cancelled,
  skipped,
  timeout,
}

/// 任务界面的分区：把 [TaskStatus] 聚合成「进行中 / 已完成」两段。
///
/// 归属完全由 [TaskStatusX] 的 [isFinished] 推出，两桶互斥且覆盖全部状态。
/// 任务页分组、计数、筛选都读它，避免各处重复写判定而发生语义漂移。
/// 「计划中」不再作为任务中心分区：将来要执行的事由「计划任务」定义视图呈现，
/// 提醒的待触发与待确认归提醒中心；[TaskStatus.pending] 若出现在旧数据里归入
/// 「进行中」（未结束）。
enum TaskBucket { active, finished }

extension TaskStatusX on TaskStatus {
  /// 界面分区归属。
  TaskBucket get bucket => isFinished ? TaskBucket.finished : TaskBucket.active;

  /// 已经进入执行流程（启动中 / 运行中 / 正在退出），不含排队中的 pending。
  ///
  /// 界面上 pending 也显示为「进行中」，但它尚未占用执行槽位；判断能否取消
  /// 需同时覆盖 pending（见 TaskManager.isRecordCancelable）。
  bool get isActive =>
      this == TaskStatus.starting ||
      this == TaskStatus.running ||
      this == TaskStatus.stopping;

  /// 已经结束，状态不会再变化。
  bool get isFinished => !isActive && this != TaskStatus.pending;

  bool get isSucceeded => this == TaskStatus.succeeded;

  /// 界面展示文案；文案真源在任务契约 [TaskState.label]，避免两处各写一份。
  String get label => taskState.label;

  /// 落盘标识；[TaskStatus.succeeded] 兼容旧数据里的 `success`。
  String get storageName => this == TaskStatus.succeeded ? 'success' : name;

  /// 从历史记录还原，未知值按 [TaskStatus.running] 处理（旧数据没有新状态）。
  static TaskStatus fromStorage(Object? value) {
    return switch (value) {
      'pending' => TaskStatus.pending,
      'starting' => TaskStatus.starting,
      'running' => TaskStatus.running,
      'stopping' => TaskStatus.stopping,
      'success' || 'succeeded' => TaskStatus.succeeded,
      'failed' => TaskStatus.failed,
      'cancelled' => TaskStatus.cancelled,
      'skipped' => TaskStatus.skipped,
      'timeout' => TaskStatus.timeout,
      _ => TaskStatus.running,
    };
  }
}

extension TaskBucketX on TaskBucket {
  /// 分区界面展示文案。
  String get label => switch (this) {
    TaskBucket.active => '进行中',
    TaskBucket.finished => '已完成',
  };

  /// 某状态是否归属本分区。
  bool contains(TaskStatus status) => status.bucket == this;
}

/// 本机状态 → 任务契约状态。
///
/// [TaskStatus] 仍是应用内的权威状态机（写库、流转）；契约 [TaskState] 是给
/// CLI / 机器人 / 分身读的稳定形状。switch 不带默认分支：任一枚举新增取值都会
/// 在这里编译失败，逼迫两边一起改。
extension TaskStatusContractX on TaskStatus {
  TaskState get taskState => switch (this) {
    TaskStatus.pending => TaskState.pending,
    TaskStatus.starting => TaskState.starting,
    TaskStatus.running => TaskState.running,
    TaskStatus.stopping => TaskState.stopping,
    TaskStatus.succeeded => TaskState.succeeded,
    TaskStatus.failed => TaskState.failed,
    TaskStatus.cancelled => TaskState.cancelled,
    TaskStatus.skipped => TaskState.skipped,
    TaskStatus.timeout => TaskState.timeout,
  };
}
