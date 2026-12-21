import 'dart:async';

import 'package:dobuilder_task_core/dobuilder_task_core.dart';

import 'protocol.dart';

/// 无头 Agent 最近接到的任务，供 `tasks.list` 与控制面 (`tasks` /
/// `events.subscribe`) 查询。
///
/// 状态与 JSON 形状来自任务契约（`packages/task_core`），与主终端同构：
/// 控制台、机器人、CLI 读的是同一份字段。无头端没有计划定义，记录全是
/// [TaskKind.record]；只放内存，重启后由服务端重新下发。
class AgentTaskFeed {
  AgentTaskFeed({this.maxRecords = 50, DateTime Function()? clock})
    : _clock = clock ?? DateTime.now;

  final int maxRecords;
  final DateTime Function() _clock;
  final List<TaskEntry> _records = <TaskEntry>[];

  /// 任务状态变化流：控制面 `events.subscribe` 靠它推送，界面免轮询。
  final StreamController<TaskEntry> _updates =
      StreamController<TaskEntry>.broadcast();

  /// 每次 [record] 之后吐出一条最新记录（同一 taskId 会多次出现）。
  Stream<TaskEntry> get updates => _updates.stream;

  /// 当前记录，最新的在前。
  List<TaskEntry> get records => List<TaskEntry>.unmodifiable(_records);

  /// 写入或更新一条记录；同一个 taskId 始终只有一条。
  void record(AgentTask task, {required TaskState state, String note = ''}) {
    final now = _clock();
    final index = _records.indexWhere((item) => item.id == task.taskId);
    final existing = index >= 0 ? _records[index] : null;
    final entry = TaskEntry(
      id: task.taskId,
      kind: TaskKind.record,
      state: state,
      // 来源文案保持旧值，机器人侧按 sourceId 判断更稳。
      source: existing?.source ?? '云端任务',
      sourceId: task.actionId.isNotEmpty
          ? task.actionId
          : existing?.sourceId ?? '',
      label: task.actionId.isEmpty ? existing?.label ?? '远程任务' : task.actionId,
      detail: note.isNotEmpty ? note : existing?.detail ?? '',
      startedAt: existing?.startedAt ?? now,
      finishedAt: state.isFinished ? now : null,
    );
    if (index >= 0) {
      _records[index] = entry;
    } else {
      _records.insert(0, entry);
      if (_records.length > maxRecords) {
        _records.removeRange(maxRecords, _records.length);
      }
    }
    _emit(entry);
  }

  void _emit(TaskEntry record) {
    if (!_updates.isClosed) {
      _updates.add(record);
    }
  }

  /// 与主终端 `tasks.list` 同一套 scope 语义；无头端的 planned 恒为空。
  TaskSnapshot snapshot({String scope = 'all', int limit = 20}) {
    return TaskSnapshot.fromEntries(
      _records,
      scope: TaskScope.fromId(scope),
      limit: limit,
      generatedAt: _clock(),
    );
  }

  void clear() => _records.clear();

  /// 释放推送流；serve 退出时调用。
  Future<void> dispose() async {
    await _updates.close();
  }
}
