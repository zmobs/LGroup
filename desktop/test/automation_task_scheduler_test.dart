import 'dart:io';

import 'package:dobuilder_task_core/dobuilder_task_core.dart';
import 'package:dobuilder_app_kit/services/automation/automation_engine.dart';
import 'package:dobuilder_app_kit/services/automation/task_scheduler.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory tempDirectory;
  late DateTime now;

  setUp(() async {
    tempDirectory = await Directory.systemTemp.createTemp('automation_sched_');
    now = DateTime(2026, 1, 1, 9);
  });

  tearDown(() async {
    await tempDirectory.delete(recursive: true);
  });

  AutomationTask task({
    String id = 'check',
    bool enabled = true,
    Duration interval = const Duration(minutes: 10),
    AutomationTrigger? trigger,
  }) {
    return AutomationTask(
      id: id,
      name: '检测 $id',
      script: 'return 1;',
      interval: interval,
      trigger: trigger,
      enabled: enabled,
    );
  }

  test('新任务从“现在 + 间隔”开始，到点只触发一次', () async {
    final store = AutomationTaskStore(rootDirectory: tempDirectory);
    final ran = <String>[];
    final scheduler = AutomationTaskScheduler(
      store: store,
      clock: () => now,
      checkInterval: const Duration(hours: 1),
      executor: (task) async {
        ran.add(task.id);
        return const AutomationRunResult(text: 'ok');
      },
    );
    addTearDown(scheduler.dispose);
    await scheduler.initialize();

    await scheduler.upsertTask(task());
    expect(ran, isEmpty);
    expect(
      scheduler.nextRunAtOf('check'),
      now.add(const Duration(minutes: 10)),
    );

    await scheduler.checkDue();
    expect(ran, isEmpty);

    now = now.add(const Duration(minutes: 10));
    expect(await scheduler.checkDue(), 1);
    expect(ran, <String>['check']);
    expect(
      scheduler.nextRunAtOf('check'),
      now.add(const Duration(minutes: 10)),
    );
  });

  test('错过多个周期时只补跑一次，下一次从现在重新计算', () async {
    final store = AutomationTaskStore(rootDirectory: tempDirectory);
    var runs = 0;
    final scheduler = AutomationTaskScheduler(
      store: store,
      clock: () => now,
      checkInterval: const Duration(hours: 1),
      executor: (task) async {
        runs++;
        return const AutomationRunResult(text: 'ok');
      },
    );
    addTearDown(scheduler.dispose);
    await scheduler.initialize();
    await scheduler.upsertTask(task());

    now = now.add(const Duration(hours: 2));
    expect(await scheduler.checkDue(), 1);
    expect(runs, 1);
    expect(
      scheduler.nextRunAtOf('check'),
      now.add(const Duration(minutes: 10)),
    );
  });

  test('禁用任务不触发，也不保留 nextRunAt', () async {
    final store = AutomationTaskStore(rootDirectory: tempDirectory);
    var runs = 0;
    final scheduler = AutomationTaskScheduler(
      store: store,
      clock: () => now,
      checkInterval: const Duration(hours: 1),
      executor: (task) async {
        runs++;
        return const AutomationRunResult(text: 'ok');
      },
    );
    addTearDown(scheduler.dispose);
    await scheduler.initialize();

    await scheduler.upsertTask(task(enabled: false));
    expect(scheduler.nextRunAtOf('check'), isNull);

    now = now.add(const Duration(hours: 1));
    expect(await scheduler.checkDue(), 0);
    expect(runs, 0);
  });

  test('单条任务失败不影响后续任务', () async {
    final store = AutomationTaskStore(rootDirectory: tempDirectory);
    final ran = <String>[];
    final scheduler = AutomationTaskScheduler(
      store: store,
      clock: () => now,
      checkInterval: const Duration(hours: 1),
      executor: (task) async {
        if (task.id == 'broken') {
          throw StateError('boom');
        }
        ran.add(task.id);
        return const AutomationRunResult(text: 'ok');
      },
    );
    addTearDown(scheduler.dispose);
    await scheduler.initialize();
    await scheduler.upsertTask(task(id: 'broken'));
    await scheduler.upsertTask(task(id: 'healthy'));

    now = now.add(const Duration(minutes: 10));
    expect(await scheduler.checkDue(), 2);
    expect(ran, <String>['healthy']);
  });

  test('立即执行会推进 lastRunAt / nextRunAt', () async {
    final store = AutomationTaskStore(rootDirectory: tempDirectory);
    final ran = <String>[];
    final scheduler = AutomationTaskScheduler(
      store: store,
      clock: () => now,
      checkInterval: const Duration(hours: 1),
      executor: (task) async {
        ran.add(task.id);
        return const AutomationRunResult(text: 'manual');
      },
    );
    addTearDown(scheduler.dispose);
    await scheduler.initialize();
    await scheduler.upsertTask(task());

    final result = await scheduler.runNow('check');
    expect(result?.isError, isFalse);
    expect(ran, <String>['check']);
    expect(
      scheduler.nextRunAtOf('check'),
      now.add(const Duration(minutes: 10)),
    );

    expect(await scheduler.runNow('missing'), isNull);
  });

  test('重启后保留 lastRunAt 和 nextRunAt', () async {
    final store = AutomationTaskStore(rootDirectory: tempDirectory);
    final first = AutomationTaskScheduler(
      store: store,
      clock: () => now,
      checkInterval: const Duration(hours: 1),
      executor: (task) async => const AutomationRunResult(text: 'ok'),
    );
    await first.initialize();
    await first.upsertTask(task());
    now = now.add(const Duration(minutes: 10));
    await first.checkDue();
    await store.idle;
    first.dispose();

    final second = AutomationTaskScheduler(
      store: store,
      clock: () => now,
      checkInterval: const Duration(hours: 1),
      executor: (task) async {
        fail('重启后不应立即重复执行');
      },
    );
    addTearDown(second.dispose);
    await second.initialize();

    final record = second.records.single;
    expect(record.lastRunAt, now);
    expect(record.nextRunAt, now.add(const Duration(minutes: 10)));
  });

  test('每天时点任务首次触发对齐到当天未到时点', () async {
    final store = AutomationTaskStore(rootDirectory: tempDirectory);
    final scheduler = AutomationTaskScheduler(
      store: store,
      clock: () => now,
      checkInterval: const Duration(hours: 1),
      executor: (task) async => const AutomationRunResult(text: 'ok'),
    );
    addTearDown(scheduler.dispose);
    await scheduler.initialize();

    await scheduler.upsertTask(
      task(trigger: DailyTimesTrigger(times: ['08:00', '18:00'])),
    );
    expect(scheduler.nextRunAtOf('check'), DateTime(2026, 1, 1, 18));
  });

  test('每天时点错过多个时点只补跑一次，下一次对齐后续时点', () async {
    final store = AutomationTaskStore(rootDirectory: tempDirectory);
    var runs = 0;
    final scheduler = AutomationTaskScheduler(
      store: store,
      clock: () => now,
      checkInterval: const Duration(hours: 1),
      executor: (task) async {
        runs++;
        return const AutomationRunResult(text: 'ok');
      },
    );
    addTearDown(scheduler.dispose);
    await scheduler.initialize();
    await scheduler.upsertTask(
      task(trigger: DailyTimesTrigger(times: ['08:00', '18:00'])),
    );

    // 直接跳到第三天上午：8:00 时点已过、18:00 未到。
    now = DateTime(2026, 1, 3, 10);
    expect(await scheduler.checkDue(), 1);
    expect(runs, 1);
    expect(scheduler.nextRunAtOf('check'), DateTime(2026, 1, 3, 18));
  });

  test('修改触发方式后重算下一次触发', () async {
    final store = AutomationTaskStore(rootDirectory: tempDirectory);
    final scheduler = AutomationTaskScheduler(
      store: store,
      clock: () => now,
      checkInterval: const Duration(hours: 1),
      executor: (task) async => const AutomationRunResult(text: 'ok'),
    );
    addTearDown(scheduler.dispose);
    await scheduler.initialize();
    await scheduler.upsertTask(task());
    expect(
      scheduler.nextRunAtOf('check'),
      now.add(const Duration(minutes: 10)),
    );

    await scheduler.upsertTask(
      task(trigger: DailyTimesTrigger(times: ['18:00'])),
    );
    expect(scheduler.nextRunAtOf('check'), DateTime(2026, 1, 1, 18));
  });
}
