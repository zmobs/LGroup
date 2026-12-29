import 'dart:async';

import 'package:lgroup_task_core/lgroup_task_core.dart';
import 'package:test/test.dart';

void main() {
  test('按间隔注册与到点触发，触发后从当前时刻推进下次时间', () async {
    final now = DateTime(2026, 12, 29, 8);
    final scheduler = PeriodicTaskScheduler(clock: () => now);
    var runs = 0;
    final next = scheduler.register(
      PeriodicTask(
        id: 'job',
        owner: 'demo',
        label: '示例周期任务',
        interval: const Duration(minutes: 20),
        onRun: () async {
          runs++;
        },
      ),
    );
    expect(next, now.add(const Duration(minutes: 20)));

    await scheduler.checkDue(at: now.add(const Duration(minutes: 19)));
    expect(runs, 0);

    await scheduler.checkDue(at: now.add(const Duration(minutes: 20)));
    expect(runs, 1);
    expect(scheduler.nextRunAtOf('job'), now.add(const Duration(minutes: 40)));
  });

  test('runOnStart 首次注册立即到期，重复注册间隔不变保留原时间', () async {
    var now = DateTime(2026, 12, 29, 8);
    final scheduler = PeriodicTaskScheduler(clock: () => now);
    var runs = 0;
    PeriodicTask task() => PeriodicTask(
      id: 'job',
      owner: 'demo',
      label: '立即启动',
      interval: const Duration(minutes: 20),
      runOnStart: true,
      onRun: () async {
        runs++;
      },
    );
    expect(scheduler.register(task()), now);
    await scheduler.checkDue(at: now);
    expect(runs, 1);

    now = now.add(const Duration(minutes: 5));
    expect(scheduler.register(task()), now.add(const Duration(minutes: 15)));
  });

  test('按 owner 批量注销与单个注销', () async {
    final now = DateTime(2026, 12, 29, 8);
    final scheduler = PeriodicTaskScheduler(clock: () => now);
    Future<void> noop() async {}
    scheduler.register(
      PeriodicTask(
        id: 'a',
        owner: 'module_sync',
        label: 'a',
        interval: const Duration(minutes: 20),
        onRun: noop,
      ),
    );
    scheduler.register(
      PeriodicTask(
        id: 'b',
        owner: 'module_sync',
        label: 'b',
        interval: const Duration(minutes: 20),
        onRun: noop,
      ),
    );
    scheduler.register(
      PeriodicTask(
        id: 'c',
        owner: 'other',
        label: 'c',
        interval: const Duration(minutes: 20),
        onRun: noop,
      ),
    );
    scheduler.unregisterOwner('module_sync');
    expect(scheduler.tasks.map((task) => task.id), ['c']);
    expect(scheduler.unregister('c'), isTrue);
    expect(scheduler.unregister('c'), isFalse);
  });

  test('单条任务异常不影响其它任务', () async {
    final now = DateTime(2026, 12, 29, 8);
    final errors = <String>[];
    final scheduler = PeriodicTaskScheduler(
      clock: () => now,
      onError: (message, {error, stackTrace}) => errors.add(message),
    );
    var secondRuns = 0;
    scheduler.register(
      PeriodicTask(
        id: 'boom',
        owner: 'demo',
        label: '失败任务',
        interval: const Duration(minutes: 1),
        runOnStart: true,
        onRun: () async => throw StateError('boom'),
      ),
    );
    scheduler.register(
      PeriodicTask(
        id: 'ok',
        owner: 'demo',
        label: '正常任务',
        interval: const Duration(minutes: 1),
        runOnStart: true,
        onRun: () async {
          secondRuns++;
        },
      ),
    );
    expect(await scheduler.checkDue(at: now), 2);
    expect(secondRuns, 1);
    expect(errors.single, contains('boom'));
  });

  test('上一次执行未结束时到点跳过', () async {
    var now = DateTime(2026, 12, 29, 8);
    final scheduler = PeriodicTaskScheduler(clock: () => now);
    final gate = Completer<void>();
    var runs = 0;
    scheduler.register(
      PeriodicTask(
        id: 'slow',
        owner: 'demo',
        label: '慢任务',
        interval: const Duration(minutes: 1),
        runOnStart: true,
        concurrent: true,
        timeout: const Duration(minutes: 5),
        onRun: () async {
          runs++;
          await gate.future;
        },
      ),
    );
    final first = scheduler.checkDue(at: now);
    await Future<void>.delayed(Duration.zero);
    expect(scheduler.isJobRunning('slow'), isTrue);
    now = now.add(const Duration(minutes: 2));
    expect(await scheduler.checkDue(at: now), 1);
    expect(runs, 1);
    gate.complete();
    await first;
    await Future<void>.delayed(Duration.zero);
    expect(scheduler.isJobRunning('slow'), isFalse);
  });
}
