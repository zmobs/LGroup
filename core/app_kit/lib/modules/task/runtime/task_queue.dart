import 'package:lgroup_task_core/lgroup_task_core.dart';

import 'task_submission.dart';

/// 队列里的一条待执行项。
class TaskQueueEntry {
  const TaskQueueEntry({
    required this.runId,
    required this.submission,
    required this.sequence,
    required this.queuedAt,
  });

  final String runId;
  final TaskSubmission submission;
  final int sequence;
  final DateTime queuedAt;

  TaskSpec get spec => submission.spec;
}

/// 优先级队列：优先级高者在前，同级按入队序号 FIFO。
///
/// 不做抢占；通道/全局并发额度由管理器在取出时判断。
class TaskQueue {
  final List<TaskQueueEntry> _entries = <TaskQueueEntry>[];

  bool get isEmpty => _entries.isEmpty;

  int get length => _entries.length;

  List<TaskQueueEntry> get entries => List.unmodifiable(_entries);

  void add(TaskQueueEntry entry) {
    _entries.add(entry);
  }

  bool remove(String runId) {
    final before = _entries.length;
    _entries.removeWhere((entry) => entry.runId == runId);
    return _entries.length != before;
  }

  bool contains(String runId) => _entries.any((entry) => entry.runId == runId);

  /// 按优先级与入队顺序排序后的快照。
  List<TaskQueueEntry> ordered() {
    final sorted = List<TaskQueueEntry>.of(_entries);
    sorted.sort((a, b) {
      final byPriority = b.spec.priority.weight.compareTo(
        a.spec.priority.weight,
      );
      if (byPriority != 0) {
        return byPriority;
      }
      return a.sequence.compareTo(b.sequence);
    });
    return sorted;
  }

  /// 取满足 [accept] 的最高优先级项并移出队列；没有则返回 null。
  TaskQueueEntry? takeFirstWhere(bool Function(TaskQueueEntry entry) accept) {
    for (final entry in ordered()) {
      if (!accept(entry)) {
        continue;
      }
      _entries.remove(entry);
      return entry;
    }
    return null;
  }

  void clear() {
    _entries.clear();
  }
}
