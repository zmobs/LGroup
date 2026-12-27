import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:lgroup_plugin_core/plugin_core.dart';
import 'package:lgroup_plugin_ui_runtime/lgroup_plugin_ui_runtime.dart';
import 'package:flutter_qjs_next/flutter_qjs.dart';

import '../../core/app_logger.dart';
import 'plugin_action.dart';
import 'plugin_storage.dart';

/// 一次插件 HTTP 请求的结果；由宿主提供的抓取器返回。
final class PluginHttpResponse {
  const PluginHttpResponse({
    required this.statusCode,
    required this.headers,
    required this.body,
  });

  final int statusCode;
  final Map<String, String> headers;
  final String body;
}

/// 宿主的网络出口；只有声明了 `network` 权限且命中白名单时才会被调用。
typedef PluginHttpFetcher = Future<PluginHttpResponse> Function(
  Uri uri,
  Map<String, String> headers,
  Duration timeout,
);

/// 宿主 POST 出口；与 GET 分开，避免破坏既有注入方。
typedef PluginHttpPostFetcher = Future<PluginHttpResponse> Function(
  Uri uri,
  Map<String, String> headers,
  String body,
  Duration timeout,
);

/// 宿主的通知出口；脚本调用 `plugin.notify` 时触发。
typedef PluginNotifyHandler = Future<void> Function(
  String pluginId,
  String title,
  String body,
);

/// 千里眼观测点只读查询出口；脚本调用 `plugin.vision.get` 时触发。
///
/// 返回 null 表示观测点不存在或尚无结果；`refresh` 为 true 时先触发一次采集。
typedef PluginVisionReader =
    Future<Map<String, Object?>?> Function(String pointId, bool refresh);

/// 单次 HTTP 请求的超时上限：必须小于脚本动作整体超时（默认 10s），
/// 否则 QuickJS Promise 先被打断，HTTP 层永远等不到自己的超时。
const Duration kPluginScriptHttpTimeoutMax = Duration(seconds: 8);

/// 一次插件脚本运行时的装配参数。
final class PluginScriptConfig {
  const PluginScriptConfig({
    required this.pluginId,
    required this.source,
    required this.hostActions,
    required this.permissions,
    required this.dataDirectory,
    required this.hostDispatcher,
    this.scriptActions = const <String>{},
    this.networkHosts = const <String>[],
    this.visionDependsOn = const <String>{},
    this.httpFetcher,
    this.httpPostFetcher,
    this.notifier,
    this.visionReader,
    this.timeout = const Duration(seconds: 10),
    this.httpTimeout = kPluginScriptHttpTimeoutMax,
    this.memoryLimit = 32 * 1024 * 1024,
    this.maxHostCalls = 100,
    this.maxResponseBytes = 2 * 1024 * 1024,
  });

  final String pluginId;

  /// 包内 `main.js` 源码。
  final String source;

  /// 允许脚本通过 `plugin.call` 调用的宿主动作（manifest.uses）。
  final Set<String> hostActions;

  /// 由包内脚本实现的动作（manifest.actions）；脚本 UI 树里可以引用它们。
  final Set<String> scriptActions;

  /// manifest.permissions；脚本存储需要 `storage`。
  final Set<String> permissions;

  /// manifest.networkHosts：`network` 权限可访问的主机白名单。
  final List<String> networkHosts;

  /// manifest.vision.dependsOn：脚本允许读取的千里眼观测点 id。
  final Set<String> visionDependsOn;

  final PluginHttpFetcher? httpFetcher;
  final PluginHttpPostFetcher? httpPostFetcher;
  final PluginNotifyHandler? notifier;
  final PluginVisionReader? visionReader;
  final Directory dataDirectory;
  final PluginActionDispatcher hostDispatcher;
  final Duration timeout;
  final Duration httpTimeout;
  final int memoryLimit;

  /// 单次网络响应最多读取的字节数，防止插件把宿主内存打满。
  final int maxResponseBytes;

  /// 单次动作执行里允许的宿主调用次数。QuickJS 的 timeout 管不住宿主回调。
  final int maxHostCalls;

  /// 单次 HTTP 请求实际使用的超时：不超过脚本动作整体超时，也不超过
  /// [kPluginScriptHttpTimeoutMax]（8s）。宿主配置的更大值在这里被夹住，
  /// 避免「动作 10s 超时先触发、HTTP 15s 永远等不到」的两个超时打架。
  Duration get effectiveHttpTimeout {
    final cappedByAction = httpTimeout < timeout ? httpTimeout : timeout;
    return cappedByAction < kPluginScriptHttpTimeoutMax
        ? cappedByAction
        : kPluginScriptHttpTimeoutMax;
  }
}

/// 插件脚本执行器抽象；真实实现走 QuickJS，单测可注入假实现。
abstract interface class PluginScriptEngine {
  Future<PluginActionResult> invoke(
    String action,
    Map<String, Object?> params, {
    PluginActionReporter? reporter,
  });

  void dispose();
}

typedef PluginScriptEngineFactory = PluginScriptEngine Function(
  PluginScriptConfig config,
);

/// 脚本 UI 引擎：由 QuickJS 返回组件树，宿主负责校验与渲染。
abstract interface class PluginUiScriptEngine {
  /// 调用 `pluginUi.render(ctx)`。
  Future<PluginUiRenderResult> render(PluginUiRenderRequest request);

  /// 调用可选的 `pluginUi.onLoad(ctx)`；没有定义时返回 null。
  Future<PluginActionResult?> onLoad(PluginUiRenderRequest request);

  /// 读取静态 `pluginUi.subscriptions`；页面打开时由宿主建立订阅。
  Future<List<PluginUiSubscription>> subscriptions();
}

/// 插件逻辑运行时：QuickJS + 受控宿主桥。
///
/// 脚本契约（`main.js`）：
///
/// ```js
/// globalThis.pluginActions = {
///   async load(params) {
///     const saved = await plugin.storage.get('key');
///     const result = await plugin.call('mote.load', {});
///     return { state: { saved }, form: result.form };
///   },
/// };
/// ```
///
/// 脚本没有 DOM、定时器、文件系统、进程和网络对象；只能用 `plugin.call`
/// 调 manifest.uses 里的宿主动作，以及（声明了 `storage` 权限时）
/// `plugin.storage.get/set/remove`。所有返回值必须是 JSON 可编码的对象。
final class QuickJsPluginScriptEngine
    implements PluginScriptEngine, PluginUiScriptEngine {
  QuickJsPluginScriptEngine(this.config) {
    _bootstrap();
  }

  final PluginScriptConfig config;

  JavascriptRuntime? _runtime;
  String? _initError;
  bool _sourceLoaded = false;
  bool _disposed = false;
  int _hostCalls = 0;

  /// 本次动作里网络出口是否已经因超时失败；用来把错误码区分为
  /// `network_timeout`，而不是笼统的 `script_error` / `script_timeout`。
  bool _networkTimedOut = false;
  PluginActionReporter? _activeReporter;
  late final PluginStorage _storage = PluginStorage(
    dataDirectory: config.dataDirectory,
    pluginId: config.pluginId,
  );
  late final PluginPermissionPolicy _policy = PluginPermissionPolicy(
    permissions: config.permissions,
    networkHosts: config.networkHosts,
  );

  bool get isAvailable => _runtime != null && _initError == null;

  @override
  Future<PluginActionResult> invoke(
    String action,
    Map<String, Object?> params, {
    PluginActionReporter? reporter,
  }) async {
    if (_disposed) {
      return const PluginActionResult.failure('插件脚本已关闭', code: 'disposed');
    }
    final runtime = _runtime;
    if (runtime == null) {
      return PluginActionResult.failure(
        _initError ?? '插件脚本运行时不可用',
        code: 'script_unavailable',
      );
    }
    if (!_sourceLoaded && !_loadSource(runtime)) {
      return PluginActionResult.failure(
        _sourceError ?? '插件脚本加载失败',
        code: 'script_load_failed',
      );
    }
    _hostCalls = 0;
    _networkTimedOut = false;
    _activeReporter = reporter;
    try {
      final code =
          '(async () => {\n'
          '  const __actions = globalThis.pluginActions;\n'
          '  if (!__actions || typeof __actions !== "object") {\n'
          '    throw new Error("main.js 没有定义 globalThis.pluginActions");\n'
          '  }\n'
          '  const __name = ${jsonEncode(action)};\n'
          '  const __fn = __actions[__name];\n'
          '  if (typeof __fn !== "function") {\n'
          '    throw new Error("main.js 没有实现动作 " + __name);\n'
          '  }\n'
          '  return await __fn(${jsonEncode(params)});\n'
          '})()';
      JsEvalResult evaluated;
      try {
        evaluated = runtime.evaluate(
          code,
          sourceUrl: 'plugin-action-$action.js',
        );
      } catch (error) {
        return PluginActionResult.failure(
          '脚本动作「$action」执行失败：${_shorten('$error')}',
          code: 'script_error',
        );
      }
      if (evaluated.isError) {
        return PluginActionResult.failure(
          '脚本动作「$action」执行失败：${_shorten(_scriptErrorText(evaluated.stringResult, evaluated.rawResult))}',
          code: 'script_error',
        );
      }
      try {
        final resolved = await runtime.handlePromise(
          evaluated,
          timeout: config.timeout,
        );
        if (resolved.isError) {
          return PluginActionResult.failure(
            '脚本动作「$action」执行失败：${_shorten(_scriptErrorText(resolved.stringResult, resolved.rawResult))}',
            code: _networkTimedOut ? 'network_timeout' : 'script_error',
          );
        }
        return _toActionResult(resolved.rawResult);
      } on TimeoutException {
        // 脚本已经超时，但宿主动作的 Future 不会因此停止；把取消信号发给
        // 动作，让扫描/清理这类耗时动作在下一个检查点自己收尾。
        _activeReporter?.cancel();
        return PluginActionResult.failure(
          '脚本动作「$action」执行超时',
          code: 'script_timeout',
        );
      } catch (error) {
        return PluginActionResult.failure(
          '脚本动作「$action」执行失败：${_shorten('$error')}',
          code: 'script_error',
        );
      }
    } finally {
      _activeReporter = null;
    }
  }

  /// 准备运行时与源码；失败时返回可直接展示的原因。
  /// 创建 QuickJS 运行时并注入宿主 API；构造与热重载共用。
  void _bootstrap() {
    final declaredOnly = _policy.declaredOnly;
    if (declaredOnly.isNotEmpty) {
      AppLogger.instance.warn(
        'PluginScript',
        '插件 ${config.pluginId} 声明了脚本层未开放执行 API 的权限：'
            '${declaredOnly.join('、')}（宿主动作可能已在使用）',
      );
    }
    try {
      final runtime = getJavascriptRuntime(
        timeout: config.timeout.inMilliseconds,
        memoryLimit: config.memoryLimit,
        webApis: const JsWebApis.none(),
      );
      runtime.onMessage('plugin', _handleHostMessage);
      final prelude = runtime.evaluate(
        _prelude,
        sourceUrl: 'plugin-prelude.js',
      );
      if (prelude.isError) {
        _initError = '脚本宿主初始化失败：${prelude.stringResult}';
        runtime.dispose();
      } else {
        _runtime = runtime;
      }
    } catch (error) {
      _initError = '无法加载 QuickJS 插件运行时：$error';
    }
  }

  /// 热重载：丢弃旧上下文（含 main.js 的全部全局状态），重建后由调用方
  /// 重跑 onLoad + render。用于插件开发期快速迭代。
  Future<void> reload() async {
    if (_disposed) {
      return;
    }
    _runtime?.dispose();
    _runtime = null;
    _sourceLoaded = false;
    _sourceError = null;
    _initError = null;
    _bootstrap();
    AppLogger.instance.info('PluginScript', '插件 ${config.pluginId} 脚本上下文已重建');
  }

  (JavascriptRuntime?, String?) _prepareRuntime() {
    if (_disposed) {
      return (null, '插件脚本已关闭');
    }
    final runtime = _runtime;
    if (runtime == null) {
      return (null, _initError ?? '插件脚本运行时不可用');
    }
    if (!_sourceLoaded && !_loadSource(runtime)) {
      return (null, _sourceError ?? '插件脚本加载失败');
    }
    return (runtime, null);
  }

  @override
  Future<PluginUiRenderResult> render(PluginUiRenderRequest request) async {
    final (runtime, prepareError) = _prepareRuntime();
    if (runtime == null) {
      return PluginUiRenderResult(
        issues: <PluginIssue>[
          PluginIssue('ui.render', prepareError ?? '插件脚本运行时不可用'),
        ],
      );
    }
    _hostCalls = 0;
    _activeReporter = null;
    final String context;
    try {
      context = jsonEncode(request.toJson());
    } catch (error) {
      return PluginUiRenderResult(
        issues: <PluginIssue>[
          PluginIssue('ui.render', '渲染上下文无法序列化：${_shorten('$error')}'),
        ],
      );
    }
    final code =
        '(() => {\n'
        '  const __ui = globalThis.pluginUi;\n'
        '  if (!__ui || typeof __ui !== "object") {\n'
        '    throw new Error("main.js 没有定义 globalThis.pluginUi");\n'
        '  }\n'
        '  if (typeof __ui.render !== "function") {\n'
        '    throw new Error("main.js 没有定义 pluginUi.render");\n'
        '  }\n'
        '  return __ui.render($context);\n'
        '})()';
    try {
      final evaluated = runtime.evaluate(
        code,
        sourceUrl: 'plugin-ui-render.js',
      );
      if (evaluated.isError) {
        return _uiRenderFailure(
          'ui.render',
          _scriptErrorText(evaluated.stringResult, evaluated.rawResult),
        );
      }
      Object? raw = evaluated.rawResult;
      if (evaluated.isPromise) {
        final resolved = await runtime.handlePromise(
          evaluated,
          timeout: config.timeout,
        );
        if (resolved.isError) {
          return _uiRenderFailure(
            'ui.render',
            _scriptErrorText(resolved.stringResult, resolved.rawResult),
          );
        }
        raw = resolved.rawResult;
      }
      final result = parsePluginUiScriptRender(
        raw,
        allowedActions: <String>{
          ...config.hostActions,
          ...config.scriptActions,
        },
      );
      if (!result.ok) {
        AppLogger.instance.warn(
          'PluginScript',
          '插件 ${config.pluginId} 返回的 UI 树无效：${result.message}',
        );
      }
      return result;
    } on TimeoutException {
      return PluginUiRenderResult(
        issues: <PluginIssue>[
          const PluginIssue('ui.render', 'pluginUi.render 执行超时'),
        ],
      );
    } catch (error) {
      return _uiRenderFailure('ui.render', '$error');
    }
  }

  PluginUiRenderResult _uiRenderFailure(String path, String message) {
    return PluginUiRenderResult(
      issues: <PluginIssue>[PluginIssue(path, _shorten(message))],
    );
  }

  @override
  Future<PluginActionResult?> onLoad(PluginUiRenderRequest request) async {
    final (runtime, prepareError) = _prepareRuntime();
    if (runtime == null) {
      return PluginActionResult.failure(
        prepareError ?? '插件脚本运行时不可用',
        code: 'script_unavailable',
      );
    }
    _hostCalls = 0;
    _activeReporter = null;
    final String context;
    try {
      context = jsonEncode(request.toJson());
    } catch (error) {
      return PluginActionResult.failure(
        '加载上下文无法序列化：${_shorten('$error')}',
        code: 'script_error',
      );
    }
    final code =
        '(() => {\n'
        '  const __ui = globalThis.pluginUi;\n'
        '  if (!__ui || typeof __ui.onLoad !== "function") {\n'
        '    return null;\n'
        '  }\n'
        '  return __ui.onLoad($context);\n'
        '})()';
    try {
      final evaluated = runtime.evaluate(
        code,
        sourceUrl: 'plugin-ui-onload.js',
      );
      if (evaluated.isError) {
        return _uiActionFailure(
          'pluginUi.onLoad',
          _scriptErrorText(evaluated.stringResult, evaluated.rawResult),
        );
      }
      Object? raw = evaluated.rawResult;
      if (evaluated.isPromise) {
        final resolved = await runtime.handlePromise(
          evaluated,
          timeout: config.timeout,
        );
        if (resolved.isError) {
          return _uiActionFailure(
            'pluginUi.onLoad',
            _scriptErrorText(resolved.stringResult, resolved.rawResult),
          );
        }
        raw = resolved.rawResult;
      }
      if (raw == null) {
        return null;
      }
      return _toActionResult(raw);
    } on TimeoutException {
      return const PluginActionResult.failure(
        'pluginUi.onLoad 执行超时',
        code: 'script_timeout',
      );
    } catch (error) {
      return _uiActionFailure(
        'pluginUi.onLoad',
        _scriptErrorText(error.toString(), error),
      );
    }
  }

  PluginActionResult _uiActionFailure(String label, String message) {
    return PluginActionResult.failure(
      '$label 执行失败：${_shorten(message)}',
      code: 'script_error',
    );
  }

  @override
  Future<List<PluginUiSubscription>> subscriptions() async {
    final (runtime, prepareError) = _prepareRuntime();
    if (runtime == null) {
      AppLogger.instance.warn(
        'PluginScript',
        '插件 ${config.pluginId} 读取事件订阅失败：$prepareError',
      );
      return const <PluginUiSubscription>[];
    }
    final code =
        '(() => {\n'
        '  const __ui = globalThis.pluginUi;\n'
        '  return __ui && Array.isArray(__ui.subscriptions)\n'
        '    ? __ui.subscriptions\n'
        '    : [];\n'
        '})()';
    try {
      final evaluated = runtime.evaluate(
        code,
        sourceUrl: 'plugin-ui-subscriptions.js',
      );
      if (evaluated.isError) {
        AppLogger.instance.warn(
          'PluginScript',
          '插件 ${config.pluginId} 的事件订阅无效：${_shorten(evaluated.stringResult)}',
        );
        return const <PluginUiSubscription>[];
      }
      Object? raw = evaluated.rawResult;
      if (evaluated.isPromise) {
        final resolved = await runtime.handlePromise(
          evaluated,
          timeout: config.timeout,
        );
        if (resolved.isError) {
          return const <PluginUiSubscription>[];
        }
        raw = resolved.rawResult;
      }
      final parsed = parsePluginUiDocument(
        <String, Object?>{
          'schemaVersion': 1,
          'root': <String, Object?>{'type': 'column'},
          'subscriptions': raw,
        },
        allowedActions: <String>{
          ...config.hostActions,
          ...config.scriptActions,
        },
      );
      if (parsed.value == null || parsed.hasErrors) {
        AppLogger.instance.warn(
          'PluginScript',
          '插件 ${config.pluginId} 的事件订阅无效：'
              '${summarizeIssues(parsed.issues)}',
        );
        return const <PluginUiSubscription>[];
      }
      return parsed.value!.subscriptions;
    } catch (error) {
      AppLogger.instance.warn(
        'PluginScript',
        '插件 ${config.pluginId} 读取事件订阅失败：${_shorten('$error')}',
      );
      return const <PluginUiSubscription>[];
    }
  }

  bool _loadSource(JavascriptRuntime runtime) {
    if (_sourceLoaded) {
      return true;
    }
    try {
      final result = runtime.evaluate(
        config.source,
        sourceUrl: 'plugin://${config.pluginId}/main.js',
      );
      if (result.isError) {
        _sourceError = 'main.js 加载失败：${_shorten(result.stringResult)}';
        return false;
      }
      _sourceLoaded = true;
      return true;
    } catch (error) {
      _sourceError = 'main.js 加载失败：${_shorten('$error')}';
      return false;
    }
  }

  String? _sourceError;

  Future<Object?> _handleHostMessage(dynamic args) async {
    final decoded = args is Map ? args : jsonDecode('$args');
    if (decoded is! Map) {
      throw const FormatException('宿主桥消息必须是对象');
    }
    final op = decoded['op'];
    final rawArgs = decoded['args'];
    final arguments = rawArgs is Map
        ? <String, Object?>{
            for (final entry in rawArgs.entries)
              if (entry.key is String) entry.key as String: entry.value,
          }
        : const <String, Object?>{};
    if (op is! String) {
      throw const FormatException('宿主桥消息缺少 op');
    }
    switch (op) {
      case 'call':
        return _callHost(arguments);
      case 'network.get':
        return _networkGet(arguments);
      case 'network.post':
        return _networkPost(arguments);
      case 'notify':
        return _notify(arguments);
      case 'vision.get':
        return _visionGet(arguments);
      case 'storage.get':
        _requirePermission('storage');
        final key = _requireString(arguments['key'], 'key');
        return _storage.get(key);
      case 'storage.set':
        _requirePermission('storage');
        final key = _requireString(arguments['key'], 'key');
        await _storage.set(key, arguments['value']);
        return true;
      case 'storage.remove':
        _requirePermission('storage');
        final key = _requireString(arguments['key'], 'key');
        await _storage.remove(key);
        return true;
      case 'log':
        _log(arguments);
        return true;
      case 'progress':
        _reportProgress(arguments);
        return true;
      case 'cancelled':
        return _activeReporter?.isCancelled ?? false;
      default:
        throw FormatException('未知的插件宿主接口：$op');
    }
  }

  void _reportProgress(Map<String, Object?> arguments) {
    final reporter = _activeReporter;
    if (reporter == null) {
      return;
    }
    final rawState = arguments['state'];
    final rawForm = arguments['form'];
    final state = rawState is Map
        ? <String, Object?>{
            for (final entry in rawState.entries)
              if (entry.key is String) entry.key as String: entry.value,
          }
        : const <String, Object?>{};
    final form = rawForm is Map
        ? <String, Object?>{
            for (final entry in rawForm.entries)
              if (entry.key is String) entry.key as String: entry.value,
          }
        : const <String, Object?>{};
    final rawToast = arguments['toast'];
    reporter.report(
      state: state,
      form: form,
      toast: rawToast is String && rawToast.isNotEmpty ? rawToast : null,
    );
  }

  Future<Object?> _visionGet(Map<String, Object?> arguments) async {
    final pointId = _requireString(arguments['pointId'], 'pointId');
    if (!config.visionDependsOn.contains(pointId)) {
      throw StateError('观测点「$pointId」没有在 manifest.vision.dependsOn 中声明');
    }
    final reader = config.visionReader;
    if (reader == null) {
      throw StateError('宿主没有提供千里眼查询能力');
    }
    _hostCalls += 1;
    if (_hostCalls > config.maxHostCalls) {
      throw StateError('宿主调用次数超过上限 ${config.maxHostCalls}');
    }
    final refresh = arguments['refresh'] == true;
    final payload = await reader(pointId, refresh).timeout(config.timeout);
    if (payload == null) {
      throw StateError('观测点「$pointId」不存在或尚无可用结果');
    }
    return payload;
  }

  Future<Object?> _callHost(Map<String, Object?> arguments) async {
    final action = _requireString(arguments['action'], 'action');
    if (!config.hostActions.contains(action)) {
      throw StateError('动作「$action」没有在 manifest.uses 中声明');
    }
    _hostCalls += 1;
    if (_hostCalls > config.maxHostCalls) {
      throw StateError('宿主调用次数超过上限 ${config.maxHostCalls}');
    }
    final rawParams = arguments['params'];
    final params = rawParams is Map
        ? <String, Object?>{
            for (final entry in rawParams.entries)
              if (entry.key is String) entry.key as String: entry.value,
          }
        : const <String, Object?>{};
    final PluginActionResult result;
    try {
      result = await config.hostDispatcher
          .dispatch(action, params, reporter: _activeReporter)
          .timeout(config.timeout);
    } on TimeoutException {
      // 宿主动作不会因为上层超时被取消；用同一个 reporter 通知它尽快退出。
      _activeReporter?.cancel();
      throw StateError('宿主动作「$action」执行超时');
    }
    return <String, Object?>{
      'ok': result.ok,
      'state': result.state,
      'form': result.form,
      'toast': result.toast,
      'close': result.close,
      'code': result.code,
      'message': result.message,
    };
  }

  Future<Object?> _networkGet(Map<String, Object?> arguments) async {
    final url = _requireString(arguments['url'], 'url', max: 2048);
    final uri = Uri.tryParse(url);
    if (uri == null) {
      throw const FormatException('url 不是合法地址');
    }
    final reason = _policy.checkNetworkUri(uri);
    if (reason != null) {
      throw StateError('网络请求被拒绝：$reason');
    }
    final fetcher = config.httpFetcher;
    if (fetcher == null) {
      throw StateError('宿主没有提供网络出口');
    }
    final headers = _parseHeaders(arguments['headers']);
    final timeout = config.effectiveHttpTimeout;
    final PluginHttpResponse response;
    try {
      response = await fetcher(uri, headers, timeout);
    } on TimeoutException {
      _networkTimedOut = true;
      throw StateError('网络请求超时（上限 ${timeout.inSeconds}s）');
    }
    if (response.body.length > config.maxResponseBytes) {
      throw StateError('响应超过 ${config.maxResponseBytes ~/ 1024} KiB 上限');
    }
    return <String, Object?>{
      'ok': true,
      'status': response.statusCode,
      'headers': response.headers,
      'body': response.body,
    };
  }

  Future<Object?> _networkPost(Map<String, Object?> arguments) async {
    final url = _requireString(arguments['url'], 'url', max: 2048);
    final uri = Uri.tryParse(url);
    if (uri == null) {
      throw const FormatException('url 不是合法地址');
    }
    final reason = _policy.checkNetworkUri(uri);
    if (reason != null) {
      throw StateError('网络请求被拒绝：$reason');
    }
    final body = _requireString(
      arguments['body'],
      'body',
      max: 2 * 1024 * 1024,
    );
    final fetcher = config.httpPostFetcher;
    if (fetcher == null) {
      throw StateError('宿主没有提供 POST 网络出口');
    }
    final headers = _parseHeaders(arguments['headers']);
    final timeout = config.effectiveHttpTimeout;
    final PluginHttpResponse response;
    try {
      response = await fetcher(uri, headers, body, timeout);
    } on TimeoutException {
      _networkTimedOut = true;
      throw StateError('网络请求超时（上限 ${timeout.inSeconds}s）');
    }
    if (response.body.length > config.maxResponseBytes) {
      throw StateError('响应超过 ${config.maxResponseBytes ~/ 1024} KiB 上限');
    }
    return <String, Object?>{
      'ok': true,
      'status': response.statusCode,
      'headers': response.headers,
      'body': response.body,
    };
  }

  Future<Object?> _notify(Map<String, Object?> arguments) async {
    _requirePermission('notifications');
    final notifier = config.notifier;
    if (notifier == null) {
      throw StateError('宿主没有提供通知出口');
    }
    final title = _requireString(arguments['title'], 'title', max: 80);
    final body = _requireString(arguments['body'], 'body', max: 2000);
    await notifier(config.pluginId, title, body);
    return true;
  }

  static Map<String, String> _parseHeaders(Object? raw) =>
      parsePluginScriptHeaders(raw);

  void _requirePermission(String permission) {
    if (!config.permissions.contains(permission)) {
      throw StateError('插件没有声明 permissions 中的「$permission」权限');
    }
  }

  void _log(Map<String, Object?> arguments) {
    final level = _requireString(arguments['level'], 'level');
    final message = _requireString(arguments['message'], 'message', max: 4000);
    final text = '[${config.pluginId}] $message';
    switch (level) {
      case 'debug':
        AppLogger.instance.debug('PluginScript', text);
      case 'warn':
        AppLogger.instance.warn('PluginScript', text);
      case 'error':
        AppLogger.instance.error('PluginScript', text);
      default:
        AppLogger.instance.info('PluginScript', text);
    }
  }

  PluginActionResult _toActionResult(Object? raw) {
    if (raw == null) {
      return const PluginActionResult();
    }
    final map = _stringMap(raw);
    if (map == null) {
      return const PluginActionResult.failure(
        '脚本动作必须返回对象（{state, form, toast, close, ok, code, message}）',
        code: 'script_result_invalid',
      );
    }
    final ok = map['ok'] is bool ? map['ok'] as bool : true;
    final state = _stringMap(map['state']);
    final form = _stringMap(map['form']);
    return PluginActionResult(
      ok: ok,
      state: state ?? const <String, Object?>{},
      form: form ?? const <String, Object?>{},
      toast: map['toast'] is String ? map['toast'] as String : null,
      close: map['close'] == true,
      rerender: map['rerender'] != false,
      code: map['code'] is String ? map['code'] as String : null,
      message: map['message'] is String ? map['message'] as String : null,
    );
  }

  static Map<String, Object?>? _stringMap(Object? raw) {
    if (raw is! Map) {
      return null;
    }
    final result = <String, Object?>{};
    for (final entry in raw.entries) {
      if (entry.key is! String) {
        continue;
      }
      result[entry.key as String] = _jsonValue(entry.value);
    }
    return result;
  }

  static Object? _jsonValue(Object? value) {
    if (value is Map) {
      final map = <String, Object?>{};
      for (final entry in value.entries) {
        if (entry.key is String) {
          map[entry.key as String] = _jsonValue(entry.value);
        }
      }
      return map;
    }
    if (value is List) {
      return <Object?>[for (final item in value) _jsonValue(item)];
    }
    if (value is num || value is String || value is bool || value == null) {
      return value;
    }
    return '$value';
  }

  static String _requireString(Object? value, String field, {int max = 256}) {
    if (value is! String) {
      throw FormatException('$field 必须是字符串');
    }
    if (value.length > max) {
      throw FormatException('$field 超过 $max 个字符');
    }
    return value;
  }

  /// QuickJS 报错时 rawResult 是 JSError（含 message + stack）。堆栈里形如
  /// `main.js:12:5` 的帧就是插件源码位置，把第一帧拼进消息方便定位。
  static String _scriptErrorText(String message, Object? rawResult) {
    final stack = rawResult is JSError ? rawResult.stack : null;
    if (stack == null || stack.isEmpty) {
      return message;
    }
    final frame = RegExp(r'([\w.\-/\\]+\.js):(\d+):(\d+)').firstMatch(stack);
    if (frame == null) {
      return message;
    }
    return '$message（${frame[1]}:${frame[2]}:${frame[3]}）';
  }

  static String _shorten(String value) {
    final singleLine = value.replaceAll(RegExp(r'\s+'), ' ').trim();
    return singleLine.length <= 400
        ? singleLine
        : '${singleLine.substring(0, 400)}…';
  }

  @override
  void dispose() {
    if (_disposed) {
      return;
    }
    _disposed = true;
    final runtime = _runtime;
    _runtime = null;
    _sourceLoaded = false;
    runtime?.dispose();
  }
}

/// RFC 7230 token：header 名称只允许这些可见字符，杜绝把冒号 / 空白 /
/// 换行塞进名称造成头部注入或语法歧义。
final RegExp _kHeaderNamePattern = RegExp(r"^[!#$%&'*+\-.^_`|~0-9A-Za-z]+$");

/// 校验并归一化脚本传入的 `headers`；任何不合法直接抛 [FormatException]。
///
/// 限额：最多 20 个，name ≤64（且必须是 RFC 7230 token），value ≤256；
/// value 拒绝 CR / LF / NUL 等控制字符（允许水平 Tab）。以前只限长度，
/// 是否安全取决于底层 http 包，这里在宿主桥层显式收紧。
Map<String, String> parsePluginScriptHeaders(Object? raw) {
  if (raw == null) {
    return const <String, String>{};
  }
  if (raw is! Map) {
    throw const FormatException('headers 必须是对象');
  }
  final result = <String, String>{};
  for (final entry in raw.entries) {
    if (result.length >= 20) {
      throw const FormatException('headers 最多 20 个');
    }
    final name = entry.key;
    final value = entry.value;
    if (name is! String || value is! String) {
      throw const FormatException('headers 的键和值都必须是字符串');
    }
    final trimmed = name.trim();
    if (trimmed.isEmpty || trimmed.length > 64 || value.length > 256) {
      throw const FormatException('header 名称或值过长');
    }
    if (!_kHeaderNamePattern.hasMatch(trimmed)) {
      throw const FormatException('header 名称/值包含非法字符');
    }
    if (_hasIllegalHeaderValueChar(value)) {
      throw const FormatException('header 名称/值包含非法字符');
    }
    result[trimmed] = value;
  }
  return result;
}

bool _hasIllegalHeaderValueChar(String value) {
  for (final unit in value.codeUnits) {
    // 允许水平 Tab（0x09）；拒绝其它 C0 控制字符与 DEL。
    if (unit == 0x09) {
      continue;
    }
    if (unit < 0x20 || unit == 0x7f) {
      return true;
    }
  }
  return false;
}

/// 注入脚本的宿主 API。
const String _prelude = r'''
(function () {
  var call = function (op, args) {
    return sendMessage('plugin', JSON.stringify({ op: op, args: args || {} }));
  };
  var storage = Object.freeze({
    get: function (key) { return call('storage.get', { key: key }); },
    set: function (key, value) { return call('storage.set', { key: key, value: value }); },
    remove: function (key) { return call('storage.remove', { key: key }); }
  });
  var network = Object.freeze({
    get: function (url, headers) {
      return call('network.get', { url: String(url), headers: headers || {} });
    },
    post: function (url, body, headers) {
      return call('network.post', {
        url: String(url),
        body: body == null ? '' : String(body),
        headers: headers || {}
      });
    }
  });
  var vision = Object.freeze({
    get: function (pointId, options) {
      return call('vision.get', {
        pointId: String(pointId),
        refresh: !!(options && options.refresh)
      });
    }
  });
  globalThis.plugin = Object.freeze({
    call: function (action, params) {
      return call('call', { action: action, params: params || {} });
    },
    storage: storage,
    network: network,
    vision: vision,
    notify: function (title, body) {
      return call('notify', { title: String(title), body: String(body) });
    },
    log: function (level, message) {
      return call('log', { level: level, message: String(message) });
    },
    report: function (progress) {
      var value = progress || {};
      return call('progress', {
        state: value.state || {},
        form: value.form || {},
        toast: value.toast == null ? null : String(value.toast)
      });
    },
    cancelled: function () {
      return call('cancelled', {});
    }
  });

  // 声明式组件树 builder：返回普通对象，宿主会做白名单与限额校验。
  var makeNode = function (type, props, children) {
    var source = props || {};
    var node = { type: String(type) };
    for (var key in source) {
      if (!Object.prototype.hasOwnProperty.call(source, key)) continue;
      node[key] = source[key];
    }
    if (children && children.length) {
      node.children = children;
    }
    return node;
  };
  var builder = function (type) {
    return function (props, children) { return makeNode(type, props, children); };
  };
  globalThis.ui = Object.freeze({
    node: makeNode,
    action: function (action, params) {
      return { action: String(action), params: params || {} };
    },
    column: builder('column'),
    row: builder('row'),
    section: builder('section'),
    divider: builder('divider'),
    spacer: builder('spacer'),
    text: builder('text'),
    status: builder('status'),
    progress: builder('progress'),
    keyValue: builder('keyValue'),
    image: builder('image'),
    list: builder('list'),
    dataGrid: builder('dataGrid'),
    keyGrid: builder('keyGrid'),
    dynamicForm: builder('dynamicForm'),
    textField: builder('textField'),
    codeEditor: builder('codeEditor'),
    numberField: builder('numberField'),
    select: builder('select'),
    switch: builder('switch'),
    checkbox: builder('checkbox'),
    segmented: builder('segmented'),
    dialog: builder('dialog'),
    repeater: builder('repeater'),
    button: builder('button')
  });
})();
''';
