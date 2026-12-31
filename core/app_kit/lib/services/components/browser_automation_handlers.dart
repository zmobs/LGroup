import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'package:lgroup_plugin_engine/lgroup_plugin_engine.dart';

import 'browser_cef_action_handlers.dart';
import 'browser_url_policy.dart';
import 'browser_window_service.dart';
import 'cef_browser_bridge.dart';

const String _browserPermission = 'component.browser';
const int _maxSessionsTotal = 8;
const int _maxSessionsPerPlugin = 4;
const int _defaultViewportWidth = 1280;
const int _defaultViewportHeight = 720;
const int _maxViewportSide = 4096;
const Duration _idleTimeout = Duration(minutes: 10);
const Duration _pollInterval = Duration(milliseconds: 100);

PluginActionResult _permissionDenied() {
  return const PluginActionResult.failure(
    '插件没有声明 component.browser 权限',
    code: 'permission_denied',
  );
}

PluginActionResult _operationFailure(String action, Object error) {
  return PluginActionResult.failure(
    '$action失败：$error',
    code: 'browser_automation_failed',
  );
}

String _stringParam(Map<String, Object?> params, String key) {
  final raw = params[key];
  return raw is String ? raw.trim() : '';
}

int? _intParam(Map<String, Object?> params, String key) {
  final raw = params[key];
  if (raw is int) {
    return raw;
  }
  if (raw is num) {
    return raw.toInt();
  }
  if (raw is String) {
    return int.tryParse(raw.trim());
  }
  return null;
}

bool _boolParam(
  Map<String, Object?> params,
  String key, {
  bool fallback = false,
}) {
  final raw = params[key];
  return raw is bool ? raw : fallback;
}

final class _AutomationSession {
  _AutomationSession({
    required this.sessionId,
    required this.ownerPluginId,
    required this.bridge,
    required this.profileDirectory,
    required this.ephemeral,
    required this.viewportWidth,
    required this.viewportHeight,
  });

  final String sessionId;
  final String ownerPluginId;
  final CefBrowserBridge bridge;
  final String profileDirectory;
  final bool ephemeral;
  int viewportWidth;
  int viewportHeight;
  DateTime lastUsedAt = DateTime.now();
}

/// 无头浏览器自动化会话表：按创建插件隔离、显式 sessionId、空闲回收。
final class BrowserAutomationManager {
  BrowserAutomationManager({
    CefBrowserBridge? Function()? bridgeProvider,
    Future<CefHeadlessBrowserBridge?> Function()? resolveBridge,
    this.locator = const BrowserCefComponentLocator(),
    this.idleTimeout = _idleTimeout,
    this.maxSessionsTotal = _maxSessionsTotal,
    this.maxSessionsPerPlugin = _maxSessionsPerPlugin,
  }) : _bridgeProvider = bridgeProvider ?? (() => BrowserCefLaunch.bridge),
       _resolveOverride = resolveBridge;

  static final BrowserAutomationManager instance = BrowserAutomationManager();

  final CefBrowserBridge? Function() _bridgeProvider;
  final Future<CefHeadlessBrowserBridge?> Function()? _resolveOverride;
  final BrowserCefComponentLocator locator;
  final Duration idleTimeout;
  final int maxSessionsTotal;
  final int maxSessionsPerPlugin;

  final Map<String, _AutomationSession> _sessions =
      <String, _AutomationSession>{};
  int _sequence = 0;

  Iterable<_AutomationSession> _owned(String pluginId) =>
      _sessions.values.where((s) => s.ownerPluginId == pluginId);

  _AutomationSession? _findOwned(String pluginId, String sessionId) {
    final session = _sessions[sessionId];
    if (session == null || session.ownerPluginId != pluginId) {
      return null;
    }
    return session;
  }

  Future<void> _purgeIdle() async {
    final now = DateTime.now();
    final expired = <_AutomationSession>[
      for (final session in _sessions.values)
        if (now.difference(session.lastUsedAt) > idleTimeout) session,
    ];
    for (final session in expired) {
      await _closeSession(session);
    }
  }

  Future<void> _closeSession(_AutomationSession session) async {
    _sessions.remove(session.sessionId);
    try {
      await session.bridge.close(session.sessionId);
    } catch (_) {}
    if (session.ephemeral) {
      try {
        final dir = Directory(session.profileDirectory);
        if (await dir.exists()) {
          await dir.delete(recursive: true);
        }
      } catch (_) {}
    }
  }

  Future<CefHeadlessBrowserBridge?> _resolveHeadlessBridge() async {
    final override = _resolveOverride;
    if (override != null) {
      return override();
    }
    final bridge = _bridgeProvider();
    if (bridge is! CefHeadlessBrowserBridge) {
      return null;
    }
    final component = locator.status();
    final layout = locator.layout();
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
    } catch (_) {
      return null;
    }
    return bridge;
  }

  Future<PluginActionResult> open(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    await _purgeIdle();
    final rawUrl = _stringParam(params, 'url');
    final uri = BrowserUrlPolicy.normalize(rawUrl);
    if (uri == null) {
      return const PluginActionResult.failure(
        '请输入合法的 http/https 地址',
        code: 'invalid_url',
      );
    }
    final width = (_intParam(params, 'viewportWidth') ?? _defaultViewportWidth)
        .clamp(320, _maxViewportSide)
        .toInt();
    final height =
        (_intParam(params, 'viewportHeight') ?? _defaultViewportHeight)
            .clamp(240, _maxViewportSide)
            .toInt();
    if (_owned(context.pluginId).length >= maxSessionsPerPlugin) {
      return PluginActionResult.failure(
        '自动化会话数量超过上限（$maxSessionsPerPlugin），请先关闭不用的会话',
        code: 'session_limit',
      );
    }
    if (_sessions.length >= maxSessionsTotal) {
      return const PluginActionResult.failure(
        '自动化会话总数超过上限，请先关闭不用的会话',
        code: 'session_limit',
      );
    }
    final bridge = await _resolveHeadlessBridge();
    if (bridge == null) {
      return const PluginActionResult.failure(
        '无头浏览器不可用：请先安装 CEF 可选组件并确认原生宿主支持无头模式',
        code: 'cef_unavailable',
      );
    }
    final ephemeral = _boolParam(params, 'ephemeral', fallback: true);
    final sessionId =
        'auto_${DateTime.now().microsecondsSinceEpoch}_${++_sequence}';
    final profileRoot = p.join(
      context.dataDirectory.path,
      'browser-automation',
      ephemeral ? 'ephemeral' : 'profiles',
    );
    final profileDirectory = p.join(profileRoot, sessionId);
    final userAgent = _stringParam(params, 'userAgent');
    final cookies = _parseCookies(params['cookies']);
    try {
      await Directory(profileDirectory).create(recursive: true);
      await bridge.openHeadless(
        sessionId: sessionId,
        url: uri,
        title: uri.host,
        profileDirectory: profileDirectory,
        viewportWidth: width,
        viewportHeight: height,
        userAgent: userAgent.isEmpty ? null : userAgent,
        initialCookies: cookies,
      );
    } catch (error) {
      try {
        final dir = Directory(profileDirectory);
        if (await dir.exists()) {
          await dir.delete(recursive: true);
        }
      } catch (_) {}
      return _operationFailure('打开无头浏览器会话', error);
    }
    _sessions[sessionId] = _AutomationSession(
      sessionId: sessionId,
      ownerPluginId: context.pluginId,
      bridge: bridge,
      profileDirectory: profileDirectory,
      ephemeral: ephemeral,
      viewportWidth: width,
      viewportHeight: height,
    );
    return PluginActionResult(
      state: <String, Object?>{
        'sessionId': sessionId,
        'url': uri.toString(),
        'engine': 'CEF',
        'headless': true,
        'ephemeral': ephemeral,
        'viewportWidth': width,
        'viewportHeight': height,
      },
    );
  }

  Future<PluginActionResult> close(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    await _purgeIdle();
    final sessionId = _stringParam(params, 'sessionId');
    final session = _findOwned(context.pluginId, sessionId);
    if (session == null) {
      return const PluginActionResult.failure(
        '自动化会话不存在或不属于当前插件',
        code: 'session_not_found',
      );
    }
    await _closeSession(session);
    return PluginActionResult(state: <String, Object?>{'closed': true});
  }

  Future<PluginActionResult> list(PluginInvocationContext context) async {
    await _purgeIdle();
    final sessions = <Object?>[
      for (final session in _owned(context.pluginId))
        <String, Object?>{
          'sessionId': session.sessionId,
          'ephemeral': session.ephemeral,
          'viewportWidth': session.viewportWidth,
          'viewportHeight': session.viewportHeight,
        },
    ];
    return PluginActionResult(
      state: <String, Object?>{'count': sessions.length, 'sessions': sessions},
    );
  }

  _AutomationSession? _touch(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) {
    final session = _findOwned(
      context.pluginId,
      _stringParam(params, 'sessionId'),
    );
    session?.lastUsedAt = DateTime.now();
    return session;
  }

  Future<PluginActionResult> goto(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    await _purgeIdle();
    final session = _touch(context, params);
    if (session == null) {
      return _sessionNotFound();
    }
    final uri = BrowserUrlPolicy.normalize(_stringParam(params, 'url'));
    if (uri == null) {
      return const PluginActionResult.failure(
        '请输入合法的 http/https 地址',
        code: 'invalid_url',
      );
    }
    final waitUntil =
        (_stringParam(params, 'waitUntil').isEmpty
                ? 'load'
                : _stringParam(params, 'waitUntil'))
            .toLowerCase();
    if (waitUntil != 'load' &&
        waitUntil != 'domcontentloaded' &&
        waitUntil != 'networkidle' &&
        waitUntil != 'none') {
      return const PluginActionResult.failure(
        'waitUntil 必须是 load / domcontentloaded / networkidle / none',
        code: 'invalid_params',
      );
    }
    final timeoutMs = (_intParam(params, 'timeoutMs') ?? 15000)
        .clamp(1000, 60000)
        .toInt();
    try {
      await session.bridge.navigate(session.sessionId, uri);
      if (waitUntil != 'none') {
        await Future<void>.delayed(const Duration(milliseconds: 180));
        final condition = waitUntil == 'domcontentloaded'
            ? "document.readyState === 'interactive' || document.readyState === 'complete'"
            : "document.readyState === 'complete'";
        final loaded = await _waitCondition(
          session.bridge,
          session.sessionId,
          condition,
          timeoutMs,
        );
        if (!loaded) {
          return PluginActionResult.failure(
            '等待页面加载超时（$timeoutMs ms）',
            code: 'timeout',
          );
        }
        if (waitUntil == 'networkidle') {
          await _waitNetworkIdle(session.bridge, session.sessionId, timeoutMs);
        }
      }
      final url =
          await session.bridge.currentUrl(session.sessionId) ?? uri.toString();
      final title = await _evaluateString(
        session.bridge,
        session.sessionId,
        'document.title',
      );
      return PluginActionResult(
        state: <String, Object?>{
          'url': url,
          'title': title,
          'waitUntil': waitUntil,
        },
      );
    } catch (error) {
      return _operationFailure('页面跳转', error);
    }
  }

  Future<PluginActionResult> evaluate(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    await _purgeIdle();
    final session = _touch(context, params);
    if (session == null) {
      return _sessionNotFound();
    }
    final script = _stringParam(params, 'script');
    if (script.isEmpty) {
      return const PluginActionResult.failure(
        '缺少要执行的脚本内容',
        code: 'invalid_params',
      );
    }
    try {
      final result = await session.bridge.evaluateScript(
        session.sessionId,
        script,
      );
      return PluginActionResult(
        state: <String, Object?>{
          'result': scriptResultToString(result),
          'type': result == null ? 'null' : result.runtimeType.toString(),
        },
      );
    } catch (error) {
      return _operationFailure('执行脚本', error);
    }
  }

  Future<PluginActionResult> waitFor(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    await _purgeIdle();
    final session = _touch(context, params);
    if (session == null) {
      return _sessionNotFound();
    }
    final selector = _stringParam(params, 'selector');
    final function = _stringParam(params, 'function');
    if (selector.isEmpty && function.isEmpty) {
      return const PluginActionResult.failure(
        '缺少 selector 或 function 参数',
        code: 'invalid_params',
      );
    }
    final timeoutMs = (_intParam(params, 'timeoutMs') ?? 15000)
        .clamp(1000, 60000)
        .toInt();
    final condition = selector.isNotEmpty
        ? 'Boolean(document.querySelector(${jsonEncode(selector)}))'
        : 'Boolean($function)';
    try {
      final matched = await _waitCondition(
        session.bridge,
        session.sessionId,
        condition,
        timeoutMs,
      );
      if (!matched) {
        return PluginActionResult.failure(
          '等待条件超时（$timeoutMs ms）',
          code: 'timeout',
        );
      }
      return PluginActionResult(
        state: <String, Object?>{
          'matched': true,
          if (selector.isNotEmpty) 'selector': selector,
          if (function.isNotEmpty) 'function': function,
        },
      );
    } catch (error) {
      return _operationFailure('等待页面条件', error);
    }
  }

  Future<PluginActionResult> click(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    await _purgeIdle();
    final session = _touch(context, params);
    if (session == null) {
      return _sessionNotFound();
    }
    final selector = _stringParam(params, 'selector');
    final text = _stringParam(params, 'text');
    if (selector.isEmpty && text.isEmpty) {
      return const PluginActionResult.failure(
        '缺少 selector 或 text 参数',
        code: 'invalid_params',
      );
    }
    final script =
        '''
(() => {
  const selector = ${jsonEncode(selector)};
  const text = ${jsonEncode(text)};
  let el = selector ? document.querySelector(selector) : null;
  if (!el && text) {
    const candidates = Array.from(document.querySelectorAll('a,button,[role="button"],input[type="submit"],input[type="button"],[onclick]'));
    el = candidates.find((node) => ((node.innerText || node.value || node.getAttribute('aria-label') || '') + '').trim().includes(text)) || null;
  }
  if (!el) return false;
  el.scrollIntoView({ block: 'center', inline: 'center' });
  if (typeof el.click === 'function') { el.click(); }
  else { el.dispatchEvent(new MouseEvent('click', { bubbles: true, cancelable: true, view: window })); }
  return true;
})()
''';
    try {
      final result = await session.bridge.evaluateScript(
        session.sessionId,
        script,
      );
      if (result != true) {
        return const PluginActionResult.failure(
          '没有找到要点击的元素',
          code: 'element_not_found',
        );
      }
      final waitFor = _stringParam(params, 'waitFor');
      if (waitFor.isNotEmpty) {
        final timeoutMs = (_intParam(params, 'timeoutMs') ?? 15000)
            .clamp(1000, 60000)
            .toInt();
        final matched = await _waitCondition(
          session.bridge,
          session.sessionId,
          'Boolean(document.querySelector(${jsonEncode(waitFor)}))',
          timeoutMs,
        );
        if (!matched) {
          return PluginActionResult.failure(
            '点击后等待元素超时（$timeoutMs ms）',
            code: 'timeout',
          );
        }
      }
      return PluginActionResult(
        state: <String, Object?>{
          'clicked': true,
          if (selector.isNotEmpty) 'selector': selector,
          if (text.isNotEmpty) 'text': text,
        },
      );
    } catch (error) {
      return _operationFailure('点击元素', error);
    }
  }

  Future<PluginActionResult> fill(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    await _purgeIdle();
    final session = _touch(context, params);
    if (session == null) {
      return _sessionNotFound();
    }
    final selector = _stringParam(params, 'selector');
    if (selector.isEmpty) {
      return const PluginActionResult.failure(
        '缺少 selector 参数',
        code: 'invalid_params',
      );
    }
    final rawValue = params['value'];
    final value = rawValue == null ? '' : '$rawValue';
    final script =
        '''
(() => {
  const el = document.querySelector(${jsonEncode(selector)});
  if (!el) return false;
  const value = ${jsonEncode(value)};
  el.focus();
  if (el instanceof HTMLInputElement || el instanceof HTMLTextAreaElement) {
    const proto = el instanceof HTMLInputElement ? HTMLInputElement.prototype : HTMLTextAreaElement.prototype;
    const setter = Object.getOwnPropertyDescriptor(proto, 'value')?.set;
    if (setter) { setter.call(el, value); } else { el.value = value; }
  } else if (el.isContentEditable) {
    el.textContent = value;
  } else {
    el.value = value;
  }
  el.dispatchEvent(new Event('input', { bubbles: true }));
  el.dispatchEvent(new Event('change', { bubbles: true }));
  return true;
})()
''';
    try {
      final result = await session.bridge.evaluateScript(
        session.sessionId,
        script,
      );
      if (result != true) {
        return const PluginActionResult.failure(
          '没有找到要填写的元素',
          code: 'element_not_found',
        );
      }
      return PluginActionResult(
        state: <String, Object?>{'filled': true, 'selector': selector},
      );
    } catch (error) {
      return _operationFailure('填写表单', error);
    }
  }

  Future<PluginActionResult> content(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    await _purgeIdle();
    final session = _touch(context, params);
    if (session == null) {
      return _sessionNotFound();
    }
    final selector = _stringParam(params, 'selector');
    final textOnly = _boolParam(params, 'textOnly');
    final script = selector.isEmpty
        ? (textOnly
              ? "(document.body ? (document.body.innerText || document.body.textContent || '') : '')"
              : "(document.documentElement ? document.documentElement.outerHTML : '')")
        : '''
(() => {
  const el = document.querySelector(${jsonEncode(selector)});
  if (!el) return null;
  return ${textOnly ? "(el.innerText || el.textContent || '')" : 'el.outerHTML'};
})()
''';
    try {
      final result = await session.bridge.evaluateScript(
        session.sessionId,
        script,
      );
      final found = result != null;
      return PluginActionResult(
        state: <String, Object?>{
          'found': found,
          'content': result == null ? '' : '$result',
          if (selector.isNotEmpty) 'selector': selector,
          'textOnly': textOnly,
        },
      );
    } catch (error) {
      return _operationFailure('读取页面内容', error);
    }
  }

  Future<PluginActionResult> screenshot(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    await _purgeIdle();
    final session = _touch(context, params);
    if (session == null) {
      return _sessionNotFound();
    }
    final selector = _stringParam(params, 'selector');
    BrowserScreenshot? shot;
    BrowserRect? rect;
    try {
      if (selector.isNotEmpty) {
        shot = await session.bridge.captureElement(session.sessionId, selector);
      } else {
        rect =
            _parseRect(params['rect']) ??
            BrowserRect(
              x: 0,
              y: 0,
              width: session.viewportWidth.toDouble(),
              height: session.viewportHeight.toDouble(),
            );
        shot = await session.bridge.captureRect(session.sessionId, rect);
      }
    } catch (error) {
      return _operationFailure('截图', error);
    }
    if (shot == null) {
      return const PluginActionResult.failure(
        '截图失败：没有得到图像数据',
        code: 'screenshot_failed',
      );
    }
    return PluginActionResult(
      state: <String, Object?>{
        'imageBase64': base64Encode(shot.bytes),
        'mimeType': shot.mimeType,
        if (selector.isNotEmpty) 'selector': selector,
        if (rect != null) 'rect': rect.toState(),
      },
    );
  }

  Future<PluginActionResult> cookies(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    await _purgeIdle();
    final session = _touch(context, params);
    if (session == null) {
      return _sessionNotFound();
    }
    final op =
        (_stringParam(params, 'op').isEmpty
                ? 'list'
                : _stringParam(params, 'op'))
            .toLowerCase();
    if (op != 'list' && op != 'set' && op != 'delete' && op != 'clear') {
      return const PluginActionResult.failure(
        'op 必须是 list / set / delete / clear',
        code: 'invalid_params',
      );
    }
    String rawUrl = _stringParam(params, 'url');
    if (rawUrl.isEmpty) {
      rawUrl = await session.bridge.currentUrl(session.sessionId) ?? '';
    }
    final uri = BrowserUrlPolicy.normalize(rawUrl);
    if (uri == null) {
      return const PluginActionResult.failure(
        '缺少合法的 url（或当前页面不是 http/https）',
        code: 'invalid_url',
      );
    }
    try {
      if (op == 'list') {
        final list = await session.bridge.getCookies(session.sessionId, uri);
        return PluginActionResult(
          state: <String, Object?>{
            'url': uri.toString(),
            'cookies': <Object?>[for (final cookie in list) cookie.toState()],
            'count': list.length,
          },
        );
      }
      if (op == 'clear') {
        final ok = await session.bridge.clearCookies(session.sessionId, uri);
        return PluginActionResult(
          state: <String, Object?>{'url': uri.toString(), 'cleared': ok},
        );
      }
      final name = _stringParam(params, 'name');
      if (name.isEmpty) {
        return const PluginActionResult.failure(
          'set/delete 需要 name 参数',
          code: 'invalid_params',
        );
      }
      final domain = _stringParam(params, 'domain');
      final rawPath = _stringParam(params, 'path');
      final path = rawPath.isEmpty ? '/' : rawPath;
      if (op == 'set') {
        final ok = await session.bridge.setCookie(
          session.sessionId,
          url: uri,
          name: name,
          value: _stringParam(params, 'value'),
          path: path,
          domain: domain.isEmpty ? null : domain,
        );
        return PluginActionResult(
          state: <String, Object?>{'url': uri.toString(), 'changed': ok},
        );
      }
      final ok = await session.bridge.deleteCookie(
        session.sessionId,
        url: uri,
        name: name,
        path: path,
        domain: domain.isEmpty ? null : domain,
      );
      return PluginActionResult(
        state: <String, Object?>{'url': uri.toString(), 'deleted': ok},
      );
    } catch (error) {
      return _operationFailure('操作 Cookie', error);
    }
  }

  Future<PluginActionResult> network(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    await _purgeIdle();
    final session = _touch(context, params);
    if (session == null) {
      return _sessionNotFound();
    }
    final op =
        (_stringParam(params, 'op').isEmpty
                ? 'list'
                : _stringParam(params, 'op'))
            .toLowerCase();
    if (op != 'list' && op != 'clear') {
      return const PluginActionResult.failure(
        'op 必须是 list / clear',
        code: 'invalid_params',
      );
    }
    try {
      if (op == 'clear') {
        await session.bridge.clearNetworkEntries(session.sessionId);
        return PluginActionResult(
          state: <String, Object?>{'supported': true, 'cleared': true},
        );
      }
      final all = await session.bridge.networkEntries(session.sessionId);
      final urlContains = _stringParam(params, 'urlContains').toLowerCase();
      final method = _stringParam(params, 'method').toUpperCase();
      final filtered = <BrowserNetworkEntry>[
        for (final entry in all)
          if ((urlContains.isEmpty ||
                  entry.url.toLowerCase().contains(urlContains)) &&
              (method.isEmpty || entry.method.toUpperCase() == method))
            entry,
      ];
      return PluginActionResult(
        state: <String, Object?>{
          'supported': true,
          'count': filtered.length,
          'totalCount': all.length,
          'entries': <Object?>[for (final entry in filtered) entry.toState()],
        },
      );
    } catch (error) {
      return _operationFailure('读取网络记录', error);
    }
  }

  PluginActionResult _sessionNotFound() {
    return const PluginActionResult.failure(
      '自动化会话不存在或不属于当前插件',
      code: 'session_not_found',
    );
  }
}

List<BrowserCookie> _parseCookies(Object? raw) {
  if (raw is! List) {
    return const <BrowserCookie>[];
  }
  final cookies = <BrowserCookie>[];
  for (final item in raw) {
    if (item is! Map) {
      continue;
    }
    final name = '${item['name'] ?? ''}'.trim();
    if (name.isEmpty) {
      continue;
    }
    final domain = item['domain'];
    final path = item['path'];
    cookies.add(
      BrowserCookie(
        name: name,
        value: '${item['value'] ?? ''}',
        domain: domain is String && domain.trim().isNotEmpty
            ? domain.trim()
            : null,
        path: path is String && path.trim().isNotEmpty ? path.trim() : null,
      ),
    );
  }
  return cookies;
}

BrowserRect? _parseRect(Object? raw) {
  if (raw is! Map) {
    return null;
  }
  final x = _numOf(raw['x']);
  final y = _numOf(raw['y']);
  final width = _numOf(raw['width']);
  final height = _numOf(raw['height']);
  if (x == null || y == null || width == null || height == null) {
    return null;
  }
  if (width <= 0 || height <= 0) {
    return null;
  }
  return BrowserRect(x: x, y: y, width: width, height: height);
}

double? _numOf(Object? value) {
  if (value is num) {
    return value.toDouble();
  }
  if (value is String) {
    return double.tryParse(value.trim());
  }
  return null;
}

String scriptResultToString(Object? value) {
  if (value == null || value is String || value is num || value is bool) {
    return value is String ? value : '$value';
  }
  try {
    return jsonEncode(value);
  } catch (_) {
    return '$value';
  }
}

Future<bool> _waitCondition(
  CefBrowserBridge bridge,
  String sessionId,
  String condition,
  int timeoutMs,
) async {
  final deadline = DateTime.now().add(Duration(milliseconds: timeoutMs));
  while (DateTime.now().isBefore(deadline)) {
    try {
      final result = await bridge.evaluateScript(sessionId, condition);
      if (result == true) {
        return true;
      }
    } catch (_) {}
    await Future<void>.delayed(_pollInterval);
  }
  return false;
}

Future<String> _evaluateString(
  CefBrowserBridge bridge,
  String sessionId,
  String script,
) async {
  try {
    final raw = await bridge.evaluateScript(sessionId, script);
    return raw == null ? '' : '$raw';
  } catch (_) {
    return '';
  }
}

Future<void> _waitNetworkIdle(
  CefBrowserBridge bridge,
  String sessionId,
  int timeoutMs,
) async {
  final deadline = DateTime.now().add(Duration(milliseconds: timeoutMs));
  var lastCount = -1;
  var stableSince = DateTime.now();
  while (DateTime.now().isBefore(deadline)) {
    var count = 0;
    try {
      count = (await bridge.networkEntries(sessionId)).length;
    } catch (_) {}
    if (count != lastCount) {
      lastCount = count;
      stableSince = DateTime.now();
    } else if (DateTime.now().difference(stableSince) >=
        const Duration(milliseconds: 600)) {
      return;
    }
    await Future<void>.delayed(_pollInterval);
  }
}

final class BrowserSessionOpenHandler
    implements PluginActionHandler, PluginActionTimeoutAware {
  BrowserSessionOpenHandler({BrowserAutomationManager? manager})
    : manager = manager ?? BrowserAutomationManager.instance;

  final BrowserAutomationManager manager;

  @override
  String get id => 'browser.session.open';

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
    return manager.open(context, params);
  }
}

final class BrowserSessionCloseHandler implements PluginActionHandler {
  BrowserSessionCloseHandler({BrowserAutomationManager? manager})
    : manager = manager ?? BrowserAutomationManager.instance;

  final BrowserAutomationManager manager;

  @override
  String get id => 'browser.session.close';

  @override
  Future<PluginActionResult> invoke(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    if (!context.hasPermission(_browserPermission)) {
      return _permissionDenied();
    }
    return manager.close(context, params);
  }
}

final class BrowserSessionListHandler implements PluginActionHandler {
  BrowserSessionListHandler({BrowserAutomationManager? manager})
    : manager = manager ?? BrowserAutomationManager.instance;

  final BrowserAutomationManager manager;

  @override
  String get id => 'browser.session.list';

  @override
  Future<PluginActionResult> invoke(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    if (!context.hasPermission(_browserPermission)) {
      return _permissionDenied();
    }
    return manager.list(context);
  }
}

final class BrowserPageGotoHandler
    implements PluginActionHandler, PluginActionTimeoutAware {
  BrowserPageGotoHandler({BrowserAutomationManager? manager})
    : manager = manager ?? BrowserAutomationManager.instance;

  final BrowserAutomationManager manager;

  @override
  String get id => 'browser.page.goto';

  @override
  Duration get timeout => const Duration(seconds: 70);

  @override
  Future<PluginActionResult> invoke(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    if (!context.hasPermission(_browserPermission)) {
      return _permissionDenied();
    }
    return manager.goto(context, params);
  }
}

final class BrowserPageEvaluateHandler
    implements PluginActionHandler, PluginActionTimeoutAware {
  BrowserPageEvaluateHandler({BrowserAutomationManager? manager})
    : manager = manager ?? BrowserAutomationManager.instance;

  final BrowserAutomationManager manager;

  @override
  String get id => 'browser.page.evaluate';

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
    return manager.evaluate(context, params);
  }
}

final class BrowserPageWaitForHandler
    implements PluginActionHandler, PluginActionTimeoutAware {
  BrowserPageWaitForHandler({BrowserAutomationManager? manager})
    : manager = manager ?? BrowserAutomationManager.instance;

  final BrowserAutomationManager manager;

  @override
  String get id => 'browser.page.wait_for';

  @override
  Duration get timeout => const Duration(seconds: 70);

  @override
  Future<PluginActionResult> invoke(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    if (!context.hasPermission(_browserPermission)) {
      return _permissionDenied();
    }
    return manager.waitFor(context, params);
  }
}

final class BrowserPageClickHandler
    implements PluginActionHandler, PluginActionTimeoutAware {
  BrowserPageClickHandler({BrowserAutomationManager? manager})
    : manager = manager ?? BrowserAutomationManager.instance;

  final BrowserAutomationManager manager;

  @override
  String get id => 'browser.page.click';

  @override
  Duration get timeout => const Duration(seconds: 70);

  @override
  Future<PluginActionResult> invoke(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    if (!context.hasPermission(_browserPermission)) {
      return _permissionDenied();
    }
    return manager.click(context, params);
  }
}

final class BrowserPageFillHandler implements PluginActionHandler {
  BrowserPageFillHandler({BrowserAutomationManager? manager})
    : manager = manager ?? BrowserAutomationManager.instance;

  final BrowserAutomationManager manager;

  @override
  String get id => 'browser.page.fill';

  @override
  Future<PluginActionResult> invoke(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    if (!context.hasPermission(_browserPermission)) {
      return _permissionDenied();
    }
    return manager.fill(context, params);
  }
}

final class BrowserPageContentHandler implements PluginActionHandler {
  BrowserPageContentHandler({BrowserAutomationManager? manager})
    : manager = manager ?? BrowserAutomationManager.instance;

  final BrowserAutomationManager manager;

  @override
  String get id => 'browser.page.content';

  @override
  Future<PluginActionResult> invoke(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    if (!context.hasPermission(_browserPermission)) {
      return _permissionDenied();
    }
    return manager.content(context, params);
  }
}

final class BrowserPageScreenshotHandler
    implements PluginActionHandler, PluginActionTimeoutAware {
  BrowserPageScreenshotHandler({BrowserAutomationManager? manager})
    : manager = manager ?? BrowserAutomationManager.instance;

  final BrowserAutomationManager manager;

  @override
  String get id => 'browser.page.screenshot';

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
    return manager.screenshot(context, params);
  }
}

final class BrowserPageCookiesHandler implements PluginActionHandler {
  BrowserPageCookiesHandler({BrowserAutomationManager? manager})
    : manager = manager ?? BrowserAutomationManager.instance;

  final BrowserAutomationManager manager;

  @override
  String get id => 'browser.page.cookies';

  @override
  Future<PluginActionResult> invoke(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    if (!context.hasPermission(_browserPermission)) {
      return _permissionDenied();
    }
    return manager.cookies(context, params);
  }
}

final class BrowserPageNetworkHandler implements PluginActionHandler {
  BrowserPageNetworkHandler({BrowserAutomationManager? manager})
    : manager = manager ?? BrowserAutomationManager.instance;

  final BrowserAutomationManager manager;

  @override
  String get id => 'browser.page.network';

  @override
  Future<PluginActionResult> invoke(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    if (!context.hasPermission(_browserPermission)) {
      return _permissionDenied();
    }
    return manager.network(context, params);
  }
}
