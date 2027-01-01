import 'package:lgroup_task_core/lgroup_task_core.dart';

import '../../../models/task_record.dart';
import 'task_precondition.dart';
import 'task_schedule.dart';

/// 注册到通用调度器的一条任务。
///
/// [id] 必须全局唯一且稳定；业务模块按这个 id 重新注册、取消或立即执行。
/// [owner] 用于诊断与执行记录归类，不参与触发逻辑。
class ScheduledJob {
  const ScheduledJob({
    required this.id,
    required this.owner,
    required this.label,
    required this.schedule,
    required this.onRun,
    this.source,
    this.timeout = const Duration(minutes: 2),
    this.record = true,
    this.concurrent = false,
    this.precondition,
    this.deferWhenUnmet = false,
    this.deferDeadline,
    this.onDeferredExpired,
    this.priority = TaskPriority.normal,
    this.lane = 'default',
  });

  final String id;
  final String owner;
  final String label;
  final TaskSchedule schedule;
  final Future<TaskOutcome> Function() onRun;

  /// 执行记录来源；未指定时按 [owner] 生成自定义来源。
  final TaskRecordSource? source;

  /// 单次执行上限。超时按失败收口，避免一个慢任务把整个分发队列卡住。
  final Duration timeout;

  /// 是否写任务中心记录。定时扫描类任务（备份/自动化轮询）设为 false，
  /// 避免每 30 秒刷一条无意义记录。
  final bool record;

  /// 是否与同轮其它任务并行执行。长任务（备份同步、自动化脚本）设为 true，
  /// 避免它们阻塞到点提醒。
  final bool concurrent;

  /// 前置条件；为空表示无条件。到点不满足时按 [deferWhenUnmet] 处理。
  final TaskPrecondition? precondition;

  /// 前置条件不满足时是否保留为延迟任务，等指标满足后再补跑。
  ///
  /// false（默认）沿用旧行为：到点直接写跳过记录。
  final bool deferWhenUnmet;

  /// 延迟补跑的绝对截止时刻；缺省为到点时刻 + 24 小时。
  /// 超过截止时刻仍未满足前置条件则按过期跳过收口。
  final DateTime? deferDeadline;

  /// 延迟任务过期时的回调（例如业务方标记该时点已处理、补写跳过记录）。
  /// 在 [record] 为 true 时调度器仍会先写一条通用的过期跳过记录。
  final Future<void> Function()? onDeferredExpired;

  /// 投递到 [TaskManager] 队列时的优先级。
  final TaskPriority priority;

  /// 投递到 [TaskManager] 队列时的资源通道。
  final String lane;
}
