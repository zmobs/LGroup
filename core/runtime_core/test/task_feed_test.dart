import 'package:dobuilder_runtime_core/dobuilder_runtime_core.dart';
import 'package:dobuilder_task_core/dobuilder_task_core.dart';
import 'package:test/test.dart';

AgentTask _task(String id) => AgentTask(
  taskId: id,
  botId: 'bot_1',
  actionId: 'tasks.list',
  instruction: '',
  requesterId: 'term_main',
  triggerMessageId: '',
  args: const <String, dynamic>{},
);

void main() {
  test('任务记录按 scope 过滤并保持上限', () {
    var tick = 0;
    final feed = AgentTaskFeed(
      maxRecords: 2,
      clock: () => DateTime.utc(2026, 12, 9, 10, 0, tick++),
    );
    for (final id in <String>['a', 'b', 'c']) {
      feed.record(
        _task(id),
        state: id == 'a' ? TaskState.succeeded : TaskState.running,
      );
    }
    final snapshot = feed.snapshot();
    expect(snapshot.entries.map((item) => item.id), <String>['c', 'b']);
    expect(feed.snapshot(scope: 'running').entries.length, 2);
    expect(feed.snapshot(scope: 'finished').entries, isEmpty);
    expect(feed.snapshot(scope: 'planned').entries, isEmpty);
    expect(snapshot.counts['all'], 2);
    // 时间戳由同一个 clock 提供，快照本身也带生成时间。
    expect(snapshot.generatedAt, DateTime.utc(2026, 12, 9, 10, 0, 3));
  });

  test('同一任务只保留一条记录，状态与结束时间按契约更新', () {
    final feed = AgentTaskFeed(clock: () => DateTime.utc(2026, 12, 9, 10));
    feed.record(_task('a'), state: TaskState.pending);
    feed.record(_task('a'), state: TaskState.succeeded, note: '完成');
    final entry = feed.snapshot().entries.single;
    expect(entry.id, 'a');
    expect(entry.state, TaskState.succeeded);
    expect(entry.detail, '完成');
    expect(entry.kind, TaskKind.record);
    expect(entry.finishedAt, DateTime.utc(2026, 12, 9, 10));
    expect(feed.snapshot().counts['finished'], 1);
  });

  test('状态变化会推到 updates 流（控制面 events.subscribe 的数据源）', () async {
    final feed = AgentTaskFeed(clock: () => DateTime.utc(2026, 12, 9, 10));
    final seen = <String>[];
    final sub = feed.updates.listen(
      (entry) => seen.add('${entry.id}:${entry.state.id}'),
    );
    feed.record(_task('a'), state: TaskState.pending);
    feed.record(_task('a'), state: TaskState.running);
    feed.record(_task('a'), state: TaskState.succeeded);
    await Future<void>.delayed(Duration.zero);
    expect(seen, <String>['a:pending', 'a:running', 'a:succeeded']);
    await sub.cancel();
    await feed.dispose();
  });

  test('机器人名册 ready 替换、bots_updated 合并', () {
    final bots = AgentBotRegistry()
      ..replace(<Object?>[
        <String, dynamic>{
          'id': 'b1',
          'ownerTerminalId': 'term_1',
          'capabilities': <String>['tasks.list'],
        },
      ]);
    expect(bots.capabilitiesFor('b1'), <String>{'tasks.list'});
    bots.merge(<Object?>[
      <String, dynamic>{
        'id': 'b1',
        'ownerTerminalId': 'term_1',
        'capabilities': <String>['system.metrics'],
      },
    ]);
    expect(bots.capabilitiesFor('b1'), <String>{'system.metrics'});
    bots.replace(const <Object?>[]);
    expect(bots.capabilitiesFor('b1'), isEmpty);
  });
}
