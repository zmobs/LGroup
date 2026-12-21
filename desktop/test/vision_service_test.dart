import 'dart:io';

import 'package:dobuilder_calendar_core/dobuilder_calendar_core.dart';
import 'package:dobuilder_app_kit/modules/dashboard/application/vision_service.dart';
import 'package:dobuilder_app_kit/modules/task/scheduler/task_scheduler.dart';
import 'package:dobuilder_vision_core/dobuilder_vision_core.dart';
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

ObservationPoint _point({Duration interval = const Duration(minutes: 15)}) {
  return ObservationPoint(
    id: 'demo.point',
    title: '演示观测点',
    owner: 'test',
    action: 'demo.fetch',
    schedule: RecurrenceSchedule.interval(interval),
    metrics: const <MetricDescriptor>[
      MetricDescriptor(id: 'used', label: '使用量', unit: '%'),
    ],
  );
}

void main() {
  late Directory tempDirectory;
  late DateTime now;

  setUp(() async {
    tempDirectory = await Directory.systemTemp.createTemp('vision_service_');
    now = DateTime.utc(2026, 12, 21, 1, 15);
  });

  tearDown(() async {
    if (await tempDirectory.exists()) {
      await tempDirectory.delete(recursive: true);
    }
  });

  test('按观测点周期采集，规则指标也能钉住采集', () async {
    final scheduler = TaskScheduler(clock: () => now);
    final service = VisionService(
      scheduler: scheduler,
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
    final scheduler = TaskScheduler(clock: () => now);
    final service = VisionService(
      scheduler: scheduler,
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
    final firstScheduler = TaskScheduler(clock: () => now);
    final first = VisionService(
      scheduler: firstScheduler,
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

    final secondScheduler = TaskScheduler(clock: () => now);
    final second = VisionService(
      scheduler: secondScheduler,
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
}
