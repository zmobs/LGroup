import 'dart:io';

import 'package:lgroup_plugin_core/plugin_core.dart';

import 'plugin_action.dart';
import 'plugin_event_bus.dart';
import 'plugin_host.dart';
import 'plugin_host_bindings.dart';
import 'plugin_script_runtime.dart';
import 'plugin_session.dart';
import 'plugin_state_channel.dart';
import 'plugin_ui_action_registry.dart';

/// 插件页动作调度：宿主动作走 Dart 注册表，脚本动作走 QuickJS。
final class PluginScriptActionDispatcher
    implements
        DisposablePluginActionDispatcher,
        PluginActionTimeoutProvider,
        PluginStateChannelProvider {
  PluginScriptActionDispatcher({
    required this.host,
    required this.scriptHost,
    required this.engine,
    required this.hostActions,
    required this.scriptActions,
  });

  /// 页面（UI 入口）调度器；负责生命周期与页面状态通道。
  final PluginActionDispatcher host;

  /// 脚本 `plugin.call` 使用的调度器；与 [host] 共享同一份会话表。
  final PluginActionDispatcher scriptHost;

  final PluginScriptEngine engine;

  /// 脚本 UI 引擎（实现 `PluginUiScriptEngine` 时可用）。
  PluginUiScriptEngine? get uiEngine {
    final current = engine;
    if (current is PluginUiScriptEngine) {
      return current as PluginUiScriptEngine;
    }
    return null;
  }

  /// manifest.uses：只有这些动作允许被脚本通过 `plugin.call` 调用，
  /// UI 也可以直接触发它们。
  final Set<String> hostActions;

  /// manifest.actions：由包内 `main.js` 实现的动作。
  final Set<String> scriptActions;

  bool _disposed = false;

  @override
  Future<PluginActionResult> dispatch(
    String action,
    Map<String, Object?> params, {
    PluginActionReporter? reporter,
  }) async {
    if (_disposed) {
      return const PluginActionResult.failure('插件调度器已关闭', code: 'disposed');
    }
    if (action == PluginUiActionRegistry.closeActionId) {
      return host.dispatch(action, params, reporter: reporter);
    }
    if (scriptActions.contains(action)) {
      return engine.invoke(action, params, reporter: reporter);
    }
    if (hostActions.contains(action)) {
      return host.dispatch(action, params, reporter: reporter);
    }
    return PluginActionResult.failure(
      '插件调用了未声明的动作「$action」',
      code: 'action_unknown',
    );
  }

  @override
  Duration? timeoutFor(String action) {
    if (!hostActions.contains(action)) {
      return null;
    }
    final current = host;
    if (current is PluginActionTimeoutProvider) {
      return (current as PluginActionTimeoutProvider).timeoutFor(action);
    }
    return null;
  }

  @override
  PluginStateChannel? channelFor({
    required String pluginId,
    required String sessionId,
    String field = 'default',
  }) {
    final current = host;
    if (current is PluginStateChannelProvider) {
      return (current as PluginStateChannelProvider).channelFor(
        pluginId: pluginId,
        sessionId: sessionId,
        field: field,
      );
    }
    return null;
  }

  @override
  void dispose() {
    if (_disposed) {
      return;
    }
    _disposed = true;
    engine.dispose();
    final hostDispatcher = host;
    if (hostDispatcher is DisposablePluginActionDispatcher) {
      hostDispatcher.dispose();
    }
    final scriptDispatcher = scriptHost;
    if (!identical(scriptDispatcher, hostDispatcher) &&
        scriptDispatcher is DisposablePluginActionDispatcher) {
      scriptDispatcher.dispose();
    }
  }
}

/// 按统一目录条目装配插件页的动作调度器。
///
/// 没有 `runtime.entry` 的插件只走宿主 Dart 注册表；有脚本时把两类动作合成
/// 一个调度器。引擎工厂可注入，测试无需依赖 QuickJS 原生库。
PluginActionDispatcher pluginDispatcherForEntry({
  required PluginHostEntry entry,
  required Directory dataDirectory,
  PluginUiActionRegistry? registry,
  PluginScriptEngineFactory? engineFactory,
  PluginHttpFetcher? httpFetcher,
  PluginHttpPostFetcher? httpPostFetcher,
  PluginNotifyHandler? notifier,
  PluginVisionReader? visionReader,
  PluginSessionStore? sessions,
  PluginEventBus? events,
}) {
  final actionRegistry = registry ?? PluginUiActionRegistry.instance;
  final eventBus = events ?? PluginEventBus.instance;
  if (entry.manifest.native != null) {
    // 页面加载时 sidecar 还没启动，先声明事件源，脚本 UI 才能订阅
    // `native.<id>` 的 status 事件（外部停止/崩溃时自动复位界面）。
    eventBus.declare('native.${entry.manifest.id}');
  }
  final permissions = entry.manifest.permissions.toSet();
  // UI 与脚本两个调度器必须共享同一份会话表：脚本 `plugin.call` 打开的
  // 捕获/原生会话，页面 dispose 时要能一起关闭。
  final store = sessions ?? PluginSessionStore();
  final host = actionRegistry.dispatcherFor(
    pluginId: entry.manifest.id,
    dataDirectory: dataDirectory,
    cleanup: entry.cleanup,
    permissions: permissions,
    principal: entry.principal,
    exposure: PluginExposure.ui,
    sessions: store,
    events: eventBus,
    manifest: entry.manifest,
  );
  final source = entry.scriptSource;
  if (source == null) {
    return host;
  }
  final scriptHost = actionRegistry.dispatcherFor(
    pluginId: entry.manifest.id,
    dataDirectory: dataDirectory,
    cleanup: entry.cleanup,
    permissions: permissions,
    principal: entry.principal,
    exposure: PluginExposure.script,
    sessions: store,
    events: eventBus,
    manifest: entry.manifest,
  );
  // 出口解析：调用方显式注入优先，否则回落到组合根注册的进程级默认值。
  // 工具页、大盘卡片、千里眼观测点都走这里，保证同一份 main.js 三处行为一致。
  final bindings = PluginHostBindings.resolve(
    httpFetcher: httpFetcher,
    httpPostFetcher: httpPostFetcher,
    notifier: notifier,
    visionReader: visionReader,
  );
  final config = PluginScriptConfig(
    pluginId: entry.manifest.id,
    source: source,
    hostActions: entry.manifest.uses.toSet(),
    scriptActions: entry.manifest.scriptActions.toSet(),
    permissions: permissions,
    networkHosts: entry.manifest.networkHosts,
    visionDependsOn: entry.manifest.visionDependsOn.toSet(),
    dataDirectory: dataDirectory,
    hostDispatcher: scriptHost,
    httpFetcher: bindings.httpFetcher,
    httpPostFetcher: bindings.httpPostFetcher,
    notifier: bindings.notifier,
    visionReader: bindings.visionReader,
  );
  final engine = (engineFactory ?? QuickJsPluginScriptEngine.new)(config);
  return PluginScriptActionDispatcher(
    host: host,
    scriptHost: scriptHost,
    engine: engine,
    hostActions: entry.manifest.uses.toSet(),
    scriptActions: entry.manifest.scriptActions.toSet(),
  );
}
