import 'dart:io';
import 'dart:ui' as ui;

import 'package:lgroup_app_kit/data/app_config.dart';
import 'package:lgroup_app_kit/modules/dashboard/application/dashboard_service.dart';
import 'package:lgroup_app_kit/modules/dashboard/domain/dashboard_card_size.dart';
import 'package:lgroup_app_kit/modules/dashboard/domain/dashboard_data_source.dart';
import 'package:lgroup_app_kit/modules/dashboard/domain/dashboard_metric.dart';
import 'package:lgroup_app_kit/modules/dashboard/domain/dashboard_panel.dart';
import 'package:lgroup_app_kit/modules/dashboard/domain/dashboard_refresh_result.dart';
import 'package:lgroup_app_kit/modules/dashboard/presentation/dashboard_card_registry.dart';
import 'package:lgroup_app_kit/modules/dashboard/presentation/dashboard_card_ui.dart';
import 'package:lgroup_app_kit/modules/dashboard/presentation/dashboard_manager_dialog.dart';
import 'package:lgroup_app_kit/modules/task/records/task_center_service.dart';
import 'package:lgroup_app_kit/modules/task/scheduler/task_scheduler.dart';
import 'package:lgroup_app_kit/services/plugins/plugin_action.dart';
import 'package:lgroup_module_core/lgroup_module_core.dart'
    show DashboardPanelPrefs, DashboardPanelStore;
import 'package:lgroup_plugin_core/plugin_core.dart';
import 'package:flutter/foundation.dart'
    show TargetPlatform, debugDefaultTargetPlatformOverride;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

class _MemoryConfig extends AppConfig {
  _MemoryConfig() : super(rootDirectory: Directory.systemTemp);

  @override
  Future<List<String>> readDashboardHomePanelIds() async => const [];

  @override
  Future<void> writeDashboardHomePanelIds(List<String> ids) async {}

  @override
  Future<List<String>> readDashboardPluginIds() async => const [];

  @override
  Future<void> writeDashboardPluginIds(List<String> ids) async {}

  @override
  Future<bool> readDashboardAutoRefresh() async => false;

  @override
  Future<void> writeDashboardAutoRefresh(bool enabled) async {}

  @override
  Future<int> readDashboardRefreshMinutes() async => 5;

  @override
  Future<void> writeDashboardRefreshMinutes(int minutes) async {}

  @override
  Future<void> clearDashboardPanelSelection() async {}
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

class _FakeSource implements DashboardDataSource {
  @override
  String get id => 'fake';

  @override
  String get title => '假数据源';

  @override
  bool get isPull => true;

  @override
  Duration? get refreshInterval => null;

  final ChangeNotifier _notifier = ChangeNotifier();

  @override
  Listenable get listenable => _notifier;

  @override
  Future<void> start() async {}

  @override
  Future<void> stop() async {}

  @override
  Future<DashboardRefreshResult> refresh() async {
    return DashboardRefreshResult.success(
      message: 'ok',
      metrics: <String, DashboardMetric>{
        'fake.value': DashboardMetric(
          id: 'fake.value',
          label: '数值',
          value: 42,
          unit: '%',
          ratio: 0.42,
          updatedAt: DateTime.now(),
        ),
      },
    );
  }
}

/// 倒计时卡片用的假定时动作执行器：每次调用返回当前 [headline] 与 [switchAt]。
class _TickDispatcher implements PluginActionDispatcher {
  _TickDispatcher({required this.switchAt});

  int calls = 0;
  String headline = '高峰时段';
  int Function() switchAt;

  @override
  Future<PluginActionResult> dispatch(
    String action,
    Map<String, Object?> params, {
    PluginActionReporter? reporter,
  }) async {
    calls++;
    return PluginActionResult(
      state: <String, Object?>{'headline': headline, 'switchAt': switchAt()},
    );
  }
}

class _FlakyDispatcher implements PluginActionDispatcher {
  int calls = 0;
  bool failing = true;

  @override
  Future<PluginActionResult> dispatch(
    String action,
    Map<String, Object?> params, {
    PluginActionReporter? reporter,
  }) async {
    calls++;
    if (failing) {
      return PluginActionResult.failure('离线');
    }
    return const PluginActionResult(
      state: <String, Object?>{'headline': '已恢复'},
    );
  }
}

class _DetailDispatcher implements PluginActionDispatcher {
  @override
  Future<PluginActionResult> dispatch(
    String action,
    Map<String, Object?> params, {
    PluginActionReporter? reporter,
  }) async {
    return const PluginActionResult(state: <String, Object?>{'detail': '动态详情'});
  }
}

PluginUiDocument _document(
  Map<String, Object?> root, {
  Map<String, Object?>? onLoad,
}) {
  final result = parsePluginUiDocument(<String, Object?>{
    'schemaVersion': 1,
    'onLoad': ?onLoad,
    'root': root,
  });
  expect(result.value, isNotNull, reason: result.issues.join('\n'));
  return result.value!;
}

DashboardPanel _panel(String id) => DashboardPanel(
  id: id,
  title: id,
  description: id,
  icon: Icons.circle_outlined,
  metricIds: const <String>['fake.value'],
  dataSourceId: 'fake',
);

DashboardService _service(DashboardPanel panel, TaskScheduler scheduler) =>
    DashboardService(
      config: _MemoryConfig(),
      panelStore: _MemoryPanelStore(),
      panels: <DashboardPanel>[panel],
      dataSources: <String, DashboardDataSource>{'fake': _FakeSource()},
      scheduler: scheduler,
    );

class _CardHost extends StatelessWidget {
  const _CardHost({
    required this.panel,
    required this.service,
    required this.compact,
  });

  final DashboardPanel panel;
  final DashboardService service;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    return DashboardCardRegistry.buildPanel(
      context,
      panel: panel,
      service: service,
      compact: compact,
    );
  }
}

Future<void> _pumpCard(
  WidgetTester tester, {
  required DashboardPanel panel,
  required DashboardService service,
  bool compact = false,
}) {
  return tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: SizedBox(
          width: 320,
          height: 160,
          child: _CardHost(panel: panel, service: service, compact: compact),
        ),
      ),
    ),
  );
}

void main() {
  late Directory tempDirectory;
  late TaskCenterService center;
  late TaskScheduler scheduler;

  setUp(() async {
    tempDirectory = await Directory.systemTemp.createTemp('dashboard_card_ui_');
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

  testWidgets('ui.json 卡片按 metrics 绑定渲染，并按 compact 切换节点', (tester) async {
    final panel = _panel('dsl_binding');
    final service = _service(panel, scheduler);
    await service.load();
    // 任务中心落盘是真 IO，必须放进真实异步区，否则假时钟下永不完成。
    await tester.runAsync(() => service.refreshNow());

    final card = _document(<String, Object?>{
      'type': 'column',
      'children': <Object?>[
        <String, Object?>{
          'type': 'text',
          'text': <String, Object?>{'bind': 'state.metrics.fake.value.value'},
          'testKey': 'value',
        },
        <String, Object?>{
          'type': 'text',
          'text': '仅紧凑',
          'visibleIf': <String, Object?>{'path': 'env.compact', 'equals': true},
          'testKey': 'compact',
        },
      ],
    });
    DashboardCardRegistry.registerDsl(
      panel.id,
      DashboardCardUiBinding(pluginId: 'fake', card: card),
    );

    await _pumpCard(tester, panel: panel, service: service, compact: true);

    expect(find.text('42'), findsOneWidget);
    expect(find.text('仅紧凑'), findsOneWidget);
  });

  testWidgets('卡片宿主注入 state.metric / result 并保留统一内边距', (tester) async {
    final panel = _panel('dsl_metric_result');
    final service = _service(panel, scheduler);
    await service.load();
    await tester.runAsync(() => service.refreshNow());

    final card = _document(<String, Object?>{
      'type': 'column',
      'children': <Object?>[
        <String, Object?>{
          'type': 'text',
          'text': <String, Object?>{
            'bind': 'state.metric.ratio',
            'format': 'percent',
          },
          'testKey': 'ratio',
        },
        <String, Object?>{
          'type': 'text',
          'text': <String, Object?>{'bind': 'state.result.message'},
          'testKey': 'message',
        },
      ],
    });
    DashboardCardRegistry.registerDsl(
      panel.id,
      DashboardCardUiBinding(pluginId: 'fake', card: card),
    );

    await _pumpCard(tester, panel: panel, service: service);

    expect(find.text('42%'), findsOneWidget);
    expect(find.text('ok'), findsOneWidget);
    expect(
      find.byWidgetPredicate(
        (widget) =>
            widget is Padding &&
            widget.padding == const EdgeInsets.fromLTRB(12, 10, 12, 10),
      ),
      findsOneWidget,
    );
  });

  testWidgets('卡片根节点 background 铺满面板', (tester) async {
    final panel = _panel('dsl_background');
    final service = _service(panel, scheduler);
    await service.load();

    final card = _document(<String, Object?>{
      'type': 'column',
      'background': '#FAEDDC',
      'children': <Object?>[
        <String, Object?>{'type': 'text', 'text': '高峰时段'},
      ],
    });
    DashboardCardRegistry.registerDsl(
      panel.id,
      DashboardCardUiBinding(pluginId: 'fake', card: card),
    );

    await _pumpCard(tester, panel: panel, service: service);

    expect(
      find.byWidgetPredicate(
        (widget) =>
            widget is ColoredBox && widget.color == const Color(0xFFFAEDDC),
      ),
      findsOneWidget,
    );
  });

  testWidgets('dashboard.refresh 动作触发宿主刷新', (tester) async {
    final panel = _panel('dsl_refresh');
    final service = _service(panel, scheduler);
    await service.load();

    final dispatcher = DashboardCardDispatcher(
      service: service,
      delegate: null,
      onOpenSettings: null,
    );
    expect(service.lastRefresh, isNull);

    await tester.runAsync(
      () => dispatcher.dispatch('dashboard.refresh', const <String, Object?>{}),
    );

    expect(service.lastRefresh, isNotNull);
  });

  testWidgets('dashboard.open_settings 动作打开配置界面', (tester) async {
    final panel = _panel('dsl_settings');
    final service = _service(panel, scheduler);
    await service.load();

    final card = _document(<String, Object?>{
      'type': 'column',
      'children': <Object?>[
        <String, Object?>{
          'type': 'button',
          'label': '设置',
          'onTap': <String, Object?>{'action': 'dashboard.open_settings'},
        },
      ],
    });
    final settings = _document(<String, Object?>{
      'type': 'column',
      'children': <Object?>[
        <String, Object?>{'type': 'text', 'text': '配置表单'},
      ],
    });
    DashboardCardRegistry.registerDsl(
      panel.id,
      DashboardCardUiBinding(pluginId: 'fake', card: card, settings: settings),
    );

    await _pumpCard(tester, panel: panel, service: service);
    await tester.tap(find.text('设置'));
    await tester.pumpAndSettle();

    expect(find.text('配置表单'), findsOneWidget);
  });

  testWidgets('管理弹窗为有配置界面的面板显示齿轮，保存后复检 isReady', (tester) async {
    var ready = false;
    var readyChecks = 0;
    final panel = DashboardPanel(
      id: 'dsl_manager_settings',
      title: '可配置面板',
      description: '测试',
      icon: Icons.circle_outlined,
      metricIds: const <String>['fake.value'],
      dataSourceId: 'fake',
      isReady: () async {
        readyChecks++;
        return ready;
      },
    );
    final service = _service(panel, scheduler);
    final card = _document(<String, Object?>{'type': 'text', 'text': '卡片'});
    final settings = _document(<String, Object?>{
      'type': 'column',
      'children': <Object?>[
        <String, Object?>{
          'type': 'button',
          'label': '完成',
          'onTap': <String, Object?>{'action': 'ui.close'},
        },
      ],
    });
    DashboardCardRegistry.registerDsl(
      panel.id,
      DashboardCardUiBinding(pluginId: 'fake', card: card, settings: settings),
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: DashboardManagerDialog(service: service)),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byTooltip('配置面板'), findsOneWidget);
    final before = readyChecks;

    await tester.tap(find.byTooltip('配置面板'));
    await tester.pumpAndSettle();
    expect(find.text('完成'), findsOneWidget);

    ready = true;
    await tester.tap(find.text('完成'));
    await tester.pumpAndSettle();

    expect(readyChecks, greaterThan(before));
  });

  testWidgets('倒计时到点后立即补跑 tick，不等下一个周期', (tester) async {
    final panel = _panel('dsl_tick_boundary');
    final service = _service(panel, scheduler);
    await service.load();

    final dispatcher = _TickDispatcher(
      switchAt: () => DateTime.now().millisecondsSinceEpoch - 1000,
    );
    final card = _document(<String, Object?>{
      'type': 'column',
      'children': <Object?>[
        <String, Object?>{
          'type': 'status',
          'text': <String, Object?>{'bind': 'state.headline'},
          'transition': 'fade',
        },
        <String, Object?>{
          'type': 'text',
          'text': <String, Object?>{
            'bind': 'state.switchAt',
            'format': 'countdown',
          },
        },
      ],
    });
    DashboardCardRegistry.registerDsl(
      panel.id,
      DashboardCardUiBinding(
        pluginId: 'fake',
        card: card,
        dispatcher: dispatcher,
        tick: const PluginDashboardTick(action: 'status', intervalSeconds: 30),
      ),
    );

    await _pumpCard(tester, panel: panel, service: service, compact: true);
    await tester.pump();
    expect(dispatcher.calls, 1);
    expect(find.text('高峰时段'), findsOneWidget);

    // 目标时刻已过：下一秒的重绘应补跑 tick 拿到新时段，而不是等 30 秒周期。
    dispatcher.headline = '空闲时段';
    dispatcher.switchAt = () =>
        DateTime.now().add(const Duration(hours: 1)).millisecondsSinceEpoch;
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));

    expect(dispatcher.calls, 2);
    expect(find.text('空闲时段'), findsOneWidget);
    expect(find.text('高峰时段'), findsNothing);
  });

  testWidgets('桌面窗口失焦（inactive）时定时动作继续运行', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    try {
      final panel = _panel('dsl_tick_desktop_inactive');
      final service = _service(panel, scheduler);
      await service.load();

      final dispatcher = _TickDispatcher(
        switchAt: () =>
            DateTime.now().add(const Duration(hours: 1)).millisecondsSinceEpoch,
      );
      final card = _document(<String, Object?>{
        'type': 'column',
        'children': <Object?>[
          <String, Object?>{
            'type': 'status',
            'text': <String, Object?>{'bind': 'state.headline'},
            'transition': 'fade',
          },
        ],
      });
      DashboardCardRegistry.registerDsl(
        panel.id,
        DashboardCardUiBinding(
          pluginId: 'fake',
          card: card,
          dispatcher: dispatcher,
          tick: const PluginDashboardTick(
            action: 'status',
            intervalSeconds: 30,
          ),
        ),
      );

      await _pumpCard(tester, panel: panel, service: service, compact: true);
      await tester.pump();
      expect(dispatcher.calls, 1);

      // Windows 上可见但未聚焦的窗口即 inactive，卡片仍可见，不能停表。
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await tester.pump();
      dispatcher.headline = '空闲时段';
      await tester.pump(const Duration(seconds: 30));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));

      expect(dispatcher.calls, 2);
      expect(find.text('空闲时段'), findsOneWidget);
      expect(find.text('高峰时段'), findsNothing);
    } finally {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets('移动端切到 inactive 时暂停定时动作，恢复后补跑', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    try {
      final panel = _panel('dsl_tick_mobile_inactive');
      final service = _service(panel, scheduler);
      await service.load();

      final dispatcher = _TickDispatcher(
        switchAt: () =>
            DateTime.now().add(const Duration(hours: 1)).millisecondsSinceEpoch,
      );
      final card = _document(<String, Object?>{
        'type': 'column',
        'children': <Object?>[
          <String, Object?>{
            'type': 'status',
            'text': <String, Object?>{'bind': 'state.headline'},
          },
        ],
      });
      DashboardCardRegistry.registerDsl(
        panel.id,
        DashboardCardUiBinding(
          pluginId: 'fake',
          card: card,
          dispatcher: dispatcher,
          tick: const PluginDashboardTick(
            action: 'status',
            intervalSeconds: 30,
          ),
        ),
      );

      await _pumpCard(tester, panel: panel, service: service, compact: true);
      await tester.pump();
      expect(dispatcher.calls, 1);

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await tester.pump();
      dispatcher.headline = '空闲时段';
      await tester.pump(const Duration(seconds: 30));
      await tester.pump();
      expect(dispatcher.calls, 1);
      expect(find.text('高峰时段'), findsOneWidget);

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(dispatcher.calls, 2);
      expect(find.text('空闲时段'), findsOneWidget);
    } finally {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets('紧凑卡片失败用小徽标提示，连续失败后按退避自动恢复', (tester) async {
    final panel = _panel('dsl_tick_backoff');
    final service = _service(panel, scheduler);
    await service.load();

    final dispatcher = _FlakyDispatcher();
    final card = _document(<String, Object?>{
      'type': 'column',
      'children': <Object?>[
        <String, Object?>{
          'type': 'text',
          'text': <String, Object?>{'bind': 'state.headline'},
        },
      ],
    });
    DashboardCardRegistry.registerDsl(
      panel.id,
      DashboardCardUiBinding(
        pluginId: 'fake',
        card: card,
        dispatcher: dispatcher,
        tick: const PluginDashboardTick(action: 'status', intervalSeconds: 30),
      ),
    );

    await _pumpCard(tester, panel: panel, service: service, compact: true);
    await tester.pump();
    expect(dispatcher.calls, 1);
    // 紧凑态不再追加整行错误（会撑破槽位），而是右上角小徽标。
    expect(find.byIcon(Icons.error_outline_rounded), findsOneWidget);

    await tester.pump(const Duration(seconds: 30));
    await tester.pump();
    expect(dispatcher.calls, 2);
    await tester.pump(const Duration(seconds: 30));
    await tester.pump();
    expect(dispatcher.calls, 3);

    // 第三次失败后进入 60 秒退避；恢复后应自动回到正常周期。
    dispatcher.failing = false;
    await tester.pump(const Duration(seconds: 60));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(dispatcher.calls, 4);
    expect(find.byIcon(Icons.error_outline_rounded), findsNothing);
    expect(find.text('已恢复'), findsOneWidget);

    await tester.pump(const Duration(seconds: 30));
    await tester.pump();
    expect(dispatcher.calls, 5);
  });

  testWidgets('卡片根节点 tooltip 支持绑定动态状态', (tester) async {
    final panel = _panel('dsl_tooltip');
    final service = _service(panel, scheduler);
    await service.load();

    final card = _document(<String, Object?>{
      'type': 'column',
      'tooltip': <String, Object?>{'bind': 'state.detail'},
      'children': <Object?>[
        <String, Object?>{'type': 'text', 'text': '正文'},
      ],
    });
    DashboardCardRegistry.registerDsl(
      panel.id,
      DashboardCardUiBinding(
        pluginId: 'fake',
        card: card,
        dispatcher: _DetailDispatcher(),
        tick: const PluginDashboardTick(action: 'status', intervalSeconds: 60),
      ),
    );

    await _pumpCard(tester, panel: panel, service: service, compact: true);
    await tester.pump();

    final messages = tester
        .widgetList<Tooltip>(find.byType(Tooltip))
        .map((tooltip) => tooltip.message)
        .toList();
    expect(messages, contains('动态详情'));
  });

  testWidgets('卡片宿主把真实槽位尺寸注入 env，并在尺寸变化时重新判定', (tester) async {
    final panel = _panel('dsl_size_env');
    final service = _service(panel, scheduler);
    await service.load();

    final card = _document(<String, Object?>{
      'type': 'column',
      'children': <Object?>[
        <String, Object?>{
          'type': 'text',
          'text': '宽槽位内容',
          'visibleIf': <String, Object?>{'path': 'env.width', 'gte': 260},
        },
        <String, Object?>{
          'type': 'text',
          'text': '高槽位内容',
          'visibleIf': <String, Object?>{'path': 'env.height', 'gte': 140},
        },
        <String, Object?>{
          'type': 'text',
          'text': '最小宽度承诺',
          'visibleIf': <String, Object?>{'path': 'env.minWidth', 'gte': 240},
        },
        <String, Object?>{
          'type': 'text',
          'text': '最小高度承诺',
          'visibleIf': <String, Object?>{'path': 'env.minHeight', 'gte': 140},
        },
        <String, Object?>{
          'type': 'text',
          'text': 'xs 档位',
          'visibleIf': <String, Object?>{
            'path': 'env.sizeClass',
            'equals': 'xs',
          },
        },
      ],
    });
    DashboardCardRegistry.registerDsl(
      panel.id,
      DashboardCardUiBinding(pluginId: 'fake', card: card),
    );

    Widget host(double width, double height) => MaterialApp(
      home: Scaffold(
        body: SizedBox(
          width: width,
          height: height,
          child: _CardHost(panel: panel, service: service, compact: false),
        ),
      ),
    );

    await tester.pumpWidget(host(320, 160));
    await tester.pumpAndSettle();
    expect(find.text('宽槽位内容'), findsOneWidget);
    expect(find.text('高槽位内容'), findsOneWidget);
    expect(find.text('最小宽度承诺'), findsOneWidget);
    expect(find.text('最小高度承诺'), findsOneWidget);
    expect(find.text('xs 档位'), findsNothing);

    await tester.pumpWidget(host(200, 100));
    await tester.pumpAndSettle();
    expect(find.text('宽槽位内容'), findsNothing);
    expect(find.text('高槽位内容'), findsNothing);
    expect(find.text('最小宽度承诺'), findsOneWidget);
    expect(find.text('最小高度承诺'), findsOneWidget);
    expect(find.text('xs 档位'), findsOneWidget);
  });

  testWidgets('卡片内容超出槽位高度时纵向滚动兜底而不是直接裁掉', (tester) async {
    final panel = _panel('dsl_overflow');
    final service = _service(panel, scheduler);
    await service.load();

    final card = _document(<String, Object?>{
      'type': 'column',
      'children': <Object?>[
        for (var index = 0; index < 8; index++)
          <String, Object?>{
            'type': 'text',
            'text': '第 $index 行内容',
            'height': 28,
          },
      ],
    });
    DashboardCardRegistry.registerDsl(
      panel.id,
      DashboardCardUiBinding(pluginId: 'fake', card: card),
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 220,
            height: 80,
            child: _CardHost(panel: panel, service: service, compact: true),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.byType(SingleChildScrollView), findsOneWidget);
    expect(find.text('第 0 行内容'), findsOneWidget);
    // 溢出兜底不再静默：滚动条可见，Debug 下还有溢出角标。
    expect(find.byType(Scrollbar), findsOneWidget);
    expect(find.byIcon(Icons.unfold_more_rounded), findsOneWidget);
  });

  testWidgets('卡片内容未溢出时纵向 flex 仍生效，正文在槽位里居中', (tester) async {
    final panel = _panel('dsl_center');
    final service = _service(panel, scheduler);
    await service.load();

    final card = _document(<String, Object?>{
      'type': 'column',
      'align': 'stretch',
      'children': <Object?>[
        <String, Object?>{
          'type': 'column',
          'flex': 1,
          'justify': 'center',
          'align': 'stretch',
          'children': <Object?>[
            <String, Object?>{
              'type': 'text',
              'text': '居中正文',
              'align': 'center',
            },
          ],
        },
      ],
    });
    DashboardCardRegistry.registerDsl(
      panel.id,
      DashboardCardUiBinding(pluginId: 'fake', card: card),
    );

    final key = GlobalKey();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              key: key,
              width: 240,
              height: 140,
              child: _CardHost(panel: panel, service: service, compact: true),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    final box = tester.getRect(find.byKey(key));
    final rect = tester.getRect(find.text('居中正文'));
    expect((rect.center.dy - box.center.dy).abs(), lessThan(1.5));
  });

  testWidgets('卡片基准高度随系统字号缩放（1.0–1.5 倍）', (tester) async {
    Future<double> heightAt(double scale) async {
      late double height;
      await tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: MediaQueryData(textScaler: TextScaler.linear(scale)),
            child: Builder(
              builder: (context) {
                height = dashboardCardHeight(context, base: 168);
                return const SizedBox.shrink();
              },
            ),
          ),
        ),
      );
      return height;
    }

    expect(await heightAt(1.0), closeTo(168, 0.01));
    expect(await heightAt(1.5), closeTo(252, 0.01));
    expect(await heightAt(2.0), closeTo(252, 0.01));

    // 统一最小高度契约：140 × 字号缩放（1.0–1.5 封顶）。
    expect(DashboardCardSizeContract.effectiveMinHeight(1.0), 140);
    expect(DashboardCardSizeContract.effectiveMinHeight(1.5), 210);
    expect(DashboardCardSizeContract.effectiveMinHeight(3.0), 210);
  });

  testWidgets('单张卡片 tick 持续失败不影响同屏其他卡片', (tester) async {
    final failingPanel = _panel('dsl_iso_fail');
    final healthyPanel = _panel('dsl_iso_ok');
    final service = DashboardService(
      config: _MemoryConfig(),
      panelStore: _MemoryPanelStore(),
      panels: <DashboardPanel>[failingPanel, healthyPanel],
      dataSources: <String, DashboardDataSource>{'fake': _FakeSource()},
      scheduler: scheduler,
    );
    await service.load();

    final card = _document(<String, Object?>{
      'type': 'column',
      'children': <Object?>[
        <String, Object?>{
          'type': 'text',
          'text': <String, Object?>{'bind': 'state.headline'},
        },
      ],
    });
    final failingBinding = DashboardCardUiBinding(
      pluginId: 'plug.fail',
      card: card,
      dispatcher: _FlakyDispatcher(),
      tick: const PluginDashboardTick(action: 'status', intervalSeconds: 30),
    );
    final healthyDispatcher = _TickDispatcher(
      switchAt: () => DateTime.now().millisecondsSinceEpoch + 60000,
    );
    final healthyBinding = DashboardCardUiBinding(
      pluginId: 'plug.ok',
      card: card,
      dispatcher: healthyDispatcher,
      tick: const PluginDashboardTick(action: 'status', intervalSeconds: 30),
    );
    DashboardCardRegistry.registerDsl(failingPanel.id, failingBinding);
    DashboardCardRegistry.registerDsl(healthyPanel.id, healthyBinding);
    addTearDown(() {
      DashboardCardRegistry.unregisterDsl(failingPanel.id);
      DashboardCardRegistry.unregisterDsl(healthyPanel.id);
    });

    Widget host(DashboardPanel panel, DashboardCardUiBinding binding) {
      return SizedBox(
        width: 320,
        height: 160,
        child: DashboardCardUiHost(
          binding: binding,
          service: service,
          panel: panel,
          compact: false,
        ),
      );
    }

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Column(
            children: <Widget>[
              host(failingPanel, failingBinding),
              host(healthyPanel, healthyBinding),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('离线'), findsOneWidget);
    expect(find.text('高峰时段'), findsOneWidget);
    expect(healthyDispatcher.calls, greaterThan(0));
  });

  testWidgets('卡片宿主子树真正绘制到画布，而不是只有组件树节点', (tester) async {
    final panel = _panel('dsl_paint_contract');
    final service = _service(panel, scheduler);
    await service.load();
    final card = _document(<String, Object?>{
      'type': 'column',
      'children': <Object?>[
        <String, Object?>{'type': 'text', 'text': '卡片已绘制'},
      ],
    });
    DashboardCardRegistry.registerDsl(
      panel.id,
      DashboardCardUiBinding(pluginId: 'fake', card: card),
    );
    addTearDown(() => DashboardCardRegistry.unregisterDsl(panel.id));

    const surfaceKey = Key('host-paint-surface');
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: RepaintBoundary(
              key: surfaceKey,
              child: SizedBox(
                width: 240,
                height: 140,
                child: _CardHost(panel: panel, service: service, compact: true),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('卡片已绘制'), findsOneWidget);

    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(surfaceKey),
    );
    final data = await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 1.0);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
      image.dispose();
      return bytes;
    });
    expect(data, isNotNull);
    final bytes = data!.buffer.asUint8List();
    var painted = 0;
    for (var i = 3; i < bytes.length; i += 4) {
      if (bytes[i] > 0) {
        painted++;
      }
    }
    expect(painted, greaterThan(20), reason: '卡片内容没有真正绘制出来');
  });
}
