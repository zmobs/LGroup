/// 任务定义类型：只执行一次，还是按计划重复执行。
///
/// 与任务契约的 `TaskKind`（计划定义 / 执行记录）区分：这里描述定义本身的
/// 触发性质，`TaskKind` 描述快照里一条条目是定义还是执行记录。
enum TaskDefinitionKind { oneShot, scheduled }

/// 任务定义层父类。
///
/// 只描述「做什么、是否启用」，不持有运行态。每次执行由
/// `TaskRun`（运行实例层）承载状态，因此同一个定义可以产生多条运行记录。
abstract class TaskDefinition {
  const TaskDefinition();

  /// 稳定标识；跨模块关联、运行记录归属都按它对齐，不使用列表下标。
  String get id;

  /// 展示名称。
  String get name;

  /// 一次性还是计划任务。
  TaskDefinitionKind get kind;

  /// 关闭后不再触发，但定义仍保留。
  bool get enabled;
}

/// 一次性任务定义：触发一次就结束（快捷入口脚本、备份、提醒触发等）。
///
/// 这类任务没有「下次触发」，因此不持有调度状态；需要重复执行时由触发方
/// 重新发起一次运行。
class OneShotTask extends TaskDefinition {
  const OneShotTask({
    required this.id,
    required this.name,
    this.description = '',
  });

  @override
  final String id;

  @override
  final String name;

  /// 可选的补充说明，例如脚本路径或备份目标。
  final String description;

  @override
  TaskDefinitionKind get kind => TaskDefinitionKind.oneShot;

  /// 一次性任务没有独立的启停开关，随时可以被触发。
  @override
  bool get enabled => true;

  @override
  String toString() => 'OneShotTask($id, $name)';
}

/// 计划任务定义：可以重复触发。
///
/// [nextRunAfter] 是「下次触发」的统一抽象：时点型按日历对齐，间隔型按
/// 现在加间隔；调度器只依赖这个方法，不关心具体触发方式。
abstract class ScheduledTaskDefinition extends TaskDefinition {
  const ScheduledTaskDefinition();

  @override
  TaskDefinitionKind get kind => TaskDefinitionKind.scheduled;

  /// 严格晚于 [from] 的最近一次触发时间。
  DateTime nextRunAfter(DateTime from);
}
