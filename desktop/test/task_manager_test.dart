import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lgroup_app_kit/models/task_record.dart';
import 'package:lgroup_task_core/lgroup_task_core.dart';
import 'package:lgroup_app_kit/modules/task/runtime/task_manager.dart';
import 'package:lgroup_app_kit/modules/task/runtime/task_submission.dart';

TaskSpec spec({
  String label = '任务',
  String? definitionId,
  TaskPriority priority = TaskPriority.normal,
  String lane = 'default',
  Duration timeout = const Duration(seconds: 5),
  bool cancelable = false,
  TaskQueuePolicy queuePolicy = TaskQueuePolicy.queue,
  bool record = true,
}) {
  return TaskSpec(
    label: label,
    sourceId: 'quickTool',
    sourceLabel: '快捷入口',
    definitionId: definitionId,
    priority: priority,
    lane: lane,
    timeout: timeout,
    cancelable: cancelable,
    queuePolicy: queuePolicy,
    record: record,
  );
}

void main() {
  late Directory temp;
  late TaskManager manager;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('task_manager_');
    manager = TaskManager(
      storageDirectory: temp,
      queueConfig: const TaskQueuePolicyConfig(
        maxConcurrent: 1,
        laneLimits: <String, int>{'io': 1, 'default': 4},
        timeoutGrace: Duration(milliseconds: 50),
      ),
    );
  });

  tearDown(() async {
    manager.dispose();
    await manager.idle;
    if (await temp.exists()) {
      await temp.delete(recursive: true);
    }
  });

  test('按优先级与 FIFO 排队，先完成高优先级任务', () async {
    final order = <String>[];
    final released = <String, Completer<void>>{
      'low': Completer<void>(),
      'normal': Completer<void>(),
      'high': Completer<void>(),
    };
    Future<TaskRunHandle> submit(String name) {
      return manager.submit(
        TaskSubmission(
          spec: spec(
            label: name,
            priority: switch (name) {
              'high' => TaskPriority.high,
              'low' => TaskPriority.low,
              _ => TaskPriority.normal,
            },
          ),
          work: (context) async {
            order.add(name);
            await released[name]!.future;
            return TaskOutcome.succeeded(detail: name);
          },
        ),
      );
    }

    final low = await submit('low');
    final normal = await submit('normal');
    final high = await submit('high');
    expect(order, <String>['low']);
    expect(manager.queuedCount, 2);

    released['low']!.complete();
    await low.done;
    await pumpEventQueue();
    expect(order, <String>['low', 'high']);

    released['high']!.complete();
    await high.done;
    await pumpEventQueue();
    expect(order, <String>['low', 'high', 'normal']);

    released['normal']!.complete();
    await normal.done;
    expect(manager.queuedCount, 0);
  });

  test('通道限流：io 通道同时只跑一个，空出后再启动下一个', () async {
    final releaseFirst = Completer<void>();
    final started = <String>[];
    final first = await manager.submit(
      TaskSubmission(
        spec: spec(label: '备份 A', lane: 'io'),
        work: (_) async {
          started.add('A');
          await releaseFirst.future;
          return const TaskOutcome.succeeded();
        },
      ),
    );
    final second = await manager.submit(
      TaskSubmission(
        spec: spec(label: '备份 B', lane: 'io'),
        work: (_) async {
          started.add('B');
          return const TaskOutcome.succeeded();
        },
      ),
    );
    expect(started, <String>['A']);
    expect(manager.queuedCount, 1);

    releaseFirst.complete();
    await first.done;
    await second.done;
    expect(started, <String>['A', 'B']);
  });

  test('skipIfRunning 命中同定义运行中时跳过并写跳过记录', () async {
    final gate = Completer<void>();
    final first = await manager.submit(
      TaskSubmission(
        spec: spec(
          label: '扫描',
          definitionId: 'scan',
          queuePolicy: TaskQueuePolicy.skipIfRunning,
        ),
        work: (_) async {
          await gate.future;
          return const TaskOutcome.succeeded();
        },
      ),
    );
    final second = await manager.submit(
      TaskSubmission(
        spec: spec(
          label: '扫描',
          definitionId: 'scan',
          queuePolicy: TaskQueuePolicy.skipIfRunning,
        ),
        work: (_) async => const TaskOutcome.succeeded(),
      ),
    );
    final outcome = await second.done;
    expect(outcome.isSkipped, isTrue);
    await manager.idle;
    expect(
      manager.records.any(
        (record) =>
            record.status == TaskStatus.skipped &&
            record.detail.contains('上一次执行尚未结束'),
      ),
      isTrue,
    );

    gate.complete();
    await first.done;
  });

  test('replace 取消同定义旧任务后启动新任务', () async {
    final gate = Completer<void>();
    final cancelled = Completer<void>();
    final first = await manager.submit(
      TaskSubmission(
        spec: spec(
          label: '播放',
          definitionId: 'audio',
          cancelable: true,
          queuePolicy: TaskQueuePolicy.replace,
        ),
        onCancel: () async {
          if (!cancelled.isCompleted) {
            cancelled.complete();
          }
          if (!gate.isCompleted) {
            gate.complete();
          }
        },
        work: (context) async {
          await gate.future;
          return context.isCancelled
              ? const TaskOutcome.cancelled()
              : const TaskOutcome.succeeded();
        },
      ),
    );
    final second = await manager.submit(
      TaskSubmission(
        spec: spec(
          label: '播放',
          definitionId: 'audio',
          cancelable: true,
          queuePolicy: TaskQueuePolicy.replace,
        ),
        work: (_) async => const TaskOutcome.succeeded(),
      ),
    );
    final secondOutcome = await second.done;
    expect(secondOutcome.isSucceeded, isTrue);
    await first.done;
    final firstRecord = manager.records.firstWhere(
      (record) => record.runId == first.runId,
    );
    expect(firstRecord.status, TaskStatus.cancelled);
  });

  test('取消排队中的任务：直接收口为 cancelled，不启动执行体', () async {
    final gate = Completer<void>();
    final first = await manager.submit(
      TaskSubmission(
        spec: spec(label: '长任务'),
        work: (_) async {
          await gate.future;
          return const TaskOutcome.succeeded();
        },
      ),
    );
    var secondStarted = false;
    final second = await manager.submit(
      TaskSubmission(
        spec: spec(label: '排队任务'),
        work: (_) async {
          secondStarted = true;
          return const TaskOutcome.succeeded();
        },
      ),
    );
    expect(manager.activeRunOf(second.runId)!.state, TaskState.pending);
    final result = await second.cancel();
    expect(result.status, RunCancelStatus.accepted);
    final outcome = await second.done;
    expect(outcome.isCancelled, isTrue);
    expect(secondStarted, isFalse);
    await manager.idle;
    final record = manager.records.firstWhere(
      (record) => record.runId == second.runId,
    );
    expect(record.status, TaskStatus.cancelled);
    expect(record.detail, contains('已取消排队'));

    gate.complete();
    await first.done;
  });

  test('取消运行中的任务先进入 stopping，再按取消收口', () async {
    final gate = Completer<void>();
    final cancelSignalled = Completer<void>();
    final handle = await manager.submit(
      TaskSubmission(
        spec: spec(label: '可取消', cancelable: true),
        onCancel: () async {
          cancelSignalled.complete();
        },
        work: (context) async {
          await gate.future;
          return context.isCancelled
              ? const TaskOutcome.cancelled(detail: '已停止')
              : const TaskOutcome.succeeded();
        },
      ),
    );
    await pumpEventQueue();
    final result = await handle.cancel();
    expect(result.status, RunCancelStatus.accepted);
    await cancelSignalled.future;
    final stopping = manager.activeRunOf(handle.runId);
    expect(stopping?.state, TaskState.stopping);
    gate.complete();
    final outcome = await handle.done;
    expect(outcome.isCancelled, isTrue);
    await manager.idle;
    final record = manager.records.firstWhere(
      (record) => record.runId == handle.runId,
    );
    expect(record.status, TaskStatus.cancelled);
  });

  test('不可取消的运行拒绝取消并保持运行', () async {
    final gate = Completer<void>();
    final handle = await manager.submit(
      TaskSubmission(
        spec: spec(label: '不可取消', cancelable: false),
        work: (_) async {
          await gate.future;
          return const TaskOutcome.succeeded();
        },
      ),
    );
    final result = await handle.cancel();
    expect(result.status, RunCancelStatus.notCancelable);
    expect(manager.activeRunOf(handle.runId)?.state, TaskState.running);
    gate.complete();
    await handle.done;
  });

  test('超时按 timeout 收口并释放并发额度', () async {
    final handle = await manager.submit(
      TaskSubmission(
        spec: spec(label: '超时任务', timeout: const Duration(milliseconds: 20)),
        work: (_) async {
          await Completer<void>().future;
          return const TaskOutcome.succeeded();
        },
      ),
    );
    final outcome = await handle.done;
    expect(outcome.isTimeout, isTrue);
    await manager.idle;
    final record = manager.records.single;
    expect(record.status, TaskStatus.timeout);
    expect(record.detail, contains('执行超时'));
    expect(manager.runningCount, 0);
  });

  test('执行体抛异常按失败收口并释放额度', () async {
    final handle = await manager.submit(
      TaskSubmission(
        spec: spec(label: '异常任务'),
        work: (_) async => throw StateError('boom'),
      ),
    );
    final outcome = await handle.done;
    expect(outcome.isFailed, isTrue);
    expect(outcome.detail, contains('boom'));
    final next = await manager.submit(
      TaskSubmission(
        spec: spec(label: '下一个'),
        work: (_) async => const TaskOutcome.succeeded(),
      ),
    );
    expect((await next.done).isSucceeded, isTrue);
  });

  test('进度/产物/日志通过上下文写进台账并随完成持久化', () async {
    final handle = await manager.submit(
      TaskSubmission(
        spec: spec(label: '带进度'),
        work: (context) async {
          context.reportProgress(completed: 1, total: 4, detail: '处理中');
          context.attachArtifact('/tmp/out.bin', detail: '产物 out.bin');
          context.attachLog('/tmp/run.log');
          return const TaskOutcome.succeeded(detail: '完成');
        },
      ),
    );
    await handle.done;
    await manager.idle;
    final record = manager.records.single;
    expect(record.progressCompleted, 1);
    expect(record.progressTotal, 4);
    expect(record.artifactPath, '/tmp/out.bin');
    expect(record.logPath, '/tmp/run.log');
    expect(record.status, TaskStatus.succeeded);

    final reloaded = TaskManager(storageDirectory: temp);
    addTearDown(reloaded.dispose);
    await reloaded.load();
    final restored = reloaded.records.single;
    expect(restored.artifactPath, '/tmp/out.bin');
    expect(restored.logPath, '/tmp/run.log');
  });

  test('重启后残留的进行中记录标记为应用关闭中断', () async {
    manager.beginExternal(source: TaskRecordSource.chatDispatch, label: '远程任务');
    await manager.idle;

    final reloaded = TaskManager(storageDirectory: temp);
    addTearDown(reloaded.dispose);
    await reloaded.load();
    final record = reloaded.records.single;
    expect(record.status, TaskStatus.failed);
    expect(record.detail, contains('应用关闭，任务中断'));
  });
}
