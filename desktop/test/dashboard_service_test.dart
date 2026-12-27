import 'dart:io';

import 'package:lgroup_app_kit/core/theme.dart';
import 'package:lgroup_app_kit/data/app_config.dart';
import 'package:lgroup_app_kit/modules/dashboard/application/dashboard_service.dart';
import 'package:lgroup_app_kit/modules/dashboard/domain/dashboard_panel.dart';
import 'package:lgroup_app_kit/modules/dashboard/presentation/dashboard_card_registry.dart';
import 'package:lgroup_app_kit/modules/dashboard/presentation/dashboard_card_ui.dart';
import 'package:lgroup_app_kit/modules/dashboard/presentation/dashboard_panel.dart';
import 'package:lgroup_app_kit/modules/task/scheduler/task_scheduler.dart';
import 'package:lgroup_module_core/lgroup_module_core.dart';
import 'package:lgroup_reminder_core/lgroup_reminder_core.dart'
    show moduleDataRoot;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'support/plugin_panel_fixtures.dart';

DashboardPanel _panel(String id) {
  return DashboardPanel(
    id: id,
    title: id,
    description: id,
    icon: Icons.circle_outlined,
  );
}

/// `testWidgets` 的假异步时钟里真实文件 IO 可能永远不完成，面板测试用内存配置。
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
  Future<void> clearDashboardPanelSelection() async {
    home = const [];
    stored = const [];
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

void main() {
  late Directory tempDirectory;

  setUp(() async {
    tempDirectory = await Directory.systemTemp.createTemp('do_builder_dash_');
  });

  tearDown(() async {
    if (await tempDirectory.exists()) {
      await tempDirectory.delete(recursive: true);
    }
  });

  var configSeq = 0;

  /// 每次调用给一份独立配置目录：迁移用例需要「旧键配置」和「新键配置」互不干扰。
  AppConfig createConfig() {
    configSeq += 1;
    return AppConfig(
      rootDirectory: Directory(p.join(tempDirectory.path, 'config_$configSeq')),
    );
  }

  DashboardService createService({
    required AppConfig config,
    required List<DashboardPanel> panels,
    DashboardPanelStore? panelStore,
  }) {
    return DashboardService(
      config: config,
      panelStore: panelStore,
      panels: panels,
      scheduler: TaskScheduler(),
    );
  }

  DashboardPanelStore storeFor(AppConfig config) =>
      DashboardPanelStore(moduleDataRoot(config.rootDirectory));

  test('normalizes order, duplicates, unknown ids and the widget limit', () {
    final selection = DashboardService.normalizeSelection(
      ['b', 'unknown', 'a', 'b', 'c', 'd', 'e'],
      allowed: ['a', 'b', 'c', 'd', 'e'],
    );

    expect(selection, ['b', 'a', 'c', 'd', 'e']);
  });

  test('normalization can still cap the list at the home row size', () {
    final selection = DashboardService.normalizeSelection(
      ['a', 'b', 'c', 'd', 'e'],
      allowed: ['a', 'b', 'c', 'd', 'e'],
      max: DashboardService.maxWidgets,
    );

    expect(selection, ['a', 'b', 'c', 'd']);
  });

  test(
    'keeps the page complete and the independently selected home row at four',
    () async {
      final config = createConfig();
      final panels = [
        _panel('a'),
        _panel('b'),
        _panel('c'),
        _panel('d'),
        _panel('e'),
      ];
      final service = createService(config: config, panels: panels);

      await service.setHomePanelIds(['b', 'a', 'c', 'd', 'e', 'not-a-panel']);

      expect(service.pagePanels.map((panel) => panel.id).toList(), [
        'a',
        'b',
        'c',
        'd',
        'e',
      ]);
      expect(service.homePanels.map((panel) => panel.id).toList(), [
        'b',
        'a',
        'c',
        'd',
      ]);

      final reloaded = createService(config: config, panels: panels);
      await reloaded.load();
      expect(reloaded.pagePanels, hasLength(5));
      expect(reloaded.homePanelIds, ['b', 'a', 'c', 'd']);
    },
  );

  test('page shows all panels even when there are more than twelve', () async {
    final config = createConfig();
    final panels = [
      for (var index = 0; index < 14; index++) _panel('item-$index'),
    ];
    final service = createService(config: config, panels: panels);

    await service.setHomePanelIds(panels.map((panel) => panel.id));

    expect(service.pagePanels, hasLength(14));
    expect(service.homePanels, hasLength(DashboardService.maxWidgets));
  });

  test('drops unknown home ids and migrates the legacy selection', () async {
    final config = createConfig();
    await config.writeDashboardHomePanelIds(['missing', 'b']);
    final service = createService(
      config: config,
      panels: [_panel('a'), _panel('b')],
    );

    await service.load();
    expect(service.homePanelIds, ['b']);
    // 原始选择迁入模块目录（保留本机未知 id），config.json 旧键清掉。
    expect((await storeFor(config).load())?.homePanelIds, ['missing', 'b']);
    expect(await config.readDashboardHomePanelIds(), isEmpty);

    final legacyConfig = createConfig();
    await legacyConfig.writeDashboardPluginIds(['a', 'missing']);
    final migrated = createService(
      config: legacyConfig,
      panels: [_panel('a'), _panel('b')],
    );
    await migrated.load();
    expect(migrated.homePanelIds, ['a']);
    expect((await storeFor(legacyConfig).load())?.homePanelIds, [
      'a',
      'missing',
    ]);
    expect(await legacyConfig.readDashboardHomePanelIds(), isEmpty);
    expect(await legacyConfig.readDashboardPluginIds(), isEmpty);
  });

  test('默认展示不落盘；显式保存写到模块目录并通知回调', () async {
    final config = createConfig();
    final panels = [
      _panel('a'),
      _panel('b'),
      _panel('c'),
      _panel('d'),
      _panel('e'),
    ];
    final service = createService(config: config, panels: panels);
    await service.load();

    expect(service.homePanelIds, ['a', 'b', 'c', 'd']);
    expect(await storeFor(config).load(), isNull);

    var saved = 0;
    service.onHomePanelsChanged = () => saved++;
    await service.setHomePanelIds(['b', 'a', 'unknown']);
    expect(saved, 1);
    expect(service.homePanelIds, ['b', 'a']);
    expect((await storeFor(config).load())?.homePanelIds, ['b', 'a']);
    expect(await config.readDashboardHomePanelIds(), isEmpty);

    final reloaded = createService(config: config, panels: panels);
    await reloaded.load();
    expect(reloaded.homePanelIds, ['b', 'a']);
  });

  test('同步落地更新顶部展示并保留本机未知 id，不触发本机保存回调', () async {
    final config = createConfig();
    final panels = [_panel('a'), _panel('b')];
    final service = createService(config: config, panels: panels);
    await service.load();
    var saved = 0;
    service.onHomePanelsChanged = () => saved++;

    await storeFor(config)
        .save(const DashboardPanelPrefs(homePanelIds: ['remote_only', 'b']));
    await service.applySyncedHomePanelIds(['remote_only', 'b']);
    expect(service.homePanelIds, ['b']);
    expect((await storeFor(config).load())?.homePanelIds, ['remote_only', 'b']);
    expect(saved, 0);

    // 远端选择全在本机不存在：回退默认展示，但不改写存储。
    await service.applySyncedHomePanelIds(['only_remote']);
    expect(service.homePanelIds, ['a', 'b']);
    expect((await storeFor(config).load())?.homePanelIds, ['remote_only', 'b']);

    // 远端删除 / 没有配置：清掉本地文件后回到默认展示。
    await storeFor(config).clear();
    await service.applySyncedHomePanelIds(const [], stored: false);
    expect(service.homePanelIds, ['a', 'b']);
    expect(saved, 0);
  });

  test('目录切换后重新读取该账号的面板配置', () async {
    final config = createConfig();
    final panels = [_panel('a'), _panel('b')];
    final service = createService(config: config, panels: panels);
    await service.load();
    expect(service.homePanelIds, ['a', 'b']);

    final other = Directory(p.join(tempDirectory.path, 'other_account'));
    await DashboardPanelStore(other)
        .save(const DashboardPanelPrefs(homePanelIds: ['b']));
    await service.updateDirectory(other);
    expect(service.homePanelIds, ['b']);

    final empty = Directory(p.join(tempDirectory.path, 'empty_account'));
    await service.updateDirectory(empty);
    expect(service.homePanelIds, ['a', 'b']);
  });

  test('目录变化：保留已存选择，清理卸载的面板，新面板补到末尾', () async {
    final config = createConfig();
    final store = storeFor(config);
    await store.save(const DashboardPanelPrefs(homePanelIds: ['a', 'b']));
    final service = DashboardService(
      config: config,
      panelStore: store,
      scheduler: TaskScheduler(),
    );
    DashboardService.registerCatalog(panels: [_panel('a'), _panel('b')]);
    await service.applyCatalog(panels: [_panel('a'), _panel('b')]);
    await service.load();
    expect(service.homePanelIds, ['a', 'b']);

    try {
      // 卸载 b、新增 c：b 被清理，c 补到末尾。
      await service.applyCatalog(panels: [_panel('a'), _panel('c')]);
      expect(service.homePanelIds, ['a', 'c']);
      expect((await store.load())?.homePanelIds, ['a', 'c']);
    } finally {
      DashboardService.registerCatalog(panels: const []);
    }
  });

  test('persists auto refresh settings', () async {
    final config = createConfig();
    final panels = [_panel('a')];
    final service = createService(config: config, panels: panels);
    await service.load();

    await service.setAutoRefresh(false);
    await service.setRefreshMinutes(30);

    final reloaded = createService(config: config, panels: panels);
    await reloaded.load();
    expect(reloaded.autoRefresh, isFalse);
    expect(reloaded.refreshMinutes, 30);
  });

  testWidgets('renders only the selected panels without side controls', (
    tester,
  ) async {
    for (final id in <String>['a', 'b']) {
      DashboardCardRegistry.registerDsl(
        id,
        DashboardCardUiBinding(pluginId: 'test', card: testTextCard(id)),
      );
    }
    final service = createService(
      config: _MemoryConfig(),
      panels: [_panel('a'), _panel('b')],
      panelStore: _MemoryPanelStore(),
    );
    await service.setHomePanelIds(['a']);

    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: Scaffold(body: DashboardHomePanel(service: service)),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('a'), findsOneWidget);
    expect(find.text('b'), findsNothing);
    expect(find.text('实时信息'), findsNothing);
    expect(find.text('管理展示'), findsNothing);
    expect(find.text('共 1 项'), findsNothing);
    expect(find.text('空位'), findsNothing);
  });

  testWidgets('points to settings when no panels are selected', (tester) async {
    DashboardCardRegistry.registerDsl(
      'a',
      DashboardCardUiBinding(pluginId: 'test', card: testTextCard('a')),
    );
    final service = createService(
      config: _MemoryConfig(),
      panels: [_panel('a')],
      panelStore: _MemoryPanelStore(),
    );
    await service.setHomePanelIds(const []);

    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: Scaffold(body: DashboardHomePanel(service: service)),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('暂无实时信息面板，点击选择要展示的面板'), findsOneWidget);
    expect(find.text('管理展示'), findsNothing);

    // 空面板本身可点，直接打开顶部面板选择弹窗。
    await tester.tap(find.text('暂无实时信息面板，点击选择要展示的面板'));
    await tester.pumpAndSettle();
    expect(find.text('选择顶部实时面板'), findsOneWidget);
  });

  testWidgets('grows with text scale so compact cards do not overflow', (
    tester,
  ) async {
    DashboardCardRegistry.registerDsl(
      'a',
      DashboardCardUiBinding(pluginId: 'test', card: testTextCard('a')),
    );
    final service = createService(
      config: _MemoryConfig(),
      panels: [_panel('a')],
      panelStore: _MemoryPanelStore(),
    );
    await service.setHomePanelIds(['a']);

    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        builder: (context, child) => MediaQuery.withClampedTextScaling(
          minScaleFactor: 1.5,
          maxScaleFactor: 1.5,
          child: child!,
        ),
        home: Scaffold(body: DashboardHomePanel(service: service)),
      ),
    );
    await tester.pumpAndSettle();

    // 统一最小槽高 140px × 1.5 = 210px，加上面板上下内边距 16px。
    expect(
      tester.getSize(find.byType(DashboardHomePanel)).height,
      closeTo(226, 0.1),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('narrow window shrinks top slots instead of squeezing them', (
    tester,
  ) async {
    DashboardCardRegistry.registerDsl(
      'a',
      DashboardCardUiBinding(pluginId: 'test', card: testTextCard('a')),
    );
    final service = createService(
      config: _MemoryConfig(),
      panels: [_panel('a')],
      panelStore: _MemoryPanelStore(),
    );
    await service.setHomePanelIds(['a']);

    tester.view.physicalSize = const Size(600, 600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: Scaffold(body: DashboardHomePanel(service: service)),
      ),
    );
    await tester.pumpAndSettle();

    // 600 宽：可用 576px，按统一最小槽宽 240px 排 2 列，保持单行：
    // 槽高 140 + 上下内边距 16 = 156。
    expect(
      tester.getSize(find.byType(DashboardHomePanel)).height,
      closeTo(156, 0.1),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('narrow window collapses extra top panels instead of shrinking', (
    tester,
  ) async {
    for (final id in <String>['a', 'b', 'c', 'd']) {
      DashboardCardRegistry.registerDsl(
        id,
        DashboardCardUiBinding(pluginId: 'test', card: testTextCard(id)),
      );
    }
    final service = createService(
      config: _MemoryConfig(),
      panels: [_panel('a'), _panel('b'), _panel('c'), _panel('d')],
      panelStore: _MemoryPanelStore(),
    );
    await service.setHomePanelIds(<String>['a', 'b', 'c', 'd']);

    tester.view.physicalSize = const Size(600, 600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: Scaffold(body: DashboardHomePanel(service: service)),
      ),
    );
    await tester.pumpAndSettle();

    // 600 宽只能放 2 列，但还要留一格给收起提示：保留第 1 个面板 + 「+3」。
    expect(find.text('a'), findsOneWidget);
    expect(find.text('b'), findsNothing);
    expect(find.text('c'), findsNothing);
    expect(find.text('d'), findsNothing);
    expect(find.text('+3'), findsOneWidget);
  });

  test('catalog registered after construction is still visible', () {
    // 组合根里远程机器人会先构造 BotCapabilities，提前触发 DashboardService
    // 单例；此时面板目录尚未注册。服务必须延迟解析目录，否则面板永远为空。
    final service = DashboardService(
      config: _MemoryConfig(),
      scheduler: TaskScheduler(),
    );
    DashboardService.registerCatalog(panels: [_panel('late')]);

    expect(service.availablePanels.map((panel) => panel.id), ['late']);
  });
}
