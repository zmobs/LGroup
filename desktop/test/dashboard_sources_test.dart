import 'dart:io';

import 'package:dobuilder_app_kit/data/app_config.dart';
import 'package:dobuilder_app_kit/modules/dashboard/application/dashboard_service.dart';
import 'package:dobuilder_app_kit/modules/dashboard/domain/dashboard_data_source.dart';
import 'package:dobuilder_app_kit/modules/dashboard/domain/dashboard_metric.dart';
import 'package:dobuilder_app_kit/modules/dashboard/domain/dashboard_panel.dart';
import 'package:dobuilder_app_kit/modules/dashboard/domain/dashboard_refresh_result.dart';
import 'package:dobuilder_app_kit/modules/task/records/task_center_service.dart';
import 'package:dobuilder_app_kit/modules/task/scheduler/task_scheduler.dart';
import 'package:dobuilder_module_core/dobuilder_module_core.dart'
    show DashboardPanelPrefs, DashboardPanelStore;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _MemoryConfig extends AppConfig {
  _MemoryConfig() : super(rootDirectory: Directory.systemTemp);

  List<String> stored = const [];
  List<String> home = const [];
  bool autoRefresh = true;
  int refreshMinutes = 5;

  @override
  Future<List<String>> readDashboardHomePanelIds() async => List.of(home);

  @override
  Future<void> writeDashboardHomePanelIds(List<String> ids) async {
    home = List.of(ids);
  }

  @override
  Future<List<String>> readDashboardPluginIds() async => List.of(stored);

  @override
  Future<void> writeDashboardPluginIds(List<String> ids) async {
    stored = List.of(ids);
  }

  @override
  Future<bool> readDashboardAutoRefresh() async => autoRefresh;

  @override
  Future<void> writeDashboardAutoRefresh(bool enabled) async {
    autoRefresh = enabled;
  }

  @override
  Future<int> readDashboardRefreshMinutes() async => refreshMinutes;

  @override
  Future<void> writeDashboardRefreshMinutes(int minutes) async {
    refreshMinutes = minutes;
  }

  @override
  Future<void> clearDashboardPanelSelection() async {
    home = const [];
    stored = const [];
  }
}

/// 面板配置存储的内存替身：每个测试独立的 `dashboard_panels.json`。
class _MemoryPanelStore extends DashboardPanelStore {
  _MemoryPanelStore() : super(Directory.systemTemp);

  List<String>? ids;

  @override
  Future<DashboardPanelPrefs?> load() async =>
      ids == null ? null : DashboardPanelPrefs(homePanelIds: ids!);

  @override
  Future<void> save(DashboardPanelPrefs prefs) async {
    ids = List.of(prefs.homePanelIds);
  }

  @override
  Future<void> clear() async {
    ids = null;
  }

  @override
  Future<void> setDirectory(Directory directory) async {}
}

/// 流式数据源：只统计 start/stop 次数，不参与任务调度。
class _StreamSource implements DashboardDataSource {
  int starts = 0;
  int stops = 0;
  DashboardRefreshResult? _result;

  @override
  String get id => 'stream';

  @override
  String get title => '流式数据源';

  @override
  bool get isPull => false;

  @override
  Duration? get refreshInterval => null;

  @override
  Listenable get listenable => _notifier;
  final ChangeNotifier _notifier = ChangeNotifier();

  @override
  Future<void> start() async => starts++;

  @override
  Future<void> stop() async => stops++;

  @override
  Future<DashboardRefreshResult> refresh() async =>
      _result ?? DashboardRefreshResult.success(message: '流式数据');

  void emit(DashboardMetric metric) {
    _result = DashboardRefreshResult.success(
      message: '流式指标',
      metrics: {metric.id: metric},
    );
    _notifier.notifyListeners();
  }
}

/// 拉取型数据源：统计刷新次数，由任务调度器按间隔调用。
class _PullSource implements DashboardDataSource {
  int refreshes = 0;

  @override
  String get id => 'pull';

  @override
  String get title => '拉取数据源';

  @override
  bool get isPull => true;

  @override
  Duration? get refreshInterval => null;

  @override
  Listenable get listenable => _notifier;
  final ChangeNotifier _notifier = ChangeNotifier();

  @override
  Future<void> start() async {}

  @override
  Future<void> stop() async {}

  @override
  Future<DashboardRefreshResult> refresh() async {
    refreshes++;
    return DashboardRefreshResult.success(message: '已刷新');
  }
}

DashboardPanel _panel(
  String id, {
  String? dataSourceId,
  List<String> metricIds = const [],
}) {
  return DashboardPanel(
    id: id,
    title: id,
    icon: Icons.circle_outlined,
    dataSourceId: dataSourceId,
    metricIds: metricIds,
  );
}

void main() {
  late Directory tempDirectory;
  late TaskCenterService center;
  late TaskScheduler scheduler;

  setUp(() async {
    tempDirectory = await Directory.systemTemp.createTemp('dashboard_sources_');
    center = TaskCenterService(storageDirectory: tempDirectory);
    scheduler = TaskScheduler(taskCenter: center);
  });

  tearDown(() async {
    scheduler.dispose();
    await center.idle;
    for (var attempt = 0; attempt < 20; attempt++) {
      try {
        if (await tempDirectory.exists()) {
          await tempDirectory.delete(recursive: true);
        }
        return;
      } on FileSystemException {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
    }
  });

  /// 轮询等待异步 attach/load 完成；固定延时在并行跑全量测试时不够稳。
  Future<void> waitFor(bool Function() predicate, String reason) async {
    final deadline = DateTime.now().add(const Duration(seconds: 5));
    while (!predicate()) {
      if (DateTime.now().isAfter(deadline)) {
        fail('等待超时：$reason');
      }
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
  }

  DashboardService createService({
    required _MemoryConfig config,
    required List<DashboardPanel> panels,
    required Map<String, DashboardDataSource> sources,
  }) {
    return DashboardService(
      config: config,
      panelStore: _MemoryPanelStore(),
      panels: panels,
      dataSources: sources,
      scheduler: scheduler,
    );
  }

  test('流式数据源随 attach/detach 启停，不注册刷新任务', () async {
    final stream = _StreamSource();
    final service = createService(
      config: _MemoryConfig()..stored = ['stream'],
      panels: [_panel('stream', dataSourceId: 'stream')],
      sources: {'stream': stream},
    );
    await service.load();

    service.attach();
    await waitFor(() => stream.starts == 1, '流式数据源启动');
    expect(stream.starts, 1);
    expect(service.nextRefreshAt, isNull);
    expect(
      scheduler.jobs.where((job) => job.id == 'dashboard:refresh'),
      isEmpty,
    );

    service.detach();
    await waitFor(() => stream.stops == 1, '流式数据源停止');
    expect(stream.stops, 1);
  });

  test('拉取型数据源的刷新任务随挂载与自动刷新开关注册/取消', () async {
    final pull = _PullSource();
    final config = _MemoryConfig()..stored = ['pull'];
    final service = createService(
      config: config,
      panels: [_panel('pull', dataSourceId: 'pull')],
      sources: {'pull': pull},
    );
    await service.load();

    service.attach();
    await waitFor(() => service.nextRefreshAt != null, '注册拉取刷新任务');
    expect(service.nextRefreshAt, isNotNull);
    expect(
      scheduler.jobs.where((job) => job.id == 'dashboard:refresh'),
      hasLength(1),
    );

    await service.setAutoRefresh(false);
    expect(service.nextRefreshAt, isNull);

    await service.setAutoRefresh(true);
    expect(service.nextRefreshAt, isNotNull);

    service.detach();
    expect(service.nextRefreshAt, isNull);
  });

  test('取消挂载后数据源停止、拉取任务取消', () async {
    final pull = _PullSource();
    final stream = _StreamSource();
    final config = _MemoryConfig()..stored = ['pull', 'stream'];
    final service = createService(
      config: config,
      panels: [
        _panel('pull', dataSourceId: 'pull'),
        _panel('stream', dataSourceId: 'stream'),
      ],
      sources: {'pull': pull, 'stream': stream},
    );
    await service.load();

    service.attach();
    await waitFor(() => stream.starts == 1, '流式数据源启动');
    await waitFor(() => service.nextRefreshAt != null, '注册拉取刷新任务');
    expect(stream.starts, 1);
    expect(service.nextRefreshAt, isNotNull);

    // 新模型下页面固定展示全部面板，`setPanelIds` 只改首页槽位；
    // 停数据源靠「没有人挂载大盘」这个信号。
    service.detach();
    await waitFor(() => stream.stops == 1, '取消挂载后停止数据源');
    expect(stream.stops, 1);
    expect(service.nextRefreshAt, isNull);
    expect(service.attached, isFalse);
  });

  test('快照汇总选中面板、刷新结果与下一次刷新时间', () async {
    final pull = _PullSource();
    final config = _MemoryConfig()..stored = ['pull'];
    final service = createService(
      config: config,
      panels: [_panel('pull', dataSourceId: 'pull')],
      sources: {'pull': pull},
    );
    await service.load();
    service.attach();
    await waitFor(() => service.snapshot.lastRefresh != null, '启动刷新完成');

    final snapshot = service.snapshot;
    expect(snapshot.panels.map((panel) => panel.id), ['pull']);
    expect(snapshot.lastRefresh, isNotNull);
    expect(snapshot.nextRefreshAt, isNotNull);
    expect(snapshot.results.values.single.ok, isTrue);
    expect(pull.refreshes, 1);

    service.detach();
  });

  test('流式数据源的通知会更新快照指标', () async {
    final stream = _StreamSource();
    final service = createService(
      config: _MemoryConfig()..stored = ['stream'],
      panels: [
        _panel('stream', dataSourceId: 'stream', metricIds: ['stream.value']),
      ],
      sources: {'stream': stream},
    );
    await service.load();
    service.attach();
    await waitFor(() => stream.starts == 1, '流式数据源启动');

    final metric = DashboardMetric(
      id: 'stream.value',
      label: '当前值',
      value: 42,
      updatedAt: DateTime.now(),
    );
    stream.emit(metric);
    await waitFor(
      () => service.snapshot.metrics.containsKey(metric.id),
      '指标写入快照',
    );

    expect(service.snapshot.metrics[metric.id]!.value, 42);
    expect(service.snapshot.results['stream']!.ok, isTrue);
    service.detach();
  });
}
