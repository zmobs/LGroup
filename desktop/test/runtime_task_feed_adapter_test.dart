import 'package:dobuilder_app_kit/models/agent_task_record.dart';
import 'package:dobuilder_app_kit/services/chat/runtime_task_feed_adapter.dart';
import 'package:dobuilder_runtime_core/dobuilder_runtime_core.dart';
import 'package:dobuilder_task_core/dobuilder_task_core.dart';
import 'package:flutter_test/flutter_test.dart';

AgentTask _task(String id) => AgentTask(
  taskId: id,
  botId: 'bot_1',
  actionId: 'device.info',
  instruction: '',
  requesterId: 'term_main',
  triggerMessageId: '',
  args: const <String, dynamic>{},
);

void main() {
  test('内核任务快照投影成控制台记录并随更新刷新', () async {
    final feed = AgentTaskFeed();
    final adapter = RuntimeTaskFeedAdapter(feed);
    addTearDown(() async {
      adapter.dispose();
      await feed.dispose();
    });

    expect(adapter.value, isEmpty);
    feed.record(_task('t1'), state: TaskState.running);
    await pumpEventQueue();
    expect(adapter.value.single.taskId, 't1');
    expect(adapter.value.single.status, AgentTaskStatus.running);
    expect(adapter.value.single.actionId, 'device.info');

    feed.record(_task('t1'), state: TaskState.succeeded, note: '完成');
    await pumpEventQueue();
    expect(adapter.value.single.status, AgentTaskStatus.success);
    expect(adapter.value.single.note, '完成');
    expect(adapter.value.single.isTerminal, isTrue);
  });

  test('注入映射可以补上内核快照没有的展示字段', () async {
    final feed = AgentTaskFeed();
    final adapter = RuntimeTaskFeedAdapter(
      feed,
      mapper: (entry) => AgentTaskRecord(
        taskId: entry.id,
        actionId: entry.sourceId,
        instruction: '看一眼设备',
        requesterId: 'term_main',
        status: agentTaskStatusFromState(entry.state),
        note: entry.detail,
        result: 'ok',
        updatedAt: entry.startedAt ?? DateTime(2026, 12, 18),
        retryable: false,
      ),
    );
    addTearDown(() async {
      adapter.dispose();
      await feed.dispose();
    });

    feed.record(_task('t1'), state: TaskState.running);
    await pumpEventQueue();
    expect(adapter.value.single.instruction, '看一眼设备');
    expect(adapter.value.single.result, 'ok');
  });
}
