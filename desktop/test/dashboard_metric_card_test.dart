import 'dart:io';

import 'package:dobuilder_app_kit/core/theme.dart';
import 'package:dobuilder_app_kit/data/app_config.dart';
import 'package:dobuilder_app_kit/modules/dashboard/application/dashboard_service.dart';
import 'package:dobuilder_app_kit/modules/dashboard/domain/dashboard_data_source.dart';
import 'package:dobuilder_app_kit/modules/dashboard/domain/dashboard_metric.dart';
import 'package:dobuilder_app_kit/modules/dashboard/domain/dashboard_panel.dart';
import 'package:dobuilder_app_kit/modules/dashboard/domain/dashboard_refresh_result.dart';
import 'package:dobuilder_app_kit/modules/dashboard/presentation/cards/dashboard_metric_card.dart';
import 'package:dobuilder_app_kit/modules/task/scheduler/task_scheduler.dart';
import 'package:dobuilder_module_core/dobuilder_module_core.dart'
    show DashboardPanelStore;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _MemoryConfig extends AppConfig {
  _MemoryConfig() : super(rootDirectory: Directory.systemTemp);

  @override
  Future<bool> readDashboardAutoRefresh() async => false;

  @override
  Future<int> readDashboardRefreshMinutes() async => 5;

  @override
  Future<List<String>> readDashboardHomePanelIds() async => const [];

  @override
  Future<List<String>> readDashboardPluginIds() async => const [];
}

class _MemoryPanelStore extends DashboardPanelStore {
  _MemoryPanelStore() : super(Directory.systemTemp);

  @override
  Future<void> setDirectory(Directory directory) async {}
}

class _Source implements DashboardDataSource {
  final ChangeNotifier _notifier = ChangeNotifier();

  @override
  String get id => 'demo';

  @override
  String get title => '演示数据源';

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
  Future<DashboardRefreshResult> refresh() async {
    final now = DateTime.now();
    return DashboardRefreshResult.success(
      message: 'ok',
      metrics: <String, DashboardMetric>{
        'demo.primary': DashboardMetric(
          id: 'demo.primary',
          label: '主指标',
          value: 12,
          unit: '%',
          updatedAt: now,
        ),
        'demo.secondary': DashboardMetric(
          id: 'demo.secondary',
          label: '次指标',
          value: 94,
          unit: '%',
          status: DashboardMetricStatus.error,
          updatedAt: now,
        ),
      },
    );
  }
}

void main() {
  testWidgets('首页只展示主指标，角标点开弹窗列出全部指标', (tester) async {
    final service = DashboardService(
      config: _MemoryConfig(),
      panelStore: _MemoryPanelStore(),
      panels: <DashboardPanel>[
        const DashboardPanel(
          id: 'demo',
          title: '演示观测点',
          icon: Icons.speed_rounded,
          dataSourceId: 'demo',
          metricIds: <String>['demo.primary', 'demo.secondary'],
          display: DashboardDisplayKind.number,
        ),
      ],
      dataSources: <String, DashboardDataSource>{'demo': _Source()},
      scheduler: TaskScheduler(),
    );
    await service.refreshDataSource('demo');

    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: Scaffold(
          body: SizedBox(
            width: 320,
            height: 180,
            child: DashboardMetricCard(
              service: service,
              panel: service.pagePanels.single,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('主指标'), findsOneWidget);
    expect(find.text('2 项'), findsOneWidget);
    expect(find.text('次指标'), findsNothing);

    await tester.tap(find.text('2 项'));
    await tester.pumpAndSettle();

    expect(find.text('次指标'), findsOneWidget);
    expect(find.text('异常'), findsOneWidget);
    expect(find.text('关闭'), findsOneWidget);
  });
}
