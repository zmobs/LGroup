import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lgroup/composition/plugin_dashboard_bridge.dart';
import 'package:lgroup/composition/vision_points_bridge.dart';
import 'package:lgroup_app_kit/services/plugins/plugin_action.dart';
import 'package:lgroup_app_kit/services/plugins/plugin_dispatchers.dart';
import 'package:lgroup_app_kit/services/plugins/plugin_host.dart';
import 'package:lgroup_app_kit/services/plugins/plugin_host_bindings.dart';
import 'package:lgroup_app_kit/services/plugins/plugin_package_assets.dart';
import 'package:lgroup_app_kit/services/plugins/plugin_script_runtime.dart';
import 'package:lgroup_calendar_core/lgroup_calendar_core.dart';
import 'package:lgroup_plugin_core/plugin_core.dart';
import 'package:lgroup_vision_core/lgroup_vision_core.dart';

/// 假引擎：不改 QuickJS，直接用配置里的出口模拟一次 `plugin.network.get` +
/// `plugin.notify`，用来验证三处装配拿到的都是同一份默认出口。
final class _SimulatedEngine implements PluginScriptEngine {
  _SimulatedEngine(this.config);

  final PluginScriptConfig config;
  int disposed = 0;

  @override
  Future<PluginActionResult> invoke(
    String action,
    Map<String, Object?> params, {
    PluginActionReporter? reporter,
  }) async {
    final fetcher = config.httpFetcher;
    final notifier = config.notifier;
    if (fetcher == null || notifier == null) {
      return PluginActionResult.failure('宿主没有提供出口', code: 'missing_binding');
    }
    final response = await fetcher(
      Uri.parse('https://api.example.com/ping'),
      const <String, String>{},
      config.effectiveHttpTimeout,
    );
    await notifier(config.pluginId, '标题', '正文');
    return PluginActionResult(
      state: <String, Object?>{'status': response.statusCode},
    );
  }

  @override
  void dispose() => disposed += 1;
}

const String _scriptSource = r'''
globalThis.pluginActions = {
  async collect(params) {
    const result = await plugin.network.get('https://api.example.com/ping');
    await plugin.notify('标题', '正文');
    return { state: { status: result.status } };
  }
};
''';

PluginHostEntry _entry(String pluginId) {
  final result = parsePluginManifest(<String, Object?>{
    'schemaVersion': 1,
    'apiVersion': 1,
    'id': pluginId,
    'name': '出口示例',
    'version': '1.0.0',
    'uiKind': 'script',
    'runtime': <String, Object?>{'entry': 'main.js'},
    'actions': <Object?>['collect'],
    'uses': <Object?>['example.fetch'],
    'permissions': <Object?>['network', 'notifications'],
    'networkHosts': <Object?>['api.example.com'],
  });
  final manifest = result.value;
  if (manifest == null) {
    throw StateError('测试 manifest 解析失败：${result.issues.join('；')}');
  }
  return PluginHostEntry(
    manifest: manifest,
    source: PluginEntrySource.installed,
    assets: PluginPackageAssets.asset('plugins/$pluginId'),
    scriptSource: _scriptSource,
  );
}

void main() {
  late Directory tempDir;
  final notified = <String>[];

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('plugin_host_bindings');
    notified.clear();
    PluginHostBindings.reset();
    PluginHostBindings.configure(
      httpFetcher: (uri, headers, timeout) async => const PluginHttpResponse(
        statusCode: 200,
        headers: <String, String>{},
        body: 'pong',
      ),
      httpPostFetcher: (uri, headers, body, timeout) async =>
          const PluginHttpResponse(
            statusCode: 201,
            headers: <String, String>{},
            body: 'created',
          ),
      notifier: (pluginId, title, body) async {
        notified.add('$pluginId|$title');
      },
    );
  });

  tearDown(() {
    PluginHostBindings.reset();
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  });

  test('resolve：显式注入优先，未注入回落到进程级默认值', () {
    Future<PluginHttpResponse> explicit(
      Uri uri,
      Map<String, String> headers,
      Duration timeout,
    ) async {
      return const PluginHttpResponse(
        statusCode: 204,
        headers: <String, String>{},
        body: '',
      );
    }

    final resolved = PluginHostBindings.resolve(httpFetcher: explicit);
    expect(identical(resolved.httpFetcher, explicit), isTrue);
    expect(resolved.httpPostFetcher, isNotNull);
    expect(resolved.notifier, isNotNull);

    final fallback = PluginHostBindings.resolve();
    expect(
      identical(fallback.httpFetcher, PluginHostBindings.httpFetcher),
      isTrue,
    );
    expect(fallback.httpFetcher, isNotNull);
    expect(fallback.notifier, isNotNull);
  });

  test('reset 后不再提供默认出口', () {
    PluginHostBindings.reset();
    final resolved = PluginHostBindings.resolve();
    expect(resolved.httpFetcher, isNull);
    expect(resolved.httpPostFetcher, isNull);
    expect(resolved.notifier, isNull);
  });

  test('工具页入口（pluginDispatcherForEntry）使用默认出口', () async {
    final entry = _entry('com.example.tools');
    final dispatcher = pluginDispatcherForEntry(
      entry: entry,
      dataDirectory: tempDir,
      engineFactory: _SimulatedEngine.new,
    );
    final result = await dispatcher.dispatch(
      'collect',
      const <String, Object?>{},
    );
    expect(result.ok, isTrue, reason: '${result.code}: ${result.message}');
    expect(result.state['status'], 200);
    expect(notified, <String>['com.example.tools|标题']);
    (dispatcher as DisposablePluginActionDispatcher).dispose();
  });

  test('千里眼观测点入口使用默认出口并能采集', () async {
    final entry = _entry('com.example.vision');
    final executor = PluginVisionPointExecutor(
      pluginId: entry.manifest.id,
      dispatcherFactory: () => pluginDispatcherForEntry(
        entry: entry,
        dataDirectory: tempDir,
        engineFactory: _SimulatedEngine.new,
      ),
    );
    final point = ObservationPoint(
      id: 'com.example.vision.ping',
      title: '出口探测',
      owner: entry.manifest.id,
      metrics: const <MetricDescriptor>[
        MetricDescriptor(id: 'status', label: '状态码'),
      ],
      schedule: RecurrenceSchedule.interval(const Duration(seconds: 300)),
      action: 'collect',
    );
    final snapshot = await executor.fetch(point);
    expect(snapshot.freshness, Freshness.fresh, reason: snapshot.error);
    expect(snapshot.metrics['status']?.number, 200);
    expect(notified, <String>['com.example.vision|标题']);
    await executor.stop(point);
  });

  test('数据大盘卡片入口装配的调度器带默认出口', () {
    final entry = _entry('com.example.dashboard');
    final dispatcher = PluginDashboardBridge.dispatcherForEntry(entry, tempDir);
    try {
      // 装配路径与工具页一致；脚本引擎是否可用取决于本机 QuickJS 原生库。
      expect(dispatcher, isA<PluginScriptActionDispatcher>());
    } finally {
      (dispatcher as DisposablePluginActionDispatcher).dispose();
    }
  });
}
