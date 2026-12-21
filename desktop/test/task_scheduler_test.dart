import 'dart:async';
import 'dart:io';

import 'package:dobuilder_app_kit/models/task_record.dart';
import 'package:dobuilder_app_kit/modules/task/models/task_outcome.dart';
import 'package:dobuilder_app_kit/modules/task/records/task_center_service.dart';
import 'package:dobuilder_app_kit/modules/task/scheduler/scheduled_job.dart';
import 'package:dobuilder_app_kit/modules/task/scheduler/task_schedule.dart';
import 'package:dobuilder_app_kit/modules/task/scheduler/task_scheduler.dart';
import 'package:flutter_test/flutter_test.dart';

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
    );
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
            record.status == TaskStatus.failed &&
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
}
