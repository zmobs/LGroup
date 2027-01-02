import 'dart:async';
import 'dart:io';

import 'package:lgroup_calendar_core/lgroup_calendar_core.dart';
import 'package:lgroup_app_kit/modules/dashboard/application/vision_service.dart';
import 'package:lgroup_app_kit/modules/task/runtime/task_manager.dart';
import 'package:lgroup_app_kit/modules/task/runtime/task_submission.dart';
import 'package:lgroup_app_kit/modules/task/scheduler/task_scheduler.dart';
import 'package:lgroup_vision_core/lgroup_vision_core.dart';
import 'package:flutter_test/flutter_test.dart';

class _FakeExecutor implements ObservationExecutor {
  int starts = 0;
  int stops = 0;
  int fetches = 0;
  bool fail = false;

  @override
  Future<void> start(ObservationPoint point) async => starts++;

  @override
  Future<void> stop(ObservationPoint point) async => stops++;

  @override
  Future<ObservationSnapshot> fetch(ObservationPoint point) async {
    fetches++;
    if (fail) {
      throw StateError('boom');
    }
    return ObservationSnapshot(
      pointId: point.id,
      observedAt: DateTime.utc(2026, 12, 21, 1, 15),
      metrics: const <String, MetricSample>{'used': MetricSample.ofNumber(42)},
    );
  }
}

class _BlockingExecutor implements ObservationExecutor {
  final Completer<void> gate = Completer<void>();
  int fetches = 0;

  @override
  Future<void> start(ObservationPoint point) async {}

  @override
  Future<void> stop(ObservationPoint point) async {}

  @override
  Future<ObservationSnapshot> fetch(ObservationPoint point) async {
    fetches++;
    await gate.future;
    return ObservationSnapshot(
      pointId: point.id,
      observedAt: DateTime.utc(2026, 12, 21, 1, 15),
      metrics: const <String, MetricSample>{'used': MetricSample.ofNumber(42)},
    );
  }
}

TaskManager _manager(Directory directory) {
  return TaskManager(
    storageDirectory: directory,
    queueConfig: const TaskQueuePolicyConfig(
      maxConcurrent: 3,
      laneLimits: <String, int>{'default': 8, 'process': 4},
      timeoutGrace: Duration(milliseconds: 50),
    ),
  );
}

ObservationPoint _point({
  Duration interval = const Duration(minutes: 15),
  ObservationCost cost = ObservationCost.normal,
}) {
  return ObservationPoint(
    id: 'demo.point',
    title: '演示观测点',
    owner: 'test',
    action: 'demo.fetch',
    schedule: RecurrenceSchedule.interval(interval),
    cost: cost,
    metrics: const <MetricDescriptor>[
      MetricDescriptor(id: 'used', label: '使用量', unit: '%'),
    ],
  );
}

void main() {
  late Directory tempDirectory;
  late DateTime now;
  late TaskManager taskManager;

  setUp(() async {
    tempDirectory = await Directory.systemTemp.createTemp('vision_service_');
    now = DateTime.utc(2026, 12, 21, 1, 15);
    taskManager = _manager(tempDirectory);
  });

  tearDown(() async {
    taskManager.dispose();
    await taskManager.idle;
    if (await tempDirectory.exists()) {
      await tempDirectory.delete(recursive: true);
    }
  });

  test('按观测点周期采集，规则指标也能钉住采集', () async {
    final scheduler = TaskScheduler(clock: () => now, taskManager: taskManager);
    final service = VisionService(
      scheduler: scheduler,
      taskManager: taskManager,
      cacheDirectory: tempDirectory,
      clock: () => now,
      maxConcurrent: 1,
    );
    final executor = _FakeExecutor();
    service.registerPoint(_point(), executor);
    service.setRuleMetricIds(<String>['demo.point.used']);
    await service.start();
    await service.waitForIdle();

    expect(executor.fetches, 1);
    expect(service.snapshotFor('demo.point')?.metrics['used']?.number, 42);
    expect(service.dashboardMetrics['demo.point.used']?.value, 42);

    await service.runDue(at: now.add(const Duration(minutes: 5)));
    await service.waitForIdle();
    expect(executor.fetches, 1);

    now = now.add(const Duration(minutes: 15));
    await service.runDue(at: now);
    await service.waitForIdle();
    expect(executor.fetches, 2);
    await service.stop();
    scheduler.dispose();
  });

  test('页面不可见且没有规则时按需采集，页面可见后补采', () async {
    final scheduler = TaskScheduler(clock: () => now, taskManager: taskManager);
    final service = VisionService(
      scheduler: scheduler,
      taskManager: taskManager,
      cacheDirectory: tempDirectory,
      clock: () => now,
    );
    final executor = _FakeExecutor();
    service.registerPoint(_point(), executor);
    await service.start();
    await service.waitForIdle();
    expect(executor.fetches, 0);

    service.setVisiblePoints(<String>['demo.point']);
    await service.waitForIdle();
    expect(executor.fetches, 1);
    await service.stop();
    scheduler.dispose();
  });

  test('新服务优先复用未过期缓存，不立即重拉', () async {
    final firstScheduler = TaskScheduler(
      clock: () => now,
      taskManager: taskManager,
    );
    final first = VisionService(
      scheduler: firstScheduler,
      taskManager: taskManager,
      cacheDirectory: tempDirectory,
      clock: () => now,
    );
    final firstExecutor = _FakeExecutor();
    first.registerPoint(_point(), firstExecutor);
    first.setVisiblePoints(<String>['demo.point']);
    await first.start();
    await first.waitForIdle();
    expect(firstExecutor.fetches, 1);
    await first.stop();
    firstScheduler.dispose();

    final secondScheduler = TaskScheduler(
      clock: () => now,
      taskManager: taskManager,
    );
    final second = VisionService(
      scheduler: secondScheduler,
      taskManager: taskManager,
      cacheDirectory: tempDirectory,
      clock: () => now,
    );
    final secondExecutor = _FakeExecutor();
    second.registerPoint(_point(), secondExecutor);
    second.setVisiblePoints(<String>['demo.point']);
    await second.start();
    await second.waitForIdle();

    expect(second.snapshotFor('demo.point')?.metrics['used']?.number, 42);
    expect(secondExecutor.fetches, 0);

    now = now.add(const Duration(minutes: 15));
    await second.runDue(at: now);
    await second.waitForIdle();
    expect(secondExecutor.fetches, 1);
    await second.stop();
    secondScheduler.dispose();
  });

  test('观测采集通过任务模块托管：同定义去重并带优先级/超时', () async {
    final scheduler = TaskScheduler(clock: () => now, taskManager: taskManager);
    final service = VisionService(
      scheduler: scheduler,
      taskManager: taskManager,
      cacheDirectory: tempDirectory,
      clock: () => now,
    );
    final executor = _BlockingExecutor();
    service.registerPoint(
      _point(cost: ObservationCost.high),
      executor,
      alwaysOn: true,
    );

    final refreshing = service.refreshPoint('demo.point');
    for (var i = 0; i < 200; i++) {
      if (taskManager.activeRuns.isNotEmpty && executor.fetches == 1) {
        break;
      }
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    final run = taskManager.activeRuns.single;
    expect(run.spec.definitionId, 'vision:demo.point');
    expect(run.spec.sourceId, VisionService.taskSourceId);
    expect(run.spec.priority.name, 'high');
    expect(run.spec.timeout, service.pointFor('demo.point')!.timeout);
    expect(run.spec.queuePolicy.name, 'skipIfRunning');

    await service.refreshPoint('demo.point');
    expect(executor.fetches, 1, reason: '旧任务未结束时再次刷新应被去重');

    executor.gate.complete();
    await refreshing;
    await service.waitForIdle();
    expect(service.snapshotFor('demo.point')?.metrics['used']?.number, 42);
    expect(taskManager.activeRuns, isEmpty);
    scheduler.dispose();
  });
}
