import 'task_entry.dart';

/// 任务快照的查询范围，`tasks.list` 的 `scope` 参数就是这里的 id。
enum TaskScope {
  /// 未结束的执行记录（含还没开始的 [pending]）。
  ///
  /// 语义是「现在还没跑完的」，不只是「正在跑的」：无头 agent 入队即记录，
  /// 若把 pending 排除在外，CLI 问「在跑什么」时会漏掉排队中的任务。
  running,

  /// 计划定义（提醒、计划任务、定时备份）。
  planned,

  /// 已结束的执行记录。
  finished,

  /// 全部执行记录，不含计划定义（保持旧 `tasks.list` 语义）。
  all;

  String get id => name;

  /// 解析 scope；认不出来按 [all] 处理（旧行为）。
  static TaskScope fromId(Object? value) {
    if (value is! String) {
      return TaskScope.all;
    }
    final id = value.trim().toLowerCase();
    for (final scope in TaskScope.values) {
      if (scope.id == id) {
        return scope;
      }
    }
    return TaskScope.all;
  }

  bool contains(TaskEntry entry) {
    return switch (this) {
      TaskScope.all => !entry.isPlanned,
      TaskScope.running => !entry.isPlanned && !entry.state.isFinished,
      TaskScope.finished => !entry.isPlanned && entry.state.isFinished,
      TaskScope.planned => entry.isPlanned,
    };
  }
}
