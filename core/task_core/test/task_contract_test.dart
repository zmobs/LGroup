import 'package:dobuilder_task_core/dobuilder_task_core.dart';
import 'package:test/test.dart';

TaskEntry _record({
  String id = 'task_1',
  TaskState state = TaskState.running,
  String source = '快捷入口',
  String sourceId = 'quickTool',
  String label = '打包',
}) {
  return TaskEntry(
    id: id,
    kind: TaskKind.record,
    state: state,
    source: source,
    sourceId: sourceId,
    label: label,
    detail: '出包中',
    progressCompleted: 1,
    progressTotal: 4,
    startedAt: DateTime.utc(2026, 12, 14, 12),
    runId: 'run_1',
  );
}

TaskEntry _schedule({
  String id = 'reminder_1',
  TaskState state = TaskState.pending,
}) {
  return TaskEntry(
    id: id,
    kind: TaskKind.schedule,
    state: state,
    source: '提醒',
    sourceId: 'reminder',
    label: '写日记',
    triggerAt: DateTime.utc(2026, 12, 15, 1),
    triggerDescription: '每天 09:00',
  );
}

void main() {
  test('状态 id 稳定且唯一，进度/终态判定集中在这里', () {
    final ids = TaskState.values.map((state) => state.id).toList();
    expect(ids.toSet().length, ids.length);
    expect(
      ids,
      containsAll(<String>['pending', 'running', 'succeeded', 'failed']),
    );
    // 落盘 id 不能改：旧版写的是 `success`，新契约固定 `succeeded`。
    expect(TaskState.succeeded.id, 'succeeded');
    expect(TaskState.cancelled.id, 'cancelled');
    for (final state in TaskState.values) {
      expect(state.label, isNotEmpty);
    }
    expect(TaskState.timeout.isFinished, isTrue);
    expect(TaskState.timeout.isFailure, isTrue);
    expect(TaskState.failed.isFailure, isTrue);
    expect(TaskState.succeeded.isSuccess, isTrue);
    expect(TaskState.pending.isFinished, isFalse);
    expect(TaskState.stopping.isActive, isTrue);
  });

  test('TaskEntry 的 JSON 字段集合是契约，增删要同步这里和文档', () {
    expect(_record().toJson().keys.toSet(), <String>{
      'id',
      'kind',
      'state',
      'stateLabel',
      'source',
      'sourceId',
      'label',
      'detail',
      'triggerAt',
      'triggerDescription',
      'progressCompleted',
      'progressTotal',
      'startedAt',
      'finishedAt',
      'runId',
      'cancelable',
    });
    final json = _record().toJson();
    // 机器判断读 state（稳定 id），中文只在 stateLabel。
    expect(json['state'], 'running');
    expect(json['stateLabel'], '运行中');
    expect(json.containsKey('status'), isFalse);
    expect(json.containsKey('owner'), isFalse);
  });

  test('JSON 往返不丢字段', () {
    final source = _record(state: TaskState.succeeded);
    final restored = TaskEntry.fromJson(
      Map<String, dynamic>.from(source.toJson()),
    );
    expect(restored.toJson(), source.toJson());
    expect(restored.progressFraction, closeTo(0.25, 1e-9));
  });

  test('兼容旧形状：status 中文标签与 owner 魔法字符串', () {
    final legacy = TaskEntry.fromJson(<String, dynamic>{
      'id': 'tsk_1',
      'source': '云端任务',
      'sourceId': 'tasks.list',
      'label': 'tasks.list',
      'status': '成功',
      'owner': 'taskCenter',
      'detail': '完成',
      'finishedAt': '2026-12-14T12:00:00.000Z',
    });
    expect(legacy.state, TaskState.succeeded);
    expect(legacy.kind, TaskKind.record);
    expect(legacy.finishedAt, DateTime.utc(2026, 12, 14, 12));

    final planned = TaskEntry.fromJson(<String, dynamic>{
      'id': 'autoBackup',
      'status': '待开始',
      'owner': 'autoBackup',
    });
    expect(planned.state, TaskState.pending);
    expect(planned.kind, TaskKind.schedule);
    expect(planned.isPlanned, isTrue);

    // 认不出来的状态落到 pending：不谎报成功，也不谎报失败。
    final unknown = TaskEntry.fromJson(<String, dynamic>{'status': '???'});
    expect(unknown.state, TaskState.pending);
  });

  test('快照先全量计数再裁剪，running 含待开始，planning 只含计划定义', () {
    final entries = <TaskEntry>[
      _record(id: 'a', state: TaskState.running),
      _record(id: 'b', state: TaskState.pending),
      _record(id: 'c', state: TaskState.succeeded),
      _record(id: 'd', state: TaskState.timeout),
      _schedule(id: 's1'),
      _schedule(id: 's2'),
    ];

    final all = TaskSnapshot.fromEntries(
      entries,
      generatedAt: DateTime.utc(2026),
    );
    expect(all.counts, <String, int>{
      'running': 2, // 未结束的执行记录：pending + running
      'planned': 2,
      'finished': 2, // succeeded + timeout
      'all': 4, // 4 条执行记录
    });
    expect(all.entries.length, 4);
    expect(all.entries.every((entry) => !entry.isPlanned), isTrue);

    final planned = TaskSnapshot.fromEntries(
      entries,
      scope: TaskScope.planned,
      limit: 1,
    );
    expect(planned.entries.single.id, 's1');
    expect(planned.counts['planned'], 2, reason: '裁剪不影响全量计数');

    final running = TaskSnapshot.fromEntries(entries, scope: TaskScope.running);
    expect(running.entries.map((entry) => entry.id), <String>['a', 'b']);

    final finished = TaskSnapshot.fromEntries(
      entries,
      scope: TaskScope.finished,
    );
    expect(finished.entries.map((entry) => entry.id), <String>['c', 'd']);

    expect(TaskSnapshot.fromEntries(entries, limit: 0).entries, isEmpty);
    expect(
      TaskSnapshot.fromEntries(entries).toJson()['tasks'],
      isA<List<Object?>>(),
    );
  });

  test('scope 解析大小写与未知值兜底为 all', () {
    expect(TaskScope.fromId('running'), TaskScope.running);
    expect(TaskScope.fromId('RUNNING'), TaskScope.running);
    expect(TaskScope.fromId('  finished '), TaskScope.finished);
    expect(TaskScope.fromId('nonsense'), TaskScope.all);
    expect(TaskScope.fromId(null), TaskScope.all);
  });
}
