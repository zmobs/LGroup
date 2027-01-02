import 'dart:io';

import 'package:lgroup_app_kit/modules/dashboard/application/vision_service.dart';
import 'package:lgroup_app_kit/modules/task/runtime/task_manager.dart';
import 'package:lgroup_app_kit/modules/task/scheduler/task_scheduler.dart';
import 'package:lgroup_calendar_core/lgroup_calendar_core.dart';
import 'package:lgroup_vision_core/lgroup_vision_core.dart';
import 'package:flutter_test/flutter_test.dart';

class _CountingExecutor implements ObservationExecutor {
  int fetches = 0;

  @override
  Future<void> start(ObservationPoint point) async {}

  @override
  Future<void> stop(ObservationPoint point) async {}

  @override
  Future<ObservationSnapshot> fetch(ObservationPoint point) async {
    fetches++;
    return ObservationSnapshot(
      pointId: point.id,
      observedAt: DateTime.utc(2026, 12, 27, 1),
      metrics: const <String, MetricSample>{
        'used': MetricSample(number: 42, text: '42'),
      },
    );
  }
}

ObservationPoint _point() {
  return ObservationPoint(
    id: 'demo.point',
    title: '示例观测点',
    owner: 'test',
    action: 'demo.fetch',
    schedule: RecurrenceSchedule.interval(const Duration(minutes: 15)),
    metrics: const <MetricDescriptor>[
      MetricDescriptor(id: 'used', label: '用量', unit: '%'),
    ],
  );
}

void main() {
  test('插件依赖观测点声明会产生需求并可按快照读取', () async {
    final directory = await Directory.systemTemp.createTemp('vision_dep_');
    final taskManager = TaskManager(storageDirectory: directory);
    addTearDown(() async {
      taskManager.dispose();
      await taskManager.idle;
      await directory.delete(recursive: true);
    });
    final scheduler = TaskScheduler(
      clock: () => DateTime.utc(2026, 12, 27, 1),
      taskManager: taskManager,
    );
    final service = VisionService(
      scheduler: scheduler,
      taskManager: taskManager,
      cacheDirectory: directory,
      clock: () => DateTime.utc(2026, 12, 27, 1),
    );
    final executor = _CountingExecutor();
    service.registerPoint(_point(), executor, alwaysOn: false);
    service.registerPointData(
      'demo.point',
      () => <String, Object?>{'version': '2026-2027'},
    );
    await service.start();
    await service.waitForIdle();
    expect(executor.fetches, 0);

    service.setDependencyPoints(<String>['demo.point']);
    await service.waitForIdle();
    expect(executor.fetches, 1);

    final payload = await service.snapshotPayload('demo.point');
    expect(payload, isNotNull);
    expect(payload!['pointId'], 'demo.point');
    expect(payload['data'], <String, Object?>{'version': '2026-2027'});
    final metrics = payload['metrics']! as Map<String, Object?>;
    expect((metrics['used']! as Map<String, Object?>)['value'], 42);

    await service.stop();
    scheduler.dispose();
  });
}
