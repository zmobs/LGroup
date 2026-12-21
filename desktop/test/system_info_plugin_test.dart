import 'dart:convert';
import 'dart:io';

import 'package:dobuilder_app_kit/data/app_config.dart';
import 'package:dobuilder_app_kit/services/plugins/plugin_action.dart';
import 'package:dobuilder_app_kit/services/plugins/system_info_service.dart';
import 'package:dobuilder_app_kit/widgets/plugin_ui/plugin_ui_controller.dart';
import 'package:dobuilder_app_kit/widgets/plugin_ui/plugin_ui_renderer.dart';
import 'package:do_builder/composition/dashboard_catalog.dart';
import 'package:dobuilder_plugin_core/plugin_core.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/plugin_panel_fixtures.dart';
import 'support/plugin_source.dart';

class _MemoryConfig extends AppConfig {
  _MemoryConfig() : super(rootDirectory: Directory.systemTemp);

  Map<String, dynamic> stored = <String, dynamic>{};

  @override
  Future<Map<String, dynamic>> readPluginConfig(String pluginId) async =>
      Map<String, dynamic>.from(stored);

  @override
  Future<void> writePluginConfig(
    String pluginId,
    Map<String, dynamic> values,
  ) async {
    stored = Map<String, dynamic>.from(values);
  }
}

class _NoopDispatcher implements PluginActionDispatcher {
  const _NoopDispatcher();

  @override
  Future<PluginActionResult> dispatch(
    String action,
    Map<String, Object?> params, {
    PluginActionReporter? reporter,
  }) async {
    return const PluginActionResult();
  }
}

PluginUiDocument _cardDocument() {
  final raw = File('$pluginSourceRoot/com.dobuilder.system_info/card.json');
  final result = parsePluginUiDocument(
    jsonDecode(raw.readAsStringSync()),
    allowedActions: const <String>{'dashboard.open_settings'},
  );
  expect(result.issues.where((issue) => issue.isError), isEmpty);
  return result.value!;
}

Map<String, Object?> _metric(double ratio, String status) => <String, Object?>{
  'ratio': ratio,
  'value': ratio * 100,
  'status': status,
};

void main() {
  if (!pluginSourceAvailable) {
    test('缺少 ../../lg-plugin', () {}, skip: 'lg-plugin 未检出，跳过官方插件包用例');
    return;
  }
  test('normalizes the interval from config', () {
    expect(SystemInfoService.normalizeInterval(null), 5);
    expect(SystemInfoService.normalizeInterval('8'), 5);
    expect(SystemInfoService.normalizeInterval(0), 1);
    expect(SystemInfoService.normalizeInterval(999), 60);
    expect(SystemInfoService.normalizeInterval(4.6), 5);
  });

  test('parses a sampled line and rejects malformed output', () {
    final sample = SystemInfoService.parseLine(
      ' 12.3|45.6|6442450944|17179869184|2147483648|536870912 \n',
    );
    expect(sample, isNotNull);
    expect(sample!.cpuPercent, 12.3);
    expect(sample.gpuPercent, 45.6);
    expect(sample.memoryUsedBytes, 6442450944);
    expect(sample.memoryTotalBytes, 17179869184);
    expect(sample.gpuDedicatedBytes, 2147483648);
    expect(sample.gpuSharedBytes, 536870912);
    expect(sample.memoryPercent, closeTo(37.5, 0.01));

    expect(SystemInfoService.parseLine('12|34'), isNull);
    expect(SystemInfoService.parseLine('x|34|1|2|3|4'), isNull);
    expect(SystemInfoService.parseLine(''), isNull);
  });

  test('keeps unavailable counters readable without dividing by zero', () {
    final sample = SystemInfoService.parseLine('-1|-1|-1|-1|-1|-1');
    expect(sample, isNotNull);
    expect(sample!.cpuAvailable, isFalse);
    expect(sample.gpuAvailable, isFalse);
    expect(sample.memoryAvailable, isFalse);
    expect(sample.memoryPercent, -1);

    final clamped = SystemInfoService.parseLine('140|120|8|4|1|1');
    expect(clamped!.cpuPercent, 100);
    expect(clamped.gpuPercent, 100);
    expect(clamped.memoryPercent, 100);
  });

  test('loads the configured interval and saves changes', () async {
    final config = _MemoryConfig();
    final service = SystemInfoService(config: config);
    await service.load();
    expect(service.intervalSeconds, SystemInfoService.defaultIntervalSeconds);

    await service.saveInterval(7);
    expect(config.stored['intervalSeconds'], 7);

    final reloaded = SystemInfoService(config: config);
    await reloaded.load();
    expect(reloaded.intervalSeconds, 7);

    await reloaded.saveInterval(SystemInfoService.defaultIntervalSeconds);
    expect(reloaded.intervalSeconds, SystemInfoService.defaultIntervalSeconds);
    expect(config.stored, isEmpty);
  });

  test('keeps the streaming dashboard source and manifest card', () {
    final panel = builtinDeclaredPanel(DashboardCatalog.systemInfoPanelId);
    expect(panel, isNotNull, reason: '面板应由 lg-plugin manifest 声明');
    expect(panel!.dataSource, DashboardCatalog.systemInfoPanelId);
    expect(panel.cardPath, 'card.json');
    expect(panel.settingsPath, 'ui.json');
    final source =
        DashboardCatalog.dataSources[DashboardCatalog.systemInfoPanelId];
    expect(source, isNotNull);
    expect(source!.isPull, isFalse);
  });

  testWidgets('manifest card shows CPU, GPU and memory progress rows', (
    tester,
  ) async {
    final controller = PluginUiController(
      pluginId: 'com.dobuilder.system_info',
      document: _cardDocument(),
      dispatcher: const _NoopDispatcher(),
      env: const <String, Object?>{'compact': false},
      initialState: <String, Object?>{
        'panel': <String, Object?>{'title': '系统信息'},
        'metrics': <String, Object?>{
          'system_info': <String, Object?>{
            'cpu': _metric(0.123, 'normal'),
            'gpu': _metric(0.456, 'warning'),
            'memory': _metric(0.375, 'error'),
          },
        },
      },
    );
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 400,
            height: 168,
            child: PluginUiRenderer(
              pluginId: 'com.dobuilder.system_info',
              controller: controller,
              node: controller.document.root,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('系统信息'), findsOneWidget);
    expect(find.text('CPU'), findsOneWidget);
    expect(find.text('GPU'), findsOneWidget);
    expect(find.text('内存'), findsOneWidget);
    expect(find.text('12%'), findsOneWidget);
    expect(find.text('46%'), findsOneWidget);
    expect(find.text('38%'), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsNWidgets(3));
    expect(find.byIcon(Icons.settings_outlined), findsOneWidget);
  });

  testWidgets('manifest card shows a waiting hint without metrics', (
    tester,
  ) async {
    final controller = PluginUiController(
      pluginId: 'com.dobuilder.system_info',
      document: _cardDocument(),
      dispatcher: const _NoopDispatcher(),
      env: const <String, Object?>{'compact': false},
      initialState: <String, Object?>{
        'panel': <String, Object?>{'title': '系统信息'},
        'metrics': <String, Object?>{},
      },
    );
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 400,
            height: 108,
            child: PluginUiRenderer(
              pluginId: 'com.dobuilder.system_info',
              controller: controller,
              node: controller.document.root,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('正在采集系统信息…'), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsNothing);
  });
}
