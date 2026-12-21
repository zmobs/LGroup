import 'package:dobuilder_task_core/dobuilder_task_core.dart';

/// 分身任务工作台的记录模型。
///
/// 单独放在 `models/` 而不是 `remote_bot_agent.dart`：P3 要把 Flutter 分身从
/// 「自己连 role=agent」收敛成「daemon 执行 + UI 控制台」，控制台读的是控制面
/// 推送的任务快照，不该为了一个展示模型去依赖旧的执行路径实现。
///
/// 数据来源是任务契约（`packages/task_core`）的 `TaskEntry`：这里只保留控制台
/// 需要的展示字段与文案，状态语义直接用契约的 [TaskState]，不再自建一套状态机。
enum AgentTaskStatus { queued, running, success, failed, timeout, canceled }

/// 任务工作台的一条记录。
///
/// 只保留在内存里：分身的任务来自主力端，重启后会由服务端重新下发，
/// 本地无需持久化历史。
class AgentTaskRecord {
  const AgentTaskRecord({
    required this.taskId,
    required this.actionId,
    required this.instruction,
    required this.requesterId,
    required this.status,
    required this.note,
    this.result = '',
    required this.updatedAt,
    required this.retryable,
  });

  /// 用控制面 `tasks` 返回的 task 快照构造（形状见 `TaskEntry.toJson`）。
  ///
  /// 控制台是只读视图：不提供取消/重试（那些要回到 daemon 的审批链路），
  /// 所以 `retryable` 恒为 false。旧 daemon 只发中文 `status` 时，
  /// [TaskEntry.fromJson] 会按标签兜底解析。
  factory AgentTaskRecord.fromControlPlane(Map<String, dynamic> json) {
    final entry = TaskEntry.fromJson(json);
    // actionId 优先，其次用 label：daemon 侧 label 就是动作 id（远程任务兜底）。
    final actionId = entry.sourceId.isNotEmpty
        ? entry.sourceId
        : (entry.label == '远程任务' ? '' : entry.label);
    return AgentTaskRecord(
      taskId: entry.id,
      actionId: actionId,
      instruction: '',
      requesterId: '',
      status: agentTaskStatusFromState(entry.state),
      note: entry.detail,
      updatedAt: entry.finishedAt ?? entry.startedAt ?? DateTime.now(),
      retryable: false,
    );
  }

  final String taskId;

  /// 结构化任务的动作 id；自然语言任务为空串。
  final String actionId;
  final String instruction;
  final String requesterId;
  final AgentTaskStatus status;
  final String note;

  /// 任务终态时的执行结果预览（成功输出，供分身控制台展示）。
  final String result;
  final DateTime updatedAt;

  /// 失败的只读动作可在本机重试；写操作必须回主力端重新派发。
  final bool retryable;

  bool get isTerminal =>
      status == AgentTaskStatus.success ||
      status == AgentTaskStatus.failed ||
      status == AgentTaskStatus.timeout ||
      status == AgentTaskStatus.canceled;

  String get title => actionId.isNotEmpty
      ? actionId
      : instruction.trim().isEmpty
      ? '任务'
      : instruction.trim();
}

/// 契约状态 → 控制台展示状态。
///
/// 控制台文案比契约更口语（排队中 / 执行中 / 已完成），所以保留这一层；
/// 状态语义本身来自契约，不再解析中文标签。内嵌执行与控制面快照都用这一份，
/// 避免两处各写一套 switch。
AgentTaskStatus agentTaskStatusFromState(TaskState state) {
  return switch (state) {
    TaskState.pending => AgentTaskStatus.queued,
    TaskState.starting ||
    TaskState.running ||
    TaskState.stopping => AgentTaskStatus.running,
    TaskState.succeeded => AgentTaskStatus.success,
    // 未执行与失败在控制台都按「没成功」显示。
    TaskState.failed || TaskState.skipped => AgentTaskStatus.failed,
    TaskState.timeout => AgentTaskStatus.timeout,
    TaskState.cancelled => AgentTaskStatus.canceled,
  };
}

/// 线上状态字符串 → 展示状态；认不出来按执行中处理（旧协议缺字段时的兜底）。
AgentTaskStatus agentTaskStatusFromWire(Object? value) {
  final state = TaskState.tryParse(value);
  if (state == null) {
    return AgentTaskStatus.running;
  }
  return agentTaskStatusFromState(state);
}
