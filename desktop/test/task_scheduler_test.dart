import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lgroup_app_kit/core/metrics/metric_descriptor.dart';
import 'package:lgroup_app_kit/core/metrics/metric_registry.dart';
import 'package:lgroup_app_kit/core/metrics/metric_value.dart';
import 'package:lgroup_app_kit/models/task_record.dart';
import 'package:lgroup_app_kit/modules/task/models/task_outcome.dart';
import 'package:lgroup_app_kit/modules/task/records/task_center_service.dart';
import 'package:lgroup_app_kit/modules/task/scheduler/scheduled_job.dart';
import 'package:lgroup_app_kit/modules/task/scheduler/task_precondition.dart';
import 'package:lgroup_app_kit/modules/task/scheduler/task_schedule.dart';
import 'package:lgroup_app_kit/modules/task/scheduler/task_scheduler.dart';

void main() {
  late Directory tempDirectory;
  late TaskCenterService center;
  late DateTime now;

  setUp(() async {
    tempDirectory = await Directory.systemTemp.createTemp('task_scheduler_');
    center = TaskCenterService(storageDirectory: tempDirectory);
    now = DateTime(2026, 1, 1, 9);
  });

  tearDown(() async {
    await center.idle;
    await tempDirectory.delete(recursive: true);
  });

  ScheduledJob job({
    String id = 'job',
    String owner = 'test',
    String label = '测试任务',
    required TaskSchedule schedule,
    required Future<TaskOutcome> Function() onRun,
    TaskRecordSource? source,
    Duration timeout = const Duration(minutes: 2),
    bool record = true,
    bool concurrent = false,
    TaskPrecondition? precondition,
    bool deferWhenUnmet = false,
    DateTime? deferDeadline,
    Future<void> Function()? onDeferredExpired,
  }) {
    return ScheduledJob(
      id: id,
      owner: owner,
      label: label,
      schedule: schedule,
      onRun: onRun,
      source: source,
      timeout: timeout,
      record: record,
      concurrent: concurrent,
      precondition: precondition,
      deferWhenUnmet: deferWhenUnmet,
      deferDeadline: deferDeadline,
      onDeferredExpired: onDeferredExpired,
    );
  }

  MetricRegistry registryWithGate(ValueNotifier<bool> gate) {
    final registry = MetricRegistry(clock: () => now);
    registry.register(
      MetricRegistration(
        descriptor: const MetricDescriptor(
          id: 'vault.unlocked',
          owner: 'vault',
          label: '保险箱已解锁',
          kind: MetricKind.boolean,
        ),
        read: () => MetricBool(gate.value),
        listenable: gate,
      ),
    );
    addTearDown(gate.dispose);
    addTearDown(registry.dispose);
    return registry;
  }

  test('一次性任务到点只执行一次并写成功记录', () async {
    final scheduler = TaskScheduler(taskCenter: center, clock: () => now);
    addTearDown(scheduler.dispose);
    var runs = 0;
    final next = scheduler.register(
      job(
        id: 'automation:1',
        owner: 'automation',
        schedule: TaskSchedule.oneShot(now.add(const Duration(minutes: 1))),
        source: TaskRecordSource.automation,
        onRun: () async {
          runs++;
          return const TaskOutcome.succeeded(detail: '已执行');
        },
      ),
    );

    expect(next, now.add(const Duration(minutes: 1)));
    expect(await scheduler.checkDue(), 0);
    expect(runs, 0);

    now = now.add(const Duration(minutes: 1));
    expect(await scheduler.checkDue(), 1);
    expect(runs, 1);
    expect(scheduler.nextRunAtOf('automation:1'), isNull);
    expect(await scheduler.checkDue(), 0);
    expect(runs, 1);

    final record = center.records.single;
    expect(record.status, TaskStatus.succeeded);
    expect(record.source, TaskRecordSource.automation);
    expect(record.detail, '已执行');
  });

  test('周期任务触发后从当前时刻重算下一次，立即执行会复位', () async {
    final scheduler = TaskScheduler(taskCenter: center, clock: () => now);
    addTearDown(scheduler.dispose);
    var runs = 0;
    scheduler.register(
      job(
        id: 'panel:quota',
        owner: 'dashboard.panel',
        schedule: TaskSchedule.interval(const Duration(minutes: 5)),
        source: TaskRecordSource.dashboardRefresh,
        onRun: () async {
          runs++;
          return const TaskOutcome.succeeded();
        },
      ),
    );

    expect(
      scheduler.nextRunAtOf('panel:quota'),
      now.add(const Duration(minutes: 5)),
    );
    now = now.add(const Duration(minutes: 5));
    expect(await scheduler.checkDue(), 1);
    expect(runs, 1);
    expect(
      scheduler.nextRunAtOf('panel:quota'),
      now.add(const Duration(minutes: 5)),
    );

    expect(await scheduler.runNow('panel:quota'), isNotNull);
    expect(runs, 2);
    expect(
      scheduler.nextRunAtOf('panel:quota'),
      now.add(const Duration(minutes: 5)),
    );
  });

  test('超时任务按失败收口，不阻塞同轮其他任务', () async {
    final scheduler = TaskScheduler(taskCenter: center, clock: () => now);
    addTearDown(scheduler.dispose);
    final gate = Completer<void>();
    scheduler.register(
      job(
        id: 'dashboard:slow',
        schedule: TaskSchedule.oneShot(now),
        timeout: const Duration(milliseconds: 20),
        onRun: () async {
          await gate.future;
          return const TaskOutcome.succeeded();
        },
      ),
    );
    scheduler.register(
      job(
        id: 'dashboard:fast',
        schedule: TaskSchedule.oneShot(now),
        onRun: () async => const TaskOutcome.succeeded(),
      ),
    );

    expect(await scheduler.checkDue(), 2);
    expect(center.records, hasLength(2));
    expect(
      center.records.any(
        (record) =>
            record.status == TaskStatus.timeout &&
            (record.detail).contains('执行超时'),
      ),
      isTrue,
    );
    gate.complete();
  });

  test('concurrent 长任务不阻塞同轮任务，record=false 不写记录', () async {
    final scheduler = TaskScheduler(taskCenter: center, clock: () => now);
    addTearDown(scheduler.dispose);
    final gate = Completer<TaskOutcome>();
    scheduler.register(
      job(
        id: 'slow',
        schedule: TaskSchedule.oneShot(now),
        concurrent: true,
        record: false,
        timeout: const Duration(seconds: 5),
        onRun: () => gate.future,
      ),
    );
    scheduler.register(
      job(
        id: 'fast',
        schedule: TaskSchedule.oneShot(now),
        onRun: () async => const TaskOutcome.succeeded(),
      ),
    );

    expect(await scheduler.checkDue(), 2);
    // fast 已经完成并写记录；slow 还在跑，但不阻塞同轮。
    expect(center.records, hasLength(1));
    expect(scheduler.isJobRunning('slow'), isTrue);

    gate.complete(const TaskOutcome.succeeded());
    await Future<void>.delayed(Duration.zero);
    expect(scheduler.isJobRunning('slow'), isFalse);
  });

  test('重新注册同间隔周期任务保留原来的下次触发时间', () async {
    final scheduler = TaskScheduler(taskCenter: center, clock: () => now);
    addTearDown(scheduler.dispose);
    Future<TaskOutcome> noop() async => const TaskOutcome.succeeded();
    final schedule = TaskSchedule.interval(const Duration(minutes: 5));
    scheduler.register(job(id: 'panel:quota', schedule: schedule, onRun: noop));
    final first = scheduler.nextRunAtOf('panel:quota');

    now = now.add(const Duration(minutes: 3));
    scheduler.register(job(id: 'panel:quota', schedule: schedule, onRun: noop));
    expect(scheduler.nextRunAtOf('panel:quota'), first);
  });

  test('单个任务失败不影响同轮其他任务，并写失败记录', () async {
    final scheduler = TaskScheduler(taskCenter: center, clock: () => now);
    addTearDown(scheduler.dispose);
    scheduler.register(
      job(
        id: 'bad',
        label: '失败任务',
        schedule: TaskSchedule.oneShot(now),
        onRun: () async => throw StateError('boom'),
      ),
    );
    scheduler.register(
      job(
        id: 'good',
        label: '成功任务',
        schedule: TaskSchedule.oneShot(now),
        onRun: () async => const TaskOutcome.succeeded(),
      ),
    );

    expect(await scheduler.checkDue(), 2);
    expect(center.records, hasLength(2));
    expect(
      center.records.firstWhere((record) => record.label == '失败任务').status,
      TaskStatus.failed,
    );
    expect(
      center.records.firstWhere((record) => record.label == '成功任务').status,
      TaskStatus.succeeded,
    );
  });

  test('前置条件不满足且不延迟：写跳过记录，不执行', () async {
    final gate = ValueNotifier<bool>(false);
    final registry = registryWithGate(gate);
    final scheduler = TaskScheduler(
      taskCenter: center,
      clock: () => now,
      metrics: registry,
    );
    addTearDown(scheduler.dispose);
    var runs = 0;
    scheduler.register(
      job(
        id: 'gated',
        schedule: TaskSchedule.oneShot(now),
        precondition: const TaskPrecondition.metric(
          'vault.unlocked',
          description: '个人数据已解锁',
        ),
        onRun: () async {
          runs++;
          return const TaskOutcome.succeeded();
        },
      ),
    );

    expect(await scheduler.checkDue(), 1);
    expect(runs, 0);
    expect(scheduler.isDeferred('gated'), isFalse);
    final record = center.records.single;
    expect(record.status, TaskStatus.skipped);
    expect(record.detail, contains('个人数据已解锁'));
  });

  test('前置条件延迟：条件满足后补跑一次，过期则跳过并回调', () async {
    final gate = ValueNotifier<bool>(false);
    final registry = registryWithGate(gate);
    final scheduler = TaskScheduler(
      taskCenter: center,
      clock: () => now,
      metrics: registry,
    );
    addTearDown(scheduler.dispose);
    var runs = 0;
    scheduler.register(
      job(
        id: 'daily',
        schedule: TaskSchedule.oneShot(now),
        precondition: const TaskPrecondition.metric('vault.unlocked'),
        deferWhenUnmet: true,
        deferDeadline: now.add(const Duration(hours: 12)),
        onRun: () async {
          runs++;
          return const TaskOutcome.succeeded();
        },
      ),
    );

    expect(await scheduler.checkDue(), 1);
    expect(runs, 0);
    expect(scheduler.isDeferred('daily'), isTrue);
    expect(center.records, isEmpty);

    gate.value = true;
    await Future<void>.delayed(const Duration(milliseconds: 50));
    await center.idle;
    expect(runs, 1);
    expect(scheduler.isDeferred('daily'), isFalse);
    expect(center.records.single.status, TaskStatus.succeeded);

    // 同一任务不会因再次翻转条件重复执行。
    gate.value = false;
    gate.value = true;
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(runs, 1);
  });

  test('延迟任务过期：写跳过记录并触发 onDeferredExpired', () async {
    final gate = ValueNotifier<bool>(false);
    final registry = registryWithGate(gate);
    final scheduler = TaskScheduler(
      taskCenter: center,
      clock: () => now,
      metrics: registry,
    );
    addTearDown(scheduler.dispose);
    var expired = 0;
    scheduler.register(
      job(
        id: 'expiring',
        schedule: TaskSchedule.oneShot(now),
        precondition: const TaskPrecondition.metric('vault.unlocked'),
        deferWhenUnmet: true,
        deferDeadline: now.add(const Duration(minutes: 10)),
        onDeferredExpired: () async {
          expired++;
        },
        onRun: () async => const TaskOutcome.succeeded(),
      ),
    );

    expect(await scheduler.checkDue(), 1);
    expect(scheduler.isDeferred('expiring'), isTrue);
    expect(center.records, isEmpty);

    now = now.add(const Duration(minutes: 11));
    expect(await scheduler.checkDue(), 0);
    expect(expired, 1);
    expect(scheduler.isDeferred('expiring'), isFalse);
    expect(center.records.single.status, TaskStatus.skipped);
    expect(center.records.single.detail, contains('已过期'));
  });

  test('runNow 手动执行绕过前置条件，取消任务时清理延迟队列', () async {
    final gate = ValueNotifier<bool>(false);
    final registry = registryWithGate(gate);
    final scheduler = TaskScheduler(
      taskCenter: center,
      clock: () => now,
      metrics: registry,
    );
    addTearDown(scheduler.dispose);
    var runs = 0;
    scheduler.register(
      job(
        id: 'manual',
        schedule: TaskSchedule.interval(const Duration(hours: 1)),
        precondition: const TaskPrecondition.metric('vault.unlocked'),
        deferWhenUnmet: true,
        onRun: () async {
          runs++;
          return const TaskOutcome.succeeded();
        },
      ),
    );

    now = now.add(const Duration(hours: 1));
    expect(await scheduler.checkDue(), 1);
    expect(scheduler.isDeferred('manual'), isTrue);

    expect(await scheduler.runNow('manual'), isNotNull);
    expect(runs, 1);
    expect(scheduler.isDeferred('manual'), isFalse);

    // 再次延迟后按 owner 取消会一并清理延迟项。
    now = now.add(const Duration(hours: 1));
    expect(await scheduler.checkDue(), 1);
    expect(scheduler.isDeferred('manual'), isTrue);
    scheduler.unregisterOwner('test');
    expect(scheduler.isDeferred('manual'), isFalse);
  });

  test('暂停后不触发，取消后不再触发', () async {
    final scheduler = TaskScheduler(taskCenter: center, clock: () => now);
    addTearDown(scheduler.dispose);
    var runs = 0;
    scheduler.register(
      job(
        id: 'job',
        schedule: TaskSchedule.oneShot(now),
        onRun: () async {
          runs++;
          return const TaskOutcome.succeeded();
        },
      ),
    );

    scheduler.pause();
    expect(await scheduler.checkDue(), 0);
    expect(runs, 0);

    expect(scheduler.unregister('job'), isTrue);
    expect(scheduler.jobs, isEmpty);
    expect(await scheduler.checkDue(), 0);
    expect(runs, 0);
  });

  test('一次性延迟任务仍可从 jobs/nextRunAtOf 观察，并可 runNow 立即执行', () async {
    final gate = ValueNotifier<bool>(false);
    final registry = registryWithGate(gate);
    final scheduler = TaskScheduler(
      taskCenter: center,
      clock: () => now,
      metrics: registry,
    );
    addTearDown(scheduler.dispose);
    var runs = 0;
    final deadline = now.add(const Duration(hours: 1));
    scheduler.register(
      job(
        id: 'deferred-once',
        schedule: TaskSchedule.oneShot(now),
        precondition: const TaskPrecondition.metric('vault.unlocked'),
        deferWhenUnmet: true,
        deferDeadline: deadline,
        onRun: () async {
          runs++;
          return const TaskOutcome.succeeded();
        },
      ),
    );

    expect(await scheduler.checkDue(), 1);
    expect(runs, 0);
    expect(scheduler.isDeferred('deferred-once'), isTrue);
    expect(scheduler.jobs.map((job) => job.id), contains('deferred-once'));
    expect(scheduler.nextRunAtOf('deferred-once'), deadline);

    // 延迟等待期间不会在 checkDue 中被重复触发或重复计数。
    expect(await scheduler.checkDue(), 0);
    expect(runs, 0);
    expect(scheduler.isDeferred('deferred-once'), isTrue);

    final outcome = await scheduler.runNow('deferred-once');
    expect(outcome, isNotNull);
    expect(runs, 1);
    expect(scheduler.isDeferred('deferred-once'), isFalse);
    expect(
      scheduler.jobs.map((job) => job.id),
      isNot(contains('deferred-once')),
    );
    expect(scheduler.nextRunAtOf('deferred-once'), isNull);
  });

  test('一次性延迟任务过期后跳过、回调并移除任务', () async {
    final gate = ValueNotifier<bool>(false);
    final registry = registryWithGate(gate);
    final scheduler = TaskScheduler(
      taskCenter: center,
      clock: () => now,
      metrics: registry,
    );
    addTearDown(scheduler.dispose);
    var expired = 0;
    scheduler.register(
      job(
        id: 'deferred-expire',
        schedule: TaskSchedule.oneShot(now),
        precondition: const TaskPrecondition.metric('vault.unlocked'),
        deferWhenUnmet: true,
        deferDeadline: now.add(const Duration(minutes: 10)),
        onDeferredExpired: () async {
          expired++;
        },
        onRun: () async => const TaskOutcome.succeeded(),
      ),
    );

    expect(await scheduler.checkDue(), 1);
    expect(scheduler.isDeferred('deferred-expire'), isTrue);
    expect(scheduler.jobs.map((job) => job.id), contains('deferred-expire'));

    now = now.add(const Duration(minutes: 11));
    expect(await scheduler.checkDue(), 0);
    expect(expired, 1);
    expect(scheduler.isDeferred('deferred-expire'), isFalse);
    expect(scheduler.jobs, isEmpty);
    expect(scheduler.nextRunAtOf('deferred-expire'), isNull);
    expect(center.records.single.status, TaskStatus.skipped);
    expect(center.records.single.detail, contains('已过期'));
  });
}
