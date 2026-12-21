import 'dart:io';

import 'package:dobuilder_module_core/dobuilder_module_core.dart';
import 'package:dobuilder_task_core/dobuilder_task_core.dart';

import '../../../models/task_record.dart';

/// 把任务中心记录导出成 CLI 可读的 `tasks/snapshot.json`。
///
/// 写盘失败绝不阻塞任务本身：调用方只记录 warn。CLI 只读这份快照，写操作、
/// SQLite 与调度仍归主力端，避免把 sqflite 拖进无头 agent。
class TaskSnapshotExporter {
  TaskSnapshotExporter(Directory dataDirectory)
    : _store = ModuleSnapshotStore(dataDirectory);

  final ModuleSnapshotStore _store;

  Future<void> write(List<TaskRecord> records) async {
    final snapshot = TaskSnapshot.all(records.map(toEntry), limit: 200);
    await _store.write('tasks', <String, Object?>{
      'version': 1,
      'generatedAt': snapshot.generatedAt.toIso8601String(),
      'snapshot': snapshot.toJson(),
    });
  }

  /// 单条记录 → 任务契约条目。
  ///
  /// `pending` 仍视为计划中的一次执行（契约 kind=schedule），这样 CLI 的
  /// `scope=planned` 能看到「待开始」记录。`cancelable` 取决于本进程登记表里
  /// 是否有这条运行的中断回调：别的宿主进程跑的、或不支持中断的都返回 false。
  static TaskEntry toEntry(TaskRecord record) {
    final runId = record.runId;
    final canCancel =
        record.isRunning &&
        runId != null &&
        RunRegistry.instance.canCancel(runId);
    return TaskEntry(
      id: record.id,
      kind: record.status == TaskStatus.pending
          ? TaskKind.schedule
          : TaskKind.record,
      state: record.status.taskState,
      source: record.source.label,
      sourceId: record.source.id,
      label: record.label,
      detail: record.detail,
      progressCompleted: record.progressCompleted,
      progressTotal: record.progressTotal,
      startedAt: record.startedAt,
      finishedAt: record.finishedAt,
      runId: record.runId,
      cancelable: canCancel,
    );
  }
}
