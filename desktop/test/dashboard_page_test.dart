import 'dart:io';

import 'package:lgroup_app_kit/core/theme.dart';
import 'package:lgroup_app_kit/data/app_config.dart';
import 'package:lgroup_app_kit/modules/dashboard/application/dashboard_service.dart';
import 'package:lgroup_app_kit/modules/dashboard/domain/dashboard_panel.dart';
import 'package:lgroup_app_kit/modules/dashboard/presentation/dashboard_card_registry.dart';
import 'package:lgroup_app_kit/modules/dashboard/presentation/dashboard_card_ui.dart';
import 'package:lgroup_app_kit/modules/dashboard/presentation/dashboard_page.dart';
import 'package:lgroup_app_kit/modules/task/scheduler/task_scheduler.dart';
import 'package:lgroup_app_kit/widgets/pane_viewport.dart';
import 'package:lgroup_module_core/lgroup_module_core.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/pane_layout_matrix.dart';
import 'support/plugin_panel_fixtures.dart';

class _MemoryConfig extends AppConfig {
  _MemoryConfig() : super(rootDirectory: Directory.systemTemp);

  List<String> stored = const [];
  List<String> home = const [];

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
  Future<void> clearDashboardPanelSelection() async {
    home = const [];
    stored = const [];
  }

  @override
  Future<bool> readDashboardAutoRefresh() async => false;

  @override
  Future<void> writeDashboardAutoRefresh(bool enabled) async {}

  @override
  Future<int> readDashboardRefreshMinutes() async => 5;

  @override
  Future<void> writeDashboardRefreshMinutes(int minutes) async {}
}

/// 面板配置存储的内存替身：`testWidgets` 假时钟里不做真实文件 IO。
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

DashboardPanel _panel(String id, {int priority = 0}) {
  return DashboardPanel(
    id: id,
    title: id,
    description: id,
    icon: Icons.circle_outlined,
    priority: priority,
  );
}

DashboardService _service(List<DashboardPanel> panels) {
  return DashboardService(
    config: _MemoryConfig(),
    panelStore: _MemoryPanelStore(),
    panels: panels,
    scheduler: TaskScheduler(),
  );
}

void main() {
  testWidgets('shows every selected panel, not only the home row', (
    tester,
  ) async {
    final panels = [
      for (var index = 0; index < 6; index++) _panel('panel-$index'),
    ];
    for (final panel in panels) {
      DashboardCardRegistry.registerDsl(
        panel.id,
        DashboardCardUiBinding(pluginId: 'test', card: testTextCard(panel.id)),
      );
    }
    final service = _service(panels);
    await service.setHomePanelIds(panels.map((panel) => panel.id));

    var managed = 0;
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: Scaffold(
          body: DashboardPage(
            service: service,
            isActive: false,
            onOpenManager: () => managed++,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    for (var index = 0; index < 6; index++) {
      expect(find.text('panel-$index'), findsOneWidget);
    }
    expect(find.text('千里眼'), findsOneWidget);
    expect(find.textContaining('全部 6 块'), findsOneWidget);
    expect(find.text('新建提醒'), findsNothing);
    expect(find.text('条件提醒'), findsNothing);

    await tester.tap(find.text('管理面板').first);
    await tester.pumpAndSettle();
    expect(managed, 1);
  });

  testWidgets('shows an empty state with a manage entry', (tester) async {
    // 新模型下页面固定展示全部面板：只有「一个面板都没有」才是空状态。
    final service = _service(const []);

    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: Scaffold(
          body: DashboardPage(
            service: service,
            isActive: false,
            onOpenManager: () {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('千里眼还没有可用面板'), findsOneWidget);
    expect(find.text('管理面板'), findsWidgets);
  });

  testWidgets('shows the first twelve panels and expands on demand', (
    tester,
  ) async {
    final panels = [
      // 面板按 priority 排序展示，这里让顺序与下标一致，断言才稳定。
      for (var index = 0; index < 14; index++)
        _panel('panel-$index', priority: index),
    ];
    for (final panel in panels) {
      DashboardCardRegistry.registerDsl(
        panel.id,
        DashboardCardUiBinding(pluginId: 'test', card: testTextCard(panel.id)),
      );
    }
    final service = _service(panels);
    await service.setHomePanelIds(const []);

    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: Scaffold(
          body: DashboardPage(
            service: service,
            isActive: false,
            onOpenManager: () {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    for (var index = 0; index < 12; index++) {
      expect(find.text('panel-$index'), findsOneWidget);
    }
    expect(find.text('panel-12'), findsNothing);
    final expandLabel = find.text('显示全部 14 块面板');
    expect(expandLabel, findsOneWidget);

    // 按钮在首屏可见区域之下，先滚到可见位置再点（否则 tap 会打空）。
    await tester.ensureVisible(expandLabel);
    await tester.pumpAndSettle();
    await tester.tap(expandLabel);
    await tester.pumpAndSettle();
    expect(find.text('panel-13'), findsOneWidget);
  });

  testWidgets('千里眼在分栏宽度矩阵下不溢出', (tester) async {
    final panels = [for (var index = 0; index < 3; index++) _panel('m-$index')];
    for (final panel in panels) {
      DashboardCardRegistry.registerDsl(
        panel.id,
        DashboardCardUiBinding(pluginId: 'test', card: testTextCard(panel.id)),
      );
    }
    final service = _service(panels);
    await service.setHomePanelIds(panels.map((panel) => panel.id).toList());

    await expectPaneLayoutMatrix(tester, (width) {
      return PaneViewport(
        child: DashboardPage(
          key: ValueKey<String>('dashboard-$width'),
          service: service,
          isActive: false,
          onOpenManager: () {},
        ),
      );
    }, settle: true);
  });
}
