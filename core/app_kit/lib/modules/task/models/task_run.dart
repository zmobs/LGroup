import 'package:flutter/foundation.dart';

import 'package:lgroup_task_core/lgroup_task_core.dart';

import '../../../models/task/task_status.dart';

/// 运行实例层父类：一条任务的这一次执行。
///
/// 定义层回答「做什么」，运行实例回答「这次跑到哪了」。一次性任务（脚本、
/// 备份、提醒）和计划任务的每次触发都继承这个类，共用同一套状态机，任务
/// 中心和任务页不再各认各的状态。
abstract class TaskRun extends ChangeNotifier {
  TaskRun({
    required this.id,
    required this.label,
    required this.startedAt,
    this.definition,
    TaskStatus initialStatus = TaskStatus.starting,
  }) : _status = initialStatus;

  /// 本次运行的稳定标识；任务记录通过它反查运行实例。
  final String id;

  final String label;

  final DateTime startedAt;

  /// 产生这次运行的定义；系统内部动作（备份、实时刷新）可以为空。
  final TaskDefinition? definition;

  TaskStatus _status;
  DateTime? _finishedAt;
  int? _progressCompleted;
  int? _progressTotal;
  String _detail = '';

  TaskStatus get status => _status;

  /// 进入终态的时间；未结束时为空。
  DateTime? get finishedAt => _finishedAt;

  int? get progressCompleted => _progressCompleted;
  int? get progressTotal => _progressTotal;

  /// 最近一次补充说明（退出码、错误原因等）。
  String get detail => _detail;

  bool get isActive => _status.isActive;
  bool get isFinished => _status.isFinished;

  /// 输出快照；脚本类运行会覆盖成完整 stdout/stderr。
  String get output => '';

  /// 是否支持从外部中断（结束进程 / 取消远程构建等）；默认不支持。
  bool get cancelable => false;

  /// 0~1 的进度比例；没有可用进度时返回 null。
  double? get progressFraction {
    final total = _progressTotal;
    final completed = _progressCompleted;
    if (total == null || total <= 0 || completed == null || completed < 0) {
      return null;
    }
    return (completed / total).clamp(0.0, 1.0);
  }

  /// 允许的状态迁移。
  ///
  /// 终态不再接受任何迁移；[TaskStatus.pending] 可以直接进入运行中，兼容
  /// 那些一创建就已经在执行的内部任务。
  static const Map<TaskStatus, Set<TaskStatus>> _allowedTransitions =
      <TaskStatus, Set<TaskStatus>>{
        TaskStatus.pending: <TaskStatus>{
          TaskStatus.starting,
          TaskStatus.running,
          TaskStatus.stopping,
          TaskStatus.skipped,
          TaskStatus.cancelled,
          TaskStatus.timeout,
        },
        TaskStatus.starting: <TaskStatus>{
          TaskStatus.running,
          TaskStatus.stopping,
          TaskStatus.succeeded,
          TaskStatus.failed,
          TaskStatus.cancelled,
          TaskStatus.timeout,
        },
        TaskStatus.running: <TaskStatus>{
          TaskStatus.stopping,
          TaskStatus.succeeded,
          TaskStatus.failed,
          TaskStatus.cancelled,
          TaskStatus.timeout,
        },
        TaskStatus.stopping: <TaskStatus>{
          TaskStatus.succeeded,
          TaskStatus.failed,
          TaskStatus.cancelled,
          TaskStatus.timeout,
        },
      };

  bool canTransitionTo(TaskStatus next) {
    return _allowedTransitions[_status]?.contains(next) ?? false;
  }

  /// 迁移状态；非法迁移返回 false 而不是抛异常，调用方可能来自异步回调。
  @protected
  bool setStatus(TaskStatus next, {String? detail}) {
    if (!canTransitionTo(next)) {
      return false;
    }
    _status = next;
    if (detail != null) {
      _detail = detail;
    }
    if (next.isFinished) {
      _finishedAt = DateTime.now();
    }
    notifyListeners();
    return true;
  }

  /// 更新长任务进度；只对进行中的运行生效。
  @protected
  void reportProgress({
    required int completed,
    required int total,
    String? detail,
  }) {
    if (!isActive) {
      return;
    }
    _progressCompleted = completed;
    _progressTotal = total;
    if (detail != null && detail.isNotEmpty) {
      _detail = detail;
    }
    notifyListeners();
  }

  /// 补充说明；不改变状态。
  @protected
  void setDetail(String value) {
    _detail = value;
    notifyListeners();
  }

  /// 请求停止并释放资源；子类按自身机制实现（杀进程、取消引擎等）。
  Future<void> stop();

  @override
  String toString() => 'TaskRun($id, $label, ${_status.name})';
}
