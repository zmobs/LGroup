import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'package:lgroup_plugin_engine/lgroup_plugin_engine.dart';

import '../plugins/plugin_catalog_service.dart';
import 'browser_cef_action_handlers.dart';
import 'browser_runtime_service.dart';
import 'cef_browser_bridge.dart';
import 'browser_url_policy.dart';
import 'browser_window_service.dart';

const String _browserPermission = 'component.browser';
const String _browserOpenActionId = 'browser.open';

PluginActionResult _permissionDenied() {
  return const PluginActionResult.failure(
    '插件没有声明 component.browser 权限',
    code: 'permission_denied',
  );
}

String _profileSegment(String pluginId) {
  final trimmed = pluginId.trim();
  if (trimmed.isEmpty) {
    return 'unknown';
  }
  return trimmed.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_');
}

final PluginCapabilityProviderRegistry _defaultProviderRegistry =
    PluginCapabilityProviderRegistry(
      entries: () => PluginCatalogService.instance.entries,
    );

/// `browser.status`
final class BrowserStatusHandler implements PluginActionHandler {
  BrowserStatusHandler({
    this.runtime = const BrowserRuntimeService(),
    this.cefLocator = const BrowserCefComponentLocator(),
    this.cefBridge,
  });

  final BrowserRuntimeService runtime;
  final BrowserCefComponentLocator cefLocator;
  final CefBrowserBridge? cefBridge;

  @override
  String get id => 'browser.status';

  @override
  Future<PluginActionResult> invoke(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    if (!context.hasPermission(_browserPermission)) {
      return _permissionDenied();
    }
    final status = await runtime.detect();
    final cef = cefLocator.status();
    final layout = cefLocator.layout();
    final bridge = cefBridge ?? BrowserCefLaunch.bridge;
    CefProbeResult? probe;
    if (bridge != null &&
        cef != null &&
        cef.installed &&
        layout != null &&
        layout.isComplete()) {
      try {
        probe = await bridge.probe(componentRoot: layout.rootPath);
      } catch (_) {
        probe = null;
      }
    }
    final cefAvailable = probe != null && probe.available;
    return PluginActionResult(
      state: <String, Object?>{
        ...status.toState(),
        if (cefAvailable) 'supported': true,
        if (cefAvailable) 'engine': 'CEF',
        if (cefAvailable) 'version': probe.version,
        if (cefAvailable)
          'message': probe.message.isEmpty ? '使用 CEF 可选组件内核' : probe.message,
        'cefComponentInstalled': cef?.installed ?? false,
        'cefComponentSupported': cef?.supported ?? false,
        if (cef != null) 'cefComponentVersion': cef.version,
        'cefAvailable': cefAvailable,
      },
    );
  }
}

/// `browser.open`
///
/// 先找声明提供 `browser.open` 的插件；没有插件提供者时走内置浏览器。
/// 多个可用提供者（含内置浏览器）时交给 [BrowserProviderChooser] 让用户选择。
final class BrowserOpenHandler
    implements PluginActionHandler, PluginActionTimeoutAware {
  BrowserOpenHandler({
    this.runtime = const BrowserRuntimeService(),
    this.launcher,
    this.providerSource,
    this.providerInvoker,
    this.chooser,
    this.cefBridge,
    this.cefLauncher,
    this.cefLocator = const BrowserCefComponentLocator(),
  });

  final BrowserRuntimeService runtime;
  final BrowserWindowLauncher? launcher;
  final CefBrowserBridge? cefBridge;
  final BrowserWindowLauncher? cefLauncher;
  final BrowserCefComponentLocator cefLocator;

  /// 测试或调用方注入的提供者发现函数；缺省读取插件目录。
  final List<PluginCapabilityProvider> Function(
    String actionId,
    String callerPluginId,
  )?
  providerSource;

  /// 测试注入的提供者调用函数；缺省走插件调度器执行提供者脚本动作。
  final Future<PluginActionResult> Function(
    PluginCapabilityProvider provider,
    Map<String, Object?> params,
  )?
  providerInvoker;

  /// 多个提供者时的选择界面；缺省使用桌面入口注册的全局选择器。
  final BrowserProviderChooser? chooser;

  @override
  String get id => _browserOpenActionId;

  @override
  Duration get timeout => const Duration(seconds: 30);

  @override
  Future<PluginActionResult> invoke(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    if (!context.hasPermission(_browserPermission)) {
      return _permissionDenied();
    }
    final rawUrl = params['url'];
    final uri = BrowserUrlPolicy.normalize(rawUrl is String ? rawUrl : '');
    if (uri == null) {
      return const PluginActionResult.failure(
        '请输入合法的 http/https 地址',
        code: 'invalid_url',
      );
    }
    final rawTitle = params['title'];
    final inputTitle = rawTitle is String ? rawTitle.trim() : '';
    final title = inputTitle.isEmpty ? uri.host : inputTitle;
    String enginePreference = 'auto';
    if (params.containsKey('engine')) {
      final rawEngine = params['engine'];
      if (rawEngine is! String || rawEngine.trim().isEmpty) {
        return const PluginActionResult.failure(
          'engine 必须是 auto / cef / system',
          code: 'invalid_params',
        );
      }
      enginePreference = rawEngine.trim().toLowerCase();
      if (enginePreference != 'auto' &&
          enginePreference != 'cef' &&
          enginePreference != 'system') {
        return const PluginActionResult.failure(
          'engine 必须是 auto / cef / system',
          code: 'invalid_params',
        );
      }
    }
    String? userAgent;
    if (params.containsKey('userAgent')) {
      final rawUserAgent = params['userAgent'];
      if (rawUserAgent is! String || rawUserAgent.trim().isEmpty) {
        return const PluginActionResult.failure(
          'userAgent 必须是非空字符串',
          code: 'invalid_params',
        );
      }
      userAgent = rawUserAgent.trim();
    }
    final initialCookies = <BrowserCookie>[];
    if (params.containsKey('cookies')) {
      final rawCookies = params['cookies'];
      if (rawCookies is! List) {
        return const PluginActionResult.failure(
          'cookies 必须是 Cookie 对象数组',
          code: 'invalid_params',
        );
      }
      for (final item in rawCookies) {
        if (item is! Map) {
          return const PluginActionResult.failure(
            'cookies 数组的元素必须是对象',
            code: 'invalid_params',
          );
        }
        final name = item['name'];
        final value = item['value'];
        if (name is! String || name.trim().isEmpty || value is! String) {
          return const PluginActionResult.failure(
            'Cookie 需要字符串 name 与 value',
            code: 'invalid_params',
          );
        }
        final rawDomain = item['domain'];
        final rawPath = item['path'];
        initialCookies.add(
          BrowserCookie(
            name: name.trim(),
            value: value,
            domain: rawDomain is String && rawDomain.trim().isNotEmpty
                ? rawDomain.trim()
                : null,
            path: rawPath is String && rawPath.trim().isNotEmpty
                ? rawPath.trim()
                : '/',
          ),
        );
      }
    }

    final providers =
        providerSource?.call(_browserOpenActionId, context.pluginId) ??
        _defaultProviderRegistry.providersFor(
          _browserOpenActionId,
          excludePluginId: context.pluginId,
        );
    BrowserRuntimeStatus? builtinStatus;
    if (providers.isNotEmpty) {
      builtinStatus = await runtime.detect();
      final pluginOptions = <BrowserProviderOption>[
        for (final provider in providers)
          BrowserProviderOption(
            id: 'plugin:${provider.pluginId}',
            name: provider.name,
            pluginId: provider.pluginId,
            builtin: false,
          ),
      ];
      final options = <BrowserProviderOption>[
        ...pluginOptions,
        if (builtinStatus.available)
          const BrowserProviderOption(
            id: 'builtin',
            name: '内置浏览器',
            pluginId: '',
            builtin: true,
          ),
      ];
      if (options.isNotEmpty) {
        String? selectedId;
        if (options.length == 1) {
          selectedId = options.single.id;
        } else {
          final activeChooser = chooser ?? BrowserProviderChoice.chooser;
          if (activeChooser == null) {
            return const PluginActionResult.failure(
              '有多个浏览器提供者，但选择界面尚未就绪',
              code: 'provider_choice_unavailable',
            );
          }
          selectedId = await activeChooser.choose(
            callerPluginId: context.pluginId,
            providers: options,
          );
          if (selectedId == null) {
            return const PluginActionResult(
              state: <String, Object?>{'opened': false, 'cancelled': true},
            );
          }
        }
        PluginCapabilityProvider? selectedProvider;
        var selectedBuiltin = false;
        for (final option in options) {
          if (option.id != selectedId) {
            continue;
          }
          selectedBuiltin = option.builtin;
          if (!option.builtin) {
            for (final provider in providers) {
              if (provider.pluginId == option.pluginId) {
                selectedProvider = provider;
                break;
              }
            }
          }
          break;
        }
        if (selectedProvider != null) {
          return _invokeProvider(context, selectedProvider, uri, title);
        }
        if (!selectedBuiltin) {
          return const PluginActionResult.failure(
            '选择的浏览器提供者已不可用',
            code: 'provider_unavailable',
          );
        }
      }
    }
    return _openBuiltin(
      context,
      uri,
      title,
      userAgent,
      initialCookies,
      builtinStatus,
      enginePreference,
    );
  }

  Future<PluginActionResult> _invokeProvider(
    PluginInvocationContext context,
    PluginCapabilityProvider provider,
    Uri uri,
    String title,
  ) async {
    final actionParams = <String, Object?>{
      'url': uri.toString(),
      'title': title,
    };
    try {
      final invoker = providerInvoker;
      final result = invoker != null
          ? await invoker(provider, actionParams)
          : await _defaultProviderRegistry.invoke(
              provider,
              _browserOpenActionId,
              actionParams,
              dataDirectory: context.dataDirectory,
              reporter: context.reporter,
              events: context.events,
            );
      if (!result.ok) {
        return result;
      }
      final rawEngine = result.state['engine'];
      final engine = rawEngine is String && rawEngine.trim().isNotEmpty
          ? rawEngine.trim()
          : provider.name;
      final rawOpened = result.state['opened'];
      final rawUrl = result.state['url'];
      final rawTitle = result.state['title'];
      return PluginActionResult(
        state: <String, Object?>{
          'opened': rawOpened is bool ? rawOpened : true,
          'url': rawUrl is String && rawUrl.isNotEmpty
              ? rawUrl
              : uri.toString(),
          'title': rawTitle is String && rawTitle.isNotEmpty ? rawTitle : title,
          'engine': engine,
          'provider': provider.pluginId,
        },
      );
    } catch (error) {
      return PluginActionResult.failure('打开浏览器失败：$error', code: 'open_failed');
    }
  }

  Future<PluginActionResult> _openBuiltin(
    PluginInvocationContext context,
    Uri uri,
    String title,
    String? userAgent,
    List<BrowserCookie> initialCookies,
    BrowserRuntimeStatus? detectedStatus,
    String enginePreference,
  ) async {
    final systemLauncher = launcher ?? BrowserWindowLaunch.launcher;
    final cefSelection = enginePreference == 'system'
        ? null
        : await _resolveCefSelection();
    if (enginePreference == 'cef' && cefSelection == null) {
      return const PluginActionResult.failure(
        'CEF 内核不可用：请先安装 CEF 可选组件并确认原生桥接可用',
        code: 'cef_unavailable',
      );
    }
    final systemStatus = detectedStatus ?? await runtime.detect();
    final status = cefSelection == null
        ? systemStatus
        : BrowserRuntimeStatus(
            platform: systemStatus.platform,
            engine: 'CEF',
            available: true,
            version: cefSelection.version,
            message: cefSelection.message.isEmpty
                ? '使用 CEF 可选组件内核'
                : cefSelection.message,
          );
    final activeLauncher = cefSelection?.launcher ?? systemLauncher;
    if (activeLauncher == null) {
      return const PluginActionResult.failure(
        '内置浏览器窗口尚未就绪',
        code: 'browser_unavailable',
      );
    }
    if (!status.available) {
      return PluginActionResult(
        ok: false,
        code: 'browser_unavailable',
        message: status.message,
        state: status.toState(),
      );
    }
    final profileDirectory = p.join(
      context.dataDirectory.path,
      'browser-profiles',
      _profileSegment(context.pluginId),
    );
    try {
      await Directory(profileDirectory).create(recursive: true);
      await activeLauncher.open(
        BrowserSessionSpec(
          pluginId: context.pluginId,
          url: uri,
          title: title,
          profileDirectory: profileDirectory,
          runtime: status,
          userAgent: userAgent,
          initialCookies: initialCookies,
        ),
      );
    } catch (error) {
      return PluginActionResult.failure(
        '打开内置浏览器失败：$error',
        code: 'open_failed',
      );
    }
    return PluginActionResult(
      state: <String, Object?>{
        'opened': true,
        'url': uri.toString(),
        'title': title,
        'engine': status.engine,
      },
    );
  }

  Future<_CefEngineSelection?> _resolveCefSelection() async {
    final bridge = cefBridge ?? BrowserCefLaunch.bridge;
    final activeLauncher = cefLauncher ?? BrowserCefLaunch.launcher;
    if (bridge == null || activeLauncher == null) {
      return null;
    }
    final component = cefLocator.status();
    final layout = cefLocator.layout();
    if (component == null ||
        !component.installed ||
        layout == null ||
        !layout.isComplete()) {
      return null;
    }
    try {
      final probe = await bridge.probe(componentRoot: layout.rootPath);
      if (!probe.available) {
        return null;
      }
      return _CefEngineSelection(
        launcher: activeLauncher,
        version: probe.version,
        message: probe.message,
      );
    } catch (_) {
      return null;
    }
  }
}

final class _CefEngineSelection {
  const _CefEngineSelection({
    required this.launcher,
    required this.version,
    required this.message,
  });

  final BrowserWindowLauncher launcher;
  final String version;
  final String message;
}

/// `browser.close`
final class BrowserCloseHandler implements PluginActionHandler {
  BrowserCloseHandler({this.launcher});

  final BrowserWindowLauncher? launcher;
  @override
  String get id => 'browser.close';

  @override
  Future<PluginActionResult> invoke(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    if (!context.hasPermission(_browserPermission)) {
      return _permissionDenied();
    }
    final windowLauncher = launcher ?? BrowserWindowLaunch.launcher;
    final cefLauncher = BrowserCefLaunch.launcher;
    try {
      var closed = false;
      if (windowLauncher != null) {
        closed = await windowLauncher.close(context.pluginId);
      }
      if (!closed && cefLauncher != null) {
        closed = await cefLauncher.close(context.pluginId);
      }
      return PluginActionResult(state: <String, Object?>{'closed': closed});
    } catch (error) {
      return PluginActionResult.failure(
        '关闭内置浏览器失败：$error',
        code: 'close_failed',
      );
    }
  }
}

const PluginActionResult _browserNotOpen = PluginActionResult.failure(
  '浏览器窗口尚未打开，请先调用 browser.open',
  code: 'browser_not_open',
);

BrowserSessionHandle? _sessionOf(
  BrowserWindowLauncher? launcher,
  String pluginId,
) {
  final active = launcher ?? BrowserWindowLaunch.launcher;
  final session = active?.sessionOf(pluginId);
  if (session != null) {
    return session;
  }
  return BrowserCefLaunch.launcher?.sessionOf(pluginId);
}

PluginActionResult _operationFailure(String action, Object error) {
  return PluginActionResult.failure(
    '$action失败：$error',
    code: 'browser_operation_failed',
  );
}

String _stringParam(Map<String, Object?> params, String key) {
  final raw = params[key];
  return raw is String ? raw.trim() : '';
}

Object? _jsonFriendly(Object? value) {
  if (value == null || value is String || value is num || value is bool) {
    return value;
  }
  try {
    return jsonEncode(value);
  } catch (_) {
    return value.toString();
  }
}

BrowserRect? _parseRect(Object? raw) {
  if (raw is! Map) {
    return null;
  }
  double? read(String key) {
    final value = raw[key];
    if (value is num) {
      return value.toDouble();
    }
    if (value is String) {
      return double.tryParse(value);
    }
    return null;
  }

  final x = read('x');
  final y = read('y');
  final width = read('width');
  final height = read('height');
  if (x == null || y == null || width == null || height == null) {
    return null;
  }
  if (width <= 0 || height <= 0 || !width.isFinite || !height.isFinite) {
    return null;
  }
  if (!x.isFinite || !y.isFinite) {
    return null;
  }
  return BrowserRect(x: x, y: y, width: width, height: height);
}

/// `browser.eval`
final class BrowserEvalHandler
    implements PluginActionHandler, PluginActionTimeoutAware {
  BrowserEvalHandler({this.launcher});

  final BrowserWindowLauncher? launcher;

  @override
  String get id => 'browser.eval';

  @override
  Duration get timeout => const Duration(seconds: 30);

  @override
  Future<PluginActionResult> invoke(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    if (!context.hasPermission(_browserPermission)) {
      return _permissionDenied();
    }
    final script = _stringParam(params, 'script');
    if (script.isEmpty) {
      return const PluginActionResult.failure(
        '缺少要执行的脚本内容',
        code: 'invalid_params',
      );
    }
    final session = _sessionOf(launcher, context.pluginId);
    if (session == null) {
      return _browserNotOpen;
    }
    try {
      final result = await session.evaluateScript(script);
      return PluginActionResult(
        state: <String, Object?>{
          'result': _jsonFriendly(result),
          'type': result == null ? 'null' : result.runtimeType.toString(),
        },
      );
    } catch (error) {
      return _operationFailure('执行脚本', error);
    }
  }
}

/// `browser.navigate`
final class BrowserNavigateHandler implements PluginActionHandler {
  BrowserNavigateHandler({this.launcher});

  final BrowserWindowLauncher? launcher;

  @override
  String get id => 'browser.navigate';

  @override
  Future<PluginActionResult> invoke(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    if (!context.hasPermission(_browserPermission)) {
      return _permissionDenied();
    }
    final uri = BrowserUrlPolicy.normalize(_stringParam(params, 'url'));
    if (uri == null) {
      return const PluginActionResult.failure(
        '请输入合法的 http/https 地址',
        code: 'invalid_url',
      );
    }
    final session = _sessionOf(launcher, context.pluginId);
    if (session == null) {
      return _browserNotOpen;
    }
    try {
      await session.navigate(uri);
      return PluginActionResult(
        state: <String, Object?>{'navigated': true, 'url': uri.toString()},
      );
    } catch (error) {
      return _operationFailure('导航', error);
    }
  }
}

/// `browser.history`
final class BrowserHistoryHandler implements PluginActionHandler {
  BrowserHistoryHandler({this.launcher});

  final BrowserWindowLauncher? launcher;

  @override
  String get id => 'browser.history';

  @override
  Future<PluginActionResult> invoke(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    if (!context.hasPermission(_browserPermission)) {
      return _permissionDenied();
    }
    final op = _stringParam(params, 'op');
    if (op != 'back' && op != 'forward' && op != 'reload') {
      return const PluginActionResult.failure(
        'op 必须是 back / forward / reload',
        code: 'invalid_params',
      );
    }
    final session = _sessionOf(launcher, context.pluginId);
    if (session == null) {
      return _browserNotOpen;
    }
    try {
      if (op == 'back') {
        await session.goBack();
      } else if (op == 'forward') {
        await session.goForward();
      } else {
        await session.reload();
      }
      return PluginActionResult(
        state: <String, Object?>{'op': op, 'navigated': true},
      );
    } catch (error) {
      return _operationFailure('页面导航', error);
    }
  }
}

/// `browser.url`
final class BrowserUrlHandler implements PluginActionHandler {
  BrowserUrlHandler({this.launcher});

  final BrowserWindowLauncher? launcher;

  @override
  String get id => 'browser.url';

  @override
  Future<PluginActionResult> invoke(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    if (!context.hasPermission(_browserPermission)) {
      return _permissionDenied();
    }
    final session = _sessionOf(launcher, context.pluginId);
    if (session == null) {
      return _browserNotOpen;
    }
    try {
      final url = await session.currentUrl();
      return PluginActionResult(state: <String, Object?>{'url': url ?? ''});
    } catch (error) {
      return _operationFailure('读取当前地址', error);
    }
  }
}

/// `browser.state`
///
/// 返回当前插件浏览器会话的状态快照；尚未打开时返回 opened=false。
final class BrowserStateHandler implements PluginActionHandler {
  BrowserStateHandler({this.launcher});

  final BrowserWindowLauncher? launcher;

  @override
  String get id => 'browser.state';

  @override
  Future<PluginActionResult> invoke(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    if (!context.hasPermission(_browserPermission)) {
      return _permissionDenied();
    }
    final session = _sessionOf(launcher, context.pluginId);
    if (session == null) {
      return PluginActionResult(state: const BrowserSessionState().toState());
    }
    if (session is BrowserSessionStateSource) {
      return PluginActionResult(
        state: (session as BrowserSessionStateSource).state.toState(),
      );
    }
    try {
      final url = await session.currentUrl();
      return PluginActionResult(
        state: BrowserSessionState(opened: true, url: url ?? '').toState(),
      );
    } catch (error) {
      return _operationFailure('读取浏览器状态', error);
    }
  }
}

/// `browser.ua`
final class BrowserUserAgentHandler implements PluginActionHandler {
  BrowserUserAgentHandler({this.launcher});

  final BrowserWindowLauncher? launcher;

  @override
  String get id => 'browser.ua';

  @override
  Future<PluginActionResult> invoke(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    if (!context.hasPermission(_browserPermission)) {
      return _permissionDenied();
    }
    final session = _sessionOf(launcher, context.pluginId);
    if (session == null) {
      return _browserNotOpen;
    }
    final hasUserAgent = params.containsKey('userAgent');
    final rawUserAgent = params['userAgent'];
    String? nextUserAgent;
    if (hasUserAgent) {
      if (rawUserAgent is! String) {
        return const PluginActionResult.failure(
          'userAgent 必须是字符串',
          code: 'invalid_params',
        );
      }
      nextUserAgent = rawUserAgent.trim();
      if (nextUserAgent.isEmpty) {
        return const PluginActionResult.failure(
          'userAgent 不能为空',
          code: 'invalid_params',
        );
      }
    }
    try {
      if (nextUserAgent != null) {
        await session.setUserAgent(nextUserAgent);
      }
      final userAgent = await session.getUserAgent();
      return PluginActionResult(
        state: <String, Object?>{
          'userAgent': userAgent ?? '',
          'updated': nextUserAgent != null,
        },
      );
    } catch (error) {
      return _operationFailure('设置 User-Agent', error);
    }
  }
}

/// `browser.cookies`
final class BrowserCookiesHandler implements PluginActionHandler {
  BrowserCookiesHandler({this.launcher});

  final BrowserWindowLauncher? launcher;

  @override
  String get id => 'browser.cookies';

  @override
  Future<PluginActionResult> invoke(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    if (!context.hasPermission(_browserPermission)) {
      return _permissionDenied();
    }
    final uri = BrowserUrlPolicy.normalize(_stringParam(params, 'url'));
    if (uri == null) {
      return const PluginActionResult.failure(
        '请输入合法的 http/https 地址',
        code: 'invalid_url',
      );
    }
    final session = _sessionOf(launcher, context.pluginId);
    if (session == null) {
      return _browserNotOpen;
    }
    final op = _stringParam(params, 'op').isEmpty
        ? 'list'
        : _stringParam(params, 'op');
    final name = _stringParam(params, 'name');
    final value = _stringParam(params, 'value');
    final domain = _stringParam(params, 'domain').isEmpty
        ? null
        : _stringParam(params, 'domain');
    final rawPath = _stringParam(params, 'path');
    final path = rawPath.isEmpty ? '/' : rawPath;
    try {
      if (op == 'list') {
        final cookies = await session.getCookies(uri);
        return PluginActionResult(
          state: <String, Object?>{
            'url': uri.toString(),
            'cookies': <Object?>[
              for (final cookie in cookies) cookie.toState(),
            ],
          },
        );
      }
      if (op == 'set') {
        if (name.isEmpty || value.isEmpty) {
          return const PluginActionResult.failure(
            '设置 Cookie 需要非空的 name 与 value',
            code: 'invalid_params',
          );
        }
        final changed = await session.setCookie(
          url: uri,
          name: name,
          value: value,
          path: path,
          domain: domain,
        );
        return PluginActionResult(
          state: <String, Object?>{
            'url': uri.toString(),
            'name': name,
            'changed': changed,
          },
        );
      }
      if (op == 'delete') {
        if (name.isEmpty) {
          return const PluginActionResult.failure(
            '删除 Cookie 需要 name',
            code: 'invalid_params',
          );
        }
        final deleted = await session.deleteCookie(
          url: uri,
          name: name,
          path: path,
          domain: domain,
        );
        return PluginActionResult(
          state: <String, Object?>{
            'url': uri.toString(),
            'name': name,
            'deleted': deleted,
          },
        );
      }
      if (op == 'clear') {
        final cleared = await session.clearCookies(uri);
        return PluginActionResult(
          state: <String, Object?>{'url': uri.toString(), 'cleared': cleared},
        );
      }
      return PluginActionResult.failure(
        '不支持的 Cookie 操作：$op',
        code: 'invalid_params',
      );
    } catch (error) {
      return _operationFailure('操作 Cookie', error);
    }
  }
}

/// `browser.screenshot`
final class BrowserScreenshotHandler
    implements PluginActionHandler, PluginActionTimeoutAware {
  BrowserScreenshotHandler({this.launcher});

  final BrowserWindowLauncher? launcher;

  @override
  String get id => 'browser.screenshot';

  @override
  Duration get timeout => const Duration(seconds: 30);

  @override
  Future<PluginActionResult> invoke(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    if (!context.hasPermission(_browserPermission)) {
      return _permissionDenied();
    }
    final selector = _stringParam(params, 'selector');
    final rect = _parseRect(params['rect']);
    if (selector.isEmpty && rect == null) {
      return const PluginActionResult.failure(
        '需要 selector 或 rect（x/y/width/height）',
        code: 'invalid_params',
      );
    }
    final session = _sessionOf(launcher, context.pluginId);
    if (session == null) {
      return _browserNotOpen;
    }
    try {
      final shot = selector.isEmpty
          ? await session.captureRect(rect!)
          : await session.captureElement(selector);
      if (shot == null) {
        return PluginActionResult.failure(
          selector.isEmpty ? '截图失败' : '未找到元素 $selector 或截图失败',
          code: selector.isEmpty ? 'capture_failed' : 'element_not_found',
        );
      }
      return PluginActionResult(
        state: <String, Object?>{
          'imageBase64': base64Encode(shot.bytes),
          'mimeType': shot.mimeType,
          if (selector.isEmpty)
            'rect': rect!.toState()
          else
            'selector': selector,
        },
      );
    } catch (error) {
      return _operationFailure('截图', error);
    }
  }
}

/// `browser.network`
final class BrowserNetworkHandler implements PluginActionHandler {
  BrowserNetworkHandler({this.launcher});

  final BrowserWindowLauncher? launcher;

  @override
  String get id => 'browser.network';

  @override
  Future<PluginActionResult> invoke(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    if (!context.hasPermission(_browserPermission)) {
      return _permissionDenied();
    }
    final session = _sessionOf(launcher, context.pluginId);
    if (session == null) {
      return _browserNotOpen;
    }
    final op = _stringParam(params, 'op').isEmpty
        ? 'list'
        : _stringParam(params, 'op');
    try {
      if (op == 'clear') {
        await session.clearNetworkEntries();
        return PluginActionResult(
          state: <String, Object?>{
            'supported': session.networkCaptureSupported,
            'cleared': true,
          },
        );
      }
      if (op != 'list') {
        return PluginActionResult.failure(
          '不支持的网络捕获操作：$op',
          code: 'invalid_params',
        );
      }
      final allEntries = await session.networkEntries();
      final urlContains = _stringParam(params, 'urlContains').toLowerCase();
      final methodFilter = _stringParam(params, 'method').toUpperCase();
      final entries = <BrowserNetworkEntry>[
        for (final entry in allEntries)
          if ((urlContains.isEmpty ||
                  entry.url.toLowerCase().contains(urlContains)) &&
              (methodFilter.isEmpty || entry.method == methodFilter))
            entry,
      ];
      return PluginActionResult(
        state: <String, Object?>{
          'supported': session.networkCaptureSupported,
          'count': entries.length,
          'totalCount': allEntries.length,
          'entries': <Object?>[for (final entry in entries) entry.toState()],
        },
      );
    } catch (error) {
      return _operationFailure('读取网络捕获', error);
    }
  }
}
