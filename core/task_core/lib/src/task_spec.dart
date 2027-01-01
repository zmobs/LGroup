import 'task_priority.dart';

/// 同一任务定义再次提交时的处理策略。
enum TaskQueuePolicy {
  /// 总是入队，允许同定义多个实例（按优先级与 FIFO）。
  queue,

  /// 同定义已有排队或运行中实例时跳过本次，返回 skipped 结果。
  skipIfRunning,

  /// 取消同定义已有实例后再入队（如插件音频播放替换上一段）。
  replace,
}

/// 一次耗时任务的提交描述：调用方只声明「要做什么、怎么调度」，
/// 生命周期与台账由 TaskManager 统一托管。
class TaskSpec {
  const TaskSpec({
    required this.label,
    required this.sourceId,
    required this.sourceLabel,
    this.definitionId,
    this.detail = '',
    this.priority = TaskPriority.normal,
    this.lane = 'default',
    this.timeout = const Duration(minutes: 10),
    this.cancelable = false,
    this.queuePolicy = TaskQueuePolicy.queue,
    this.record = true,
    this.initiatorId,
    this.initiatorName,
    this.targetTerminalId,
    this.targetName,
    this.appId,
    this.remoteTaskId,
    this.topicId,
    this.topicName,
  });

  final String label;

  /// 稳定的来源 id（如 `quickTool` / `appBuild` / `plugin`），写台账用。
  final String sourceId;

  /// 来源展示文案。
  final String sourceLabel;

  /// 稳定幂等键（计划任务 id / 快捷入口 id / 插件 runId 等）。
  final String? definitionId;

  /// 初始详情文案（如脚本路径）。
  final String detail;

  final TaskPriority priority;

  /// 资源通道名（`process` / `io` / `cpu` / `device` / `default`），用于通道并发上限。
  final String lane;

  final Duration timeout;

  /// 是否支持从外部中断。
  final bool cancelable;

  final TaskQueuePolicy queuePolicy;

  /// 是否写任务台账与快照；定时扫描类任务设为 false。
  final bool record;

  final String? initiatorId;
  final String? initiatorName;
  final String? targetTerminalId;
  final String? targetName;
  final String? appId;
  final String? remoteTaskId;
  final String? topicId;
  final String? topicName;
}
