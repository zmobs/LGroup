import 'dart:io';

import 'package:lgroup/composition/vision_points_bridge.dart';
import 'package:lgroup_app_kit/modules/dashboard/application/vision_service.dart';
import 'package:lgroup_app_kit/modules/task/runtime/task_manager.dart';
import 'package:lgroup_plugin_engine/lgroup_plugin_engine.dart';
import 'package:lgroup_calendar_core/lgroup_calendar_core.dart';
import 'package:lgroup_plugin_core/plugin_core.dart';
import 'package:lgroup_vision_core/lgroup_vision_core.dart';
import 'package:flutter_test/flutter_test.dart';

/// 计数调度器：验证观测点停止/注销时真的释放了 QuickJS 引擎。
final class _CountingDispatcher implements DisposablePluginActionDispatcher {
  int disposed = 0;

  @override
  Future<PluginActionResult> dispatch(
    String action,
    Map<String, Object?> params, {
    PluginActionReporter? reporter,
  }) async {
    return const PluginActionResult(
      state: <String, Object?>{'usedPercent': 42},
    );
  }

  @override
  void dispose() => disposed += 1;
}

/// P3 验收：卸载插件后其观测点从注册表消失并停止采集。
///
/// 桥接的同步逻辑按给定插件条目驱动，不依赖 PluginCatalogService 单例，
/// 这里直接构造条目验证注册 / 幂等 / 定义变更 / 卸载清理 / 禁用跳过。
void main() {
  late Directory tempDir;
  late VisionService vision;
  late TaskManager taskManager;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('vision-bridge-test');
    taskManager = TaskManager(storageDirectory: tempDir);
    vision = VisionService(cacheDirectory: tempDir, taskManager: taskManager);
  });

  tearDown(() async {
    taskManager.dispose();
    await taskManager.idle;
    tempDir.deleteSync(recursive: true);
  });

  PluginHostEntry entryWithPoints({
    required List<Map<String, Object?>> points,
    String pluginId = 'com.example.quota',
    bool enabled = true,
  }) {
    final result = parsePluginManifest(<String, Object?>{
      'schemaVersion': 1,
      'apiVersion': 1,
      'id': pluginId,
      'name': '示例额度',
      'version': '1.0.0',
      'uses': <String>['example.fetch'],
      'ui': 'ui.json',
      'vision': <String, Object?>{'points': points},
    });
    final manifest = result.value;
    if (manifest == null) {
      throw StateError('测试 manifest 解析失败：${result.issues.join('；')}');
    }
    return PluginHostEntry(
      manifest: manifest,
      source: PluginEntrySource.installed,
      assets: PluginPackageAssets.asset('plugins/$pluginId'),
      enabled: enabled,
    );
  }

  Map<String, Object?> pointDeclaration({
    String id = 'rolling',
    int intervalSeconds = 300,
  }) {
    return <String, Object?>{
      'id': id,
      'title': '滚动额度',
      'description': '5 小时滚动窗口额度',
      'mode': 'pull',
      'action': 'example.fetch',
      'schedule': <String, Object?>{
        'kind': 'interval',
        'seconds': intervalSeconds,
      },
      'primaryMetricId': 'usedPercent',
      'metrics': <Object?>[
        <String, Object?>{
          'id': 'usedPercent',
          'label': '已用百分比',
          'kind': 'number',
          'role': 'gauge',
          'unit': '%',
          'min': 0,
          'max': 100,
          'polarity': 'higherIsWorse',
          'bands': <Object?>[
            <String, Object?>{'at': 80, 'severity': 'warning'},
            <String, Object?>{'at': 100, 'severity': 'critical'},
          ],
        },
      ],
    };
  }

  test('注册插件观测点，声明 id 自动加插件命名空间前缀', () {
    final entry = entryWithPoints(
      points: <Map<String, Object?>>[pointDeclaration()],
    );

    PluginVisionPointBridge.syncEntries(
      vision: vision,
      entries: <PluginHostEntry>[entry],
      dataDirectory: tempDir,
    );

    final point = vision.pointFor('com.example.quota.rolling');
    expect(point, isNotNull);
    expect(point!.title, '滚动额度');
    expect(point.owner, 'com.example.quota');
    expect(point.builtin, isFalse);
    expect(point.primaryId, 'usedPercent');
    expect(point.metric('usedPercent'), isNotNull);
    expect(point.metric('usedPercent')!.unit, '%');
    // 声明里已带完整命名空间时不重复加前缀。
    final entry2 = entryWithPoints(
      points: <Map<String, Object?>>[
        pointDeclaration(id: 'com.example.quota.rolling'),
      ],
    );
    PluginVisionPointBridge.syncEntries(
      vision: vision,
      entries: <PluginHostEntry>[entry2],
      dataDirectory: tempDir,
    );
    expect(vision.pointFor('com.example.quota.rolling'), isNotNull);
  });

  test('重复同步幂等，不产生重复注册', () {
    final entry = entryWithPoints(
      points: <Map<String, Object?>>[pointDeclaration()],
    );

    void sync() {
      PluginVisionPointBridge.syncEntries(
        vision: vision,
        entries: <PluginHostEntry>[entry],
        dataDirectory: tempDir,
      );
    }

    sync();
    sync();
    expect(
      vision.points.where((point) => point.id == 'com.example.quota.rolling'),
      hasLength(1),
    );
  });

  test('定义变更后原子替换注册表条目', () {
    final entry = entryWithPoints(
      points: <Map<String, Object?>>[pointDeclaration(intervalSeconds: 300)],
    );
    PluginVisionPointBridge.syncEntries(
      vision: vision,
      entries: <PluginHostEntry>[entry],
      dataDirectory: tempDir,
    );
    expect(vision.pointFor('com.example.quota.rolling'), isNotNull);

    final changed = entryWithPoints(
      points: <Map<String, Object?>>[pointDeclaration(intervalSeconds: 900)],
    );
    PluginVisionPointBridge.syncEntries(
      vision: vision,
      entries: <PluginHostEntry>[changed],
      dataDirectory: tempDir,
    );
    final point = vision.pointFor('com.example.quota.rolling');
    expect(point, isNotNull);
    expect(point!.schedule.kind, ScheduleKind.interval);
    expect(point.schedule.interval, const Duration(seconds: 900));
    expect(
      vision.points.where((item) => item.id == 'com.example.quota.rolling'),
      hasLength(1),
    );
  });

  test('卸载插件后观测点从注册表消失', () {
    final entry = entryWithPoints(
      points: <Map<String, Object?>>[pointDeclaration()],
    );
    PluginVisionPointBridge.syncEntries(
      vision: vision,
      entries: <PluginHostEntry>[entry],
      dataDirectory: tempDir,
    );
    expect(vision.pointFor('com.example.quota.rolling'), isNotNull);

    PluginVisionPointBridge.syncEntries(
      vision: vision,
      entries: const <PluginHostEntry>[],
      dataDirectory: tempDir,
    );
    expect(vision.pointFor('com.example.quota.rolling'), isNull);
  });

  test('禁用条目不注册，重新启用后恢复', () {
    final disabled = entryWithPoints(
      points: <Map<String, Object?>>[pointDeclaration()],
      enabled: false,
    );
    PluginVisionPointBridge.syncEntries(
      vision: vision,
      entries: <PluginHostEntry>[disabled],
      dataDirectory: tempDir,
    );
    expect(vision.pointFor('com.example.quota.rolling'), isNull);

    final enabled = entryWithPoints(
      points: <Map<String, Object?>>[pointDeclaration()],
    );
    PluginVisionPointBridge.syncEntries(
      vision: vision,
      entries: <PluginHostEntry>[enabled],
      dataDirectory: tempDir,
    );
    expect(vision.pointFor('com.example.quota.rolling'), isNotNull);
  });

  ObservationPoint countingPoint() {
    return ObservationPoint(
      id: 'com.example.quota.counting',
      title: '计数观测点',
      owner: 'com.example.quota',
      metrics: const <MetricDescriptor>[
        MetricDescriptor(id: 'usedPercent', label: '已用百分比', unit: '%'),
      ],
      schedule: RecurrenceSchedule.interval(const Duration(seconds: 300)),
      action: 'example.fetch',
    );
  }

  test('start → fetch → stop 释放调度器，再次 start 可重新采集', () async {
    final created = <_CountingDispatcher>[];
    final executor = PluginVisionPointExecutor(
      pluginId: 'com.example.quota',
      dispatcherFactory: () {
        final dispatcher = _CountingDispatcher();
        created.add(dispatcher);
        return dispatcher;
      },
    );
    final point = countingPoint();

    await executor.start(point);
    final first = await executor.fetch(point);
    expect(first.freshness, Freshness.fresh, reason: first.error);
    await executor.stop(point);
    expect(created.single.disposed, 1, reason: 'stop 必须释放 QuickJS 引擎');

    await executor.start(point);
    expect(created, hasLength(2));
    final second = await executor.fetch(point);
    expect(second.freshness, Freshness.fresh, reason: second.error);
    await executor.stop(point);
    expect(created.last.disposed, 1);
  });

  test('注销观测点时释放执行器持有的调度器（未走过 stop 也兜住）', () async {
    final created = <_CountingDispatcher>[];
    final point = countingPoint();
    vision.registerPoint(
      point,
      PluginVisionPointExecutor(
        pluginId: 'com.example.quota',
        dispatcherFactory: () {
          final dispatcher = _CountingDispatcher();
          created.add(dispatcher);
          return dispatcher;
        },
      ),
      alwaysOn: true,
    );
    await vision.start();
    await vision.waitForIdle();
    await vision.refreshPoint(point.id);
    expect(created, hasLength(1));

    vision.unregisterPoint(point.id);
    await Future<void>.delayed(Duration.zero);
    expect(created.single.disposed, 1);
    await vision.stop();
  });
}
