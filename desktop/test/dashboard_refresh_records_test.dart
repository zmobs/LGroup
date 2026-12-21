import 'dart:io';

import 'package:dobuilder_app_kit/data/app_config.dart';
import 'package:dobuilder_app_kit/models/task_record.dart';
import 'package:dobuilder_app_kit/modules/dashboard/application/dashboard_service.dart';
import 'package:dobuilder_app_kit/modules/dashboard/domain/dashboard_data_source.dart';
import 'package:dobuilder_app_kit/modules/dashboard/domain/dashboard_panel.dart';
import 'package:dobuilder_app_kit/modules/dashboard/domain/dashboard_refresh_result.dart';
import 'package:dobuilder_app_kit/modules/task/records/task_center_service.dart';
import 'package:dobuilder_app_kit/modules/task/scheduler/task_scheduler.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

/// 一个拉取型数据源：刷新结果由测试注入。
class _FakeSource implements DashboardDataSource {
  _FakeSource({required this.id, required this.title, required this.onRefresh});

  @override
  final String id;

  @override
  final String title;

  final Future<DashboardRefreshResult> Function() onRefresh;
  final ChangeNotifier _notifier = ChangeNotifier();

  @override
  bool get isPull => true;

  @override
  Duration? get refreshInterval => null;

  @override
  Listenable get listenable => _notifier;

  @override
  Future<void> start() async {}

  @override
  Future<void> stop() async {}

  @override
  Future<DashboardRefreshResult> refresh() => onRefresh();
}

void main() {
  late Directory tempDirectory;
  final centers = <TaskCenterService>[];
  final schedulers = <TaskScheduler>[];

  setUp(() async {
    tempDirectory = await Directory.systemTemp.createTemp(
      'do_builder_dash_records_',
    );
  });

  tearDown(() async {
    for (final scheduler in schedulers) {
      scheduler.dispose();
    }
    schedulers.clear();
    for (final center in centers) {
      await center.idle;
    }
    centers.clear();
    if (await tempDirectory.exists()) {
      await tempDirectory.delete(recursive: true);
    }
  });

  TaskCenterService createCenter() {
    final center = TaskCenterService(storageDirectory: tempDirectory);
    centers.add(center);
    return center;
  }

  Future<DashboardService> createService(
    List<_FakeSource> sources,
    TaskCenterService center,
  ) async {
    final config = AppConfig(
      rootDirectory: Directory(p.join(tempDirectory.path, 'config')),
    );
    await config.writeDashboardPluginIds(
      sources.map((source) => source.id).toList(),
    );
    final scheduler = TaskScheduler(taskCenter: center);
    schedulers.add(scheduler);
    final service = DashboardService(
      config: config,
      panels: [
        for (final source in sources)
          DashboardPanel(
            id: source.id,
            title: source.title,
            icon: Icons.circle_outlined,
            dataSourceId: source.id,
          ),
      ],
      dataSources: {for (final source in sources) source.id: source},
      scheduler: scheduler,
    );
    await service.load();
    return service;
  }

  test(
    'records a successful refresh with trigger, duration and source detail',
    () async {
      final center = createCenter();
      final service = await createService([
        _FakeSource(
          id: 'ok',
          title: '插件 ok',
          onRefresh: () async => DashboardRefreshResult.success(
            message: '额度已更新',
            duration: const Duration(milliseconds: 12),
          ),
        ),
      ], center);

      await service.refreshNow(trigger: DashboardService.triggerTimer);

      expect(center.records, hasLength(1));
      final record = center.records.single;
      expect(record.source, TaskRecordSource.dashboardRefresh);
      expect(record.label, '实时面板刷新');
      expect(record.status, TaskStatus.succeeded);
      expect(record.detail, contains('定时刷新'));
      expect(record.detail, contains('1 个数据源'));
      expect(record.detail, contains('插件 ok'));
      expect(record.detail, contains('额度已更新'));
      expect(record.detail, contains('耗时'));
    },
  );

  test('a failed source or a thrown error marks the refresh failed', () async {
    final center = createCenter();
    final service = await createService([
      _FakeSource(
        id: 'bad',
        title: '数据源 bad',
        onRefresh: () async => DashboardRefreshResult.failure('API Key 无效或已过期'),
      ),
      _FakeSource(
        id: 'boom',
        title: '数据源 boom',
        onRefresh: () async {
          throw StateError('网络炸了');
        },
      ),
    ], center);

    await service.refreshNow(trigger: DashboardService.triggerManual);

    expect(center.records, hasLength(1));
    final record = center.records.single;
    expect(record.status, TaskStatus.failed);
    expect(record.detail, contains('手动刷新'));
    expect(record.detail, contains('2 个数据源'));
    expect(record.detail, contains('API Key 无效或已过期'));
    expect(record.detail, contains('网络炸了'));
  });

  test('startup refresh survives a concurrent task-center load', () async {
    final seed = TaskCenterService(storageDirectory: tempDirectory);
    centers.add(seed);
    seed.recordFinished(
      source: TaskRecordSource.quickTool,
      label: '旧任务',
      status: TaskStatus.succeeded,
    );
    await seed.idle;

    final center = createCenter();
    final pendingLoad = center.load();
    final service = await createService([
      _FakeSource(
        id: 'ok',
        title: '插件 ok',
        onRefresh: () async => DashboardRefreshResult.success(message: '额度已更新'),
      ),
    ], center);

    await service.refreshNow(trigger: DashboardService.triggerStartup);
    await pendingLoad;

    expect(
      center.records.map((record) => record.label).toList(),
      containsAll(['旧任务', '实时面板刷新']),
    );
  });

  test('no pull-type panel produces no record', () async {
    final center = createCenter();
    // 新版大盘页固定展示全部面板，`setPanelIds` 只影响首页顶部槽位；
    // 「没有拉取型数据源」要直接构造一个空目录来验证。
    final service = await createService(<_FakeSource>[], center);

    await service.refreshNow();

    expect(
      center.records
          .map((record) => '${record.label}|${record.detail}')
          .toList(),
      isEmpty,
    );
  });
}
