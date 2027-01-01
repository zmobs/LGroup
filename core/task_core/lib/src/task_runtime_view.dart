import 'task_spec.dart';
import 'task_state.dart';

/// 任务运行时的只读视图：队列、任务页、快照导出与能力层共用。
class TaskRunView {
  const TaskRunView({
    required this.runId,
    required this.spec,
    required this.state,
    this.recordId,
    this.detail = '',
    this.progressCompleted,
    this.progressTotal,
    this.queuedAt,
    this.startedAt,
    this.finishedAt,
    this.cancelable = false,
    this.artifactPath,
    this.logPath,
  });

  final String runId;

  /// 对应的任务台账记录 id；`record=false` 时为空。
  final String? recordId;

  final TaskSpec spec;
  final TaskState state;
  final String detail;

  final int? progressCompleted;
  final int? progressTotal;

  final DateTime? queuedAt;
  final DateTime? startedAt;
  final DateTime? finishedAt;

  /// 当前阶段能否取消（排队中或运行中且可中断）。
  final bool cancelable;

  final String? artifactPath;
  final String? logPath;

  String get definitionId => spec.definitionId ?? '';

  double? get progressFraction {
    final total = progressTotal;
    final completed = progressCompleted;
    if (total == null || total <= 0 || completed == null || completed < 0) {
      return null;
    }
    return (completed / total).clamp(0.0, 1.0);
  }
}
