import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lgroup_app_kit/models/task_record.dart';
import 'package:lgroup_task_core/lgroup_task_core.dart';
import 'package:lgroup_app_kit/modules/task/records/task_snapshot_export.dart';
import 'package:lgroup_app_kit/modules/task/runtime/task_context.dart';
import 'package:lgroup_app_kit/modules/task/runtime/task_manager.dart';
import 'package:lgroup_app_kit/modules/task/runtime/task_submission.dart';
import 'package:path/path.dart' as p;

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
    final pendingRecord = manager.records.firstWhere(
      (record) => record.runId == second.runId,
    );
    expect(pendingRecord.status, TaskStatus.pending);
    expect(manager.isRecordCancelable(pendingRecord), isTrue);
    expect(
      TaskSnapshotExporter.toEntry(
        pendingRecord,
        isCancelable: (_) => true,
      ).cancelable,
      isTrue,
    );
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
    expect(manager.isRecordCancelable(record), isFalse);
    expect(
      TaskSnapshotExporter.toEntry(
        record,
        isCancelable: (_) => true,
      ).cancelable,
      isFalse,
    );

    gate.complete();
    await first.done;
  });

  test('replace 遇到不可取消旧任务时等待其结束再启动，避免同定义并发', () async {
    final gate = Completer<void>();
    final order = <String>[];
    final first = await manager.submit(
      TaskSubmission(
        spec: spec(
          label: '播放',
          definitionId: 'audio',
          cancelable: false,
          queuePolicy: TaskQueuePolicy.replace,
        ),
        work: (_) async {
          order.add('first');
          await gate.future;
          return const TaskOutcome.succeeded(detail: 'first done');
        },
      ),
    );
    final secondFuture = manager.submit(
      TaskSubmission(
        spec: spec(
          label: '播放',
          definitionId: 'audio',
          cancelable: false,
          queuePolicy: TaskQueuePolicy.replace,
        ),
        work: (_) async {
          order.add('second');
          return const TaskOutcome.succeeded(detail: 'second done');
        },
      ),
    );
    await pumpEventQueue();
    expect(order, <String>['first']);
    expect(
      manager.activeRuns
          .where((run) => run.spec.definitionId == 'audio')
          .length,
      1,
    );
    gate.complete();
    await first.done;
    final second = await secondFuture;
    expect((await second.done).isSucceeded, isTrue);
    expect(order, <String>['first', 'second']);
  });

  test('replace 等待可取消旧任务宽限收口后再启动新任务', () async {
    final gate = Completer<void>();
    final started = Completer<void>();
    final order = <String>[];
    final first = await manager.submit(
      TaskSubmission(
        spec: spec(
          label: '播放',
          definitionId: 'audio',
          cancelable: true,
          queuePolicy: TaskQueuePolicy.replace,
        ),
        onCancel: () async {},
        work: (_) async {
          order.add('first');
          started.complete();
          await gate.future;
          return const TaskOutcome.succeeded();
        },
      ),
    );
    await started.future;
    final secondFuture = manager.submit(
      TaskSubmission(
        spec: spec(
          label: '播放',
          definitionId: 'audio',
          cancelable: true,
          queuePolicy: TaskQueuePolicy.replace,
        ),
        work: (_) async {
          order.add('second');
          return const TaskOutcome.succeeded();
        },
      ),
    );
    await pumpEventQueue();
    expect(manager.activeRunOf(first.runId)!.state, TaskState.stopping);
    expect(order, <String>['first']);
    final second = await secondFuture;
    expect((await second.done).isSucceeded, isTrue);
    expect(order, <String>['first', 'second']);
    await first.done;
    await manager.idle;
    final firstRecord = manager.records.firstWhere(
      (record) => record.runId == first.runId,
    );
    expect(firstRecord.status, TaskStatus.cancelled);
    gate.complete();
    await pumpEventQueue();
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

  test('取消后驱动不返回，宽限期到强制收口为 cancelled 并释放额度', () async {
    final gate = Completer<void>();
    final started = Completer<void>();
    TaskExecutionContext? captured;
    final handle = await manager.submit(
      TaskSubmission(
        spec: spec(label: '卡住的驱动', cancelable: true),
        onCancel: () async {},
        work: (context) async {
          captured = context;
          started.complete();
          await gate.future;
          return const TaskOutcome.succeeded();
        },
      ),
    );
    await started.future;
    final result = await handle.cancel();
    expect(result.status, RunCancelStatus.accepted);
    expect(manager.activeRunOf(handle.runId)!.state, TaskState.stopping);
    final outcome = await handle.done;
    expect(outcome.isCancelled, isTrue);
    expect(outcome.detail, isNotEmpty);
    expect(manager.activeRunOf(handle.runId), isNull);
    expect(manager.runningCount, 0);
    await manager.idle;
    final record = manager.records.firstWhere(
      (record) => record.runId == handle.runId,
    );
    expect(record.status, TaskStatus.cancelled);

    captured!.attachAudit(
      fingerprint: 'late-fp',
      commit: 'late-commit',
      dirty: true,
    );
    captured!.setResultPreview('迟到结果');
    final after = manager.records.firstWhere(
      (record) => record.runId == handle.runId,
    );
    expect(after.fingerprint, isNull);
    expect(after.resultPreview, isNull);

    final next = await manager.submit(
      TaskSubmission(
        spec: spec(label: '后继任务'),
        work: (_) async => const TaskOutcome.succeeded(),
      ),
    );
    expect((await next.done).isSucceeded, isTrue);
    gate.complete();
    await pumpEventQueue();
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

  test('dispose 收口活动运行并完成 completer，之后 submit 明确报错', () async {
    final gate = Completer<void>();
    final handle = await manager.submit(
      TaskSubmission(
        spec: spec(label: '运行中'),
        work: (_) async {
          await gate.future;
          return const TaskOutcome.succeeded();
        },
      ),
    );
    expect(manager.activeRuns, hasLength(1));
    manager.dispose();
    final outcome = await handle.done;
    expect(outcome.isCancelled, isTrue);
    expect(outcome.detail, isNotEmpty);
    expect(manager.activeRuns, isEmpty);
    await expectLater(
      manager.submit(
        TaskSubmission(
          spec: spec(label: '释放后'),
          work: (_) async => const TaskOutcome.succeeded(),
        ),
      ),
      throwsStateError,
    );
    gate.complete();
    await pumpEventQueue();
  });

  test('加载失败不标记已加载，修复存储后可重试且保留内存记录', () async {
    final blockerPath = p.join(temp.path, 'blocker');
    await File(blockerPath).writeAsString('not a directory');
    final broken = TaskManager(storageDirectory: Directory(blockerPath));
    addTearDown(() async {
      broken.dispose();
      await broken.idle;
    });
    await broken.load();
    expect(broken.loaded, isFalse);

    broken.beginExternal(source: TaskRecordSource.chatDispatch, label: '内存记录');
    await broken.idle;
    expect(broken.loaded, isFalse);
    expect(broken.records.single.label, '内存记录');

    await File(blockerPath).delete();
    await broken.load();
    expect(broken.loaded, isTrue);
    await broken.idle;

    final reloaded = TaskManager(storageDirectory: Directory(blockerPath));
    addTearDown(reloaded.dispose);
    await reloaded.load();
    expect(reloaded.records.single.label, '内存记录');
  });

  test('快速连续 updateProgress 合并保存，idle 后落盘最新进度', () async {
    final record = manager.begin(
      source: TaskRecordSource.backup,
      label: '快速同步',
    );
    await manager.idle;
    for (var index = 1; index <= 100; index++) {
      manager.updateProgress(
        record,
        completed: index,
        total: 100,
        detail: '进度 $index',
      );
    }
    await manager.idle;

    final reloaded = TaskManager(storageDirectory: temp);
    addTearDown(reloaded.dispose);
    await reloaded.load();
    final saved = reloaded.records.single;
    expect(saved.progressCompleted, 100);
    expect(saved.progressTotal, 100);
    expect(saved.detail, contains('进度 100'));
  });

  test('remove 活动记录无操作，完成后仍能落账，终态可删除', () async {
    final gate = Completer<void>();
    final handle = await manager.submit(
      TaskSubmission(
        spec: spec(label: '运行中不可删'),
        work: (_) async {
          await gate.future;
          return const TaskOutcome.succeeded(detail: '完成');
        },
      ),
    );
    final running = manager.records.firstWhere(
      (record) => record.runId == handle.runId,
    );
    expect(running.status, TaskStatus.running);
    manager.remove(running.id);
    expect(manager.records.any((record) => record.id == running.id), isTrue);

    manager.recordFinished(
      source: TaskRecordSource.quickTool,
      label: '排队中',
      status: TaskStatus.pending,
    );
    final pending = manager.records.firstWhere(
      (record) => record.label == '排队中',
    );
    manager.remove(pending.id);
    expect(manager.records.any((record) => record.id == pending.id), isTrue);

    gate.complete();
    final outcome = await handle.done;
    expect(outcome.isSucceeded, isTrue);
    await manager.idle;
    final finished = manager.records.firstWhere(
      (record) => record.id == running.id,
    );
    expect(finished.status, TaskStatus.succeeded);
    expect(finished.detail, contains('完成'));
    manager.remove(finished.id);
    expect(manager.records.any((record) => record.id == finished.id), isFalse);
    await manager.idle;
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
