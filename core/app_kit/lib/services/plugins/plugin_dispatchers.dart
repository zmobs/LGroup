import 'dart:io';

import 'package:dobuilder_plugin_core/plugin_core.dart';

import 'plugin_action.dart';
import 'plugin_event_bus.dart';
import 'plugin_host.dart';
import 'plugin_script_runtime.dart';
import 'plugin_session.dart';
import 'plugin_ui_action_registry.dart';

/// 插件页动作调度：宿主动作走 Dart 注册表，脚本动作走 QuickJS。
final class PluginScriptActionDispatcher
    implements DisposablePluginActionDispatcher, PluginActionTimeoutProvider {
  PluginScriptActionDispatcher({
    required this.host,
    required this.engine,
    required this.hostActions,
    required this.scriptActions,
  });

  final PluginActionDispatcher host;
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
  PluginSessionStore? sessions,
  PluginEventBus? events,
}) {
  final actionRegistry = registry ?? PluginUiActionRegistry.instance;
  final permissions = entry.manifest.permissions.toSet();
  final host = actionRegistry.dispatcherFor(
    pluginId: entry.manifest.id,
    dataDirectory: dataDirectory,
    cleanup: entry.cleanup,
    permissions: permissions,
    principal: entry.principal,
    exposure: PluginExposure.ui,
    sessions: sessions,
    events: events,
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
    sessions: sessions,
    events: events,
  );
  final config = PluginScriptConfig(
    pluginId: entry.manifest.id,
    source: source,
    hostActions: entry.manifest.uses.toSet(),
    scriptActions: entry.manifest.scriptActions.toSet(),
    permissions: permissions,
    networkHosts: entry.manifest.networkHosts,
    dataDirectory: dataDirectory,
    hostDispatcher: scriptHost,
    httpFetcher: httpFetcher,
    httpPostFetcher: httpPostFetcher,
    notifier: notifier,
  );
  final engine = (engineFactory ?? QuickJsPluginScriptEngine.new)(config);
  return PluginScriptActionDispatcher(
    host: host,
    engine: engine,
    hostActions: entry.manifest.uses.toSet(),
    scriptActions: entry.manifest.scriptActions.toSet(),
  );
}
