import 'task_entry.dart';
import 'task_scope.dart';

/// 一次任务快照：`tasks.list` / 控制面 `tasks` / 机器人能力共用的唯一形状。
///
/// 计数与裁剪的规则只在这里实现一次，避免主终端与无头 agent 各写一份
/// （旧实现一处用 `take(limit)`、一处用 `removeRange`，两边行为已经不同）。
class TaskSnapshot {
  const TaskSnapshot({
    required this.entries,
    required this.counts,
    required this.generatedAt,
  });

  /// 按 [scope] 过滤并按 [limit] 裁剪后的条目，顺序与传入顺序一致。
  final List<TaskEntry> entries;

  /// 按范围统计的全量数量；即使 [entries] 被 limit 裁剪也保持全量。
  final Map<String, int> counts;

  final DateTime generatedAt;

  /// 从全量条目构造快照：先计数（全量），再过滤，最后裁剪。
  factory TaskSnapshot.fromEntries(
    Iterable<TaskEntry> entries, {
    TaskScope scope = TaskScope.all,
    int limit = 50,
    DateTime? generatedAt,
  }) {
    final all = List<TaskEntry>.unmodifiable(entries);
    final counts = <String, int>{
      for (final value in TaskScope.values)
        value.id: all.where(value.contains).length,
    };
    final selected = limit < 1
        ? const <TaskEntry>[]
        : all.where(scope.contains).take(limit).toList(growable: false);
    return TaskSnapshot(
      entries: selected,
      counts: Map<String, int>.unmodifiable(counts),
      generatedAt: generatedAt ?? DateTime.now(),
    );
  }

  /// 缓存导出用：计数与条目都保留全部 kind（含计划定义），不再按 scope 过滤。
  ///
  /// `tasks.list` / `builtin.tasks.records` 仍按调用方 scope 过滤；这里只负责
  /// 让本机缓存不丢计划定义。
  factory TaskSnapshot.all(
    Iterable<TaskEntry> entries, {
    int limit = 200,
    DateTime? generatedAt,
  }) {
    final all = List<TaskEntry>.unmodifiable(entries);
    final counts = <String, int>{
      for (final value in TaskScope.values)
        value.id: all.where(value.contains).length,
    };
    final selected = limit < 1
        ? const <TaskEntry>[]
        : all.take(limit).toList(growable: false);
    return TaskSnapshot(
      entries: selected,
      counts: Map<String, int>.unmodifiable(counts),
      generatedAt: generatedAt ?? DateTime.now(),
    );
  }

  Map<String, Object?> toJson() {
    return <String, Object?>{
      'generatedAt': generatedAt.toIso8601String(),
      'counts': counts,
      'tasks': [for (final entry in entries) entry.toJson()],
    };
  }

  /// 反解 [toJson] 的形状；坏条目跳过，不因一条记录丢掉整份快照。
  static TaskSnapshot? fromJson(Object? raw) {
    if (raw is! Map) {
      return null;
    }
    final generatedAt = DateTime.tryParse('${raw['generatedAt'] ?? ''}');
    final entries = <TaskEntry>[];
    final rawTasks = raw['tasks'];
    if (rawTasks is List) {
      for (final item in rawTasks) {
        if (item is Map) {
          entries.add(
            TaskEntry.fromJson(<String, dynamic>{
              for (final entry in item.entries) '${entry.key}': entry.value,
            }),
          );
        }
      }
    }
    final counts = <String, int>{};
    final rawCounts = raw['counts'];
    if (rawCounts is Map) {
      for (final entry in rawCounts.entries) {
        final value = entry.value;
        if (value is int) {
          counts['${entry.key}'] = value;
        }
      }
    }
    return TaskSnapshot(
      entries: entries,
      counts: counts,
      generatedAt: generatedAt ?? DateTime.now(),
    );
  }
}
