import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';

import '../../core/app_confirm.dart';
import '../../core/app_feedback.dart';
import '../../core/design_tokens.dart';
import '../app_loading.dart';
import '../../services/components/browser_url_policy.dart';
import '../../services/components/browser_window_service.dart';

/// 页面内网络钩子：拦截 fetch / XHR 即可拿到请求体、状态码与响应体。
/// 只用于插件显式调用 `browser.network` 时的抓包展示，不改变请求本身。
const String _networkCaptureScript = r'''
(function() {
  if (window.__lgroupNetworkHooked) return;
  window.__lgroupNetworkHooked = true;
  var max = 200;
  var list = window.__lgroupNetworkLog = window.__lgroupNetworkLog || [];
  function trim(v, n) {
    try {
      if (v == null) return '';
      var s = typeof v === 'string' ? v : JSON.stringify(v);
      if (s == null) return '';
      return s.length > n ? s.slice(0, n) : s;
    } catch (_) { return ''; }
  }
  function push(entry) {
    try {
      entry.timestampMs = Date.now();
      list.push(entry);
      if (list.length > max) list.shift();
    } catch (_) {}
  }
  var origFetch = window.fetch;
  if (typeof origFetch === 'function') {
    window.fetch = function(input, init) {
      var req = (typeof Request !== 'undefined' && input instanceof Request) ? input : null;
      var url = req ? req.url : String(input && input.url ? input.url : input);
      var method = ((init && init.method) || (req && req.method) || 'GET').toUpperCase();
      var headers = {};
      try {
        var h = (init && init.headers) || (req && req.headers);
        if (h) {
          if (typeof h.forEach === 'function') h.forEach(function(v, k) { headers[k] = String(v); });
          else Object.keys(h).forEach(function(k) { headers[k] = String(h[k]); });
        }
      } catch (_) {}
      var entry = {
        source: 'fetch',
        url: url,
        method: method,
        headers: headers,
        requestBody: init && init.body ? trim(init.body, 4096) : '',
        statusCode: 0,
        responseBody: '',
        isForMainFrame: false,
        isRedirect: false
      };
      push(entry);
      var p = origFetch.apply(this, arguments);
      p.then(function(res) {
        try { entry.statusCode = res.status; } catch (_) {}
        try {
          res.clone().text().then(function(t) {
            entry.responseBody = trim(t, 65536);
          }).catch(function() {});
        } catch (_) {}
      }).catch(function() {});
      return p;
    };
  }
  var XHR = window.XMLHttpRequest;
  if (XHR && XHR.prototype) {
    var open = XHR.prototype.open;
    var send = XHR.prototype.send;
    var setHeader = XHR.prototype.setRequestHeader;
    XHR.prototype.open = function(method, url) {
      this.__lgroupReq = {
        method: String(method || 'GET').toUpperCase(),
        url: String(url || ''),
        headers: {}
      };
      return open.apply(this, arguments);
    };
    XHR.prototype.setRequestHeader = function(name, value) {
      try {
        if (this.__lgroupReq) this.__lgroupReq.headers[String(name)] = String(value);
      } catch (_) {}
      return setHeader.apply(this, arguments);
    };
    XHR.prototype.send = function(body) {
      var req = this.__lgroupReq || { method: 'GET', url: '', headers: {} };
      var entry = {
        source: 'xhr',
        url: req.url,
        method: req.method,
        headers: req.headers,
        requestBody: body ? trim(body, 4096) : '',
        statusCode: 0,
        responseBody: '',
        isForMainFrame: false,
        isRedirect: false
      };
      push(entry);
      try {
        this.addEventListener('load', function() {
          try { entry.statusCode = this.status; } catch (_) {}
          try {
            if (!this.responseType || this.responseType === 'text') {
              entry.responseBody = trim(this.responseText, 65536);
            } else if (this.responseType === 'json') {
              entry.responseBody = trim(this.response, 65536);
            }
          } catch (_) {}
        });
      } catch (_) {}
      return send.apply(this, arguments);
    };
  }
})();
''';

/// 内置浏览器窗口的默认启动器：用根导航器压入一个全屏浏览器页面。
final class InAppBrowserWindowLauncher implements BrowserWindowLauncher {
  InAppBrowserWindowLauncher();

  final Map<String, _OpenBrowserWindow> _windows =
      <String, _OpenBrowserWindow>{};
  final Map<String, _InAppBrowserSession> _sessions =
      <String, _InAppBrowserSession>{};

  @override
  Future<void> open(BrowserSessionSpec spec) async {
    final navigator = appNavigatorKey.currentState;
    if (navigator == null) {
      throw StateError('界面尚未就绪，无法打开内置浏览器');
    }
    final previous = _windows.remove(spec.pluginId);
    previous?.close();
    final session = _InAppBrowserSession(spec: spec);
    final route = MaterialPageRoute<void>(
      settings: RouteSettings(name: 'browser/${spec.pluginId}'),
      builder: (context) => BrowserWindowPage(
        spec: spec,
        onControllerCreated: session.attach,
        onControllerDisposed: session.detach,
        onEnvironmentCreated: session.attachEnvironment,
        onRequestIntercepted: session.recordRequest,
      ),
    );
    final handle = _OpenBrowserWindow(
      pluginId: spec.pluginId,
      route: route,
      navigator: navigator,
    );
    _windows[spec.pluginId] = handle;
    _sessions[spec.pluginId] = session;
    unawaited(
      navigator.push(route).whenComplete(() {
        if (identical(_windows[spec.pluginId], handle)) {
          _windows.remove(spec.pluginId);
          _sessions.remove(spec.pluginId);
        }
      }),
    );
  }

  @override
  BrowserSessionHandle? sessionOf(String pluginId) {
    return _sessions[pluginId];
  }

  @override
  Future<bool> close(String pluginId) async {
    final handle = _windows.remove(pluginId);
    _sessions.remove(pluginId);
    if (handle == null) {
      return false;
    }
    handle.close();
    return true;
  }
}

final class _InAppBrowserSession implements BrowserSessionHandle {
  _InAppBrowserSession({required this.spec});

  static const int _maxNetworkEntries = 200;

  final BrowserSessionSpec spec;
  InAppWebViewController? _controller;
  WebViewEnvironment? _environment;
  final List<BrowserNetworkEntry> _networkEntries = <BrowserNetworkEntry>[];

  void attachEnvironment(WebViewEnvironment? environment) {
    _environment = environment;
  }

  CookieManager _cookieManager() {
    return CookieManager.instance(webViewEnvironment: _environment);
  }

  void recordRequest(WebResourceRequest request) {
    if (_networkEntries.length >= _maxNetworkEntries) {
      _networkEntries.removeAt(0);
    }
    final headers = <String, String>{};
    request.headers?.forEach((key, value) {
      headers[key] = value;
    });
    _networkEntries.add(
      BrowserNetworkEntry(
        url: request.url.toString(),
        method: (request.method ?? 'GET').toUpperCase(),
        headers: headers,
        isForMainFrame: request.isForMainFrame == true,
        isRedirect: request.isRedirect == true,
        timestampMs: DateTime.now().millisecondsSinceEpoch,
        source: 'windowsRequest',
      ),
    );
  }

  @override
  bool get networkCaptureSupported => Platform.isWindows || Platform.isMacOS;

  @override
  Future<List<BrowserNetworkEntry>> networkEntries() async {
    final scriptEntries = await _pollScriptNetworkEntries();
    final merged = <BrowserNetworkEntry>[..._networkEntries, ...scriptEntries]
      ..sort((a, b) => a.timestampMs.compareTo(b.timestampMs));
    return List<BrowserNetworkEntry>.unmodifiable(merged);
  }

  @override
  Future<void> clearNetworkEntries() async {
    _networkEntries.clear();
    try {
      await evaluateScript('window.__lgroupNetworkLog = [];');
    } catch (_) {
      // 页面尚未就绪时只需清空本地记录。
    }
  }

  Future<List<BrowserNetworkEntry>> _pollScriptNetworkEntries() async {
    if (_controller == null) {
      return const <BrowserNetworkEntry>[];
    }
    try {
      final raw = await evaluateScript(
        'JSON.stringify(window.__lgroupNetworkLog || [])',
      );
      Object? decoded = raw;
      if (raw is String) {
        decoded = jsonDecode(raw);
      }
      if (decoded is! List) {
        return const <BrowserNetworkEntry>[];
      }
      final entries = <BrowserNetworkEntry>[];
      for (final item in decoded) {
        if (item is! Map) {
          continue;
        }
        final headers = <String, String>{};
        final rawHeaders = item['headers'];
        if (rawHeaders is Map) {
          rawHeaders.forEach((key, value) {
            headers['$key'] = '$value';
          });
        }
        entries.add(
          BrowserNetworkEntry(
            url: '${item['url'] ?? ''}',
            method: '${item['method'] ?? 'GET'}'.toUpperCase(),
            headers: headers,
            isForMainFrame: item['isForMainFrame'] == true,
            isRedirect: item['isRedirect'] == true,
            timestampMs: _asInt(item['timestampMs']) ?? 0,
            requestBody: '${item['requestBody'] ?? ''}',
            statusCode: _asInt(item['statusCode']) ?? 0,
            responseBody: '${item['responseBody'] ?? ''}',
            source: '${item['source'] ?? ''}',
          ),
        );
      }
      return entries;
    } catch (_) {
      return const <BrowserNetworkEntry>[];
    }
  }

  @override
  String get pluginId => spec.pluginId;

  @override
  String get engine => spec.runtime.engine;

  void attach(InAppWebViewController controller) {
    _controller = controller;
  }

  void detach(InAppWebViewController controller) {
    if (identical(_controller, controller)) {
      _controller = null;
    }
  }

  InAppWebViewController _requireController() {
    final controller = _controller;
    if (controller == null) {
      throw StateError('浏览器页面尚未就绪');
    }
    return controller;
  }

  @override
  Future<Object?> evaluateScript(String source) async {
    return _requireController().evaluateJavascript(source: source);
  }

  @override
  Future<String?> currentUrl() async {
    final url = await _requireController().getUrl();
    return url?.toString();
  }

  @override
  Future<void> navigate(Uri url) async {
    await _requireController().loadUrl(
      urlRequest: URLRequest(url: WebUri(url.toString())),
    );
  }

  @override
  Future<void> goBack() => _requireController().goBack();

  @override
  Future<void> goForward() => _requireController().goForward();

  @override
  Future<void> reload() => _requireController().reload();

  @override
  Future<String?> getUserAgent() async {
    final settings = await _requireController().getSettings();
    final userAgent = settings?.userAgent;
    if (userAgent == null || userAgent.trim().isEmpty) {
      return null;
    }
    return userAgent;
  }

  @override
  Future<void> setUserAgent(String userAgent) async {
    final controller = _requireController();
    final current = await controller.getSettings();
    final map = current?.toMap() ?? <String, dynamic>{};
    map['userAgent'] = userAgent;
    final updated =
        InAppWebViewSettings.fromMap(map) ??
        InAppWebViewSettings(userAgent: userAgent);
    await controller.setSettings(settings: updated);
  }

  bool get _usesScriptCookies => spec.runtime.platform == 'macos';

  @override
  Future<List<BrowserCookie>> getCookies(Uri url) async {
    if (_usesScriptCookies) {
      final raw = await evaluateScript('document.cookie');
      final text = raw is String ? raw : '';
      final result = <BrowserCookie>[];
      for (final part in text.split(';')) {
        final item = part.trim();
        final index = item.indexOf('=');
        if (index <= 0) {
          continue;
        }
        result.add(
          BrowserCookie(
            name: item.substring(0, index).trim(),
            value: item.substring(index + 1).trim(),
          ),
        );
      }
      return result;
    }
    final cookies = await _cookieManager().getCookies(
      url: WebUri(url.toString()),
      webViewController: _requireController(),
    );
    return <BrowserCookie>[
      for (final cookie in cookies)
        BrowserCookie(
          name: cookie.name,
          value: '${cookie.value ?? ''}',
          domain: cookie.domain,
          path: cookie.path,
        ),
    ];
  }

  @override
  Future<bool> setCookie({
    required Uri url,
    required String name,
    required String value,
    String path = '/',
    String? domain,
  }) async {
    if (_usesScriptCookies) {
      final attrs = _cookieAttributes(path: path, domain: domain);
      await evaluateScript(
        'document.cookie = ${jsonEncode('$name=$value; $attrs')}; true',
      );
      return true;
    }
    return _cookieManager().setCookie(
      url: WebUri(url.toString()),
      name: name,
      value: value,
      path: path,
      domain: domain,
      webViewController: _requireController(),
    );
  }

  @override
  Future<bool> deleteCookie({
    required Uri url,
    required String name,
    String path = '/',
    String? domain,
  }) async {
    if (_usesScriptCookies) {
      final attrs = _cookieAttributes(path: path, domain: domain);
      await evaluateScript(
        'document.cookie = '
        '${jsonEncode('$name=; expires=Thu, 01 Jan 1970 00:00:00 GMT; $attrs')}; '
        'true',
      );
      return true;
    }
    return _cookieManager().deleteCookie(
      url: WebUri(url.toString()),
      name: name,
      path: path,
      domain: domain,
      webViewController: _requireController(),
    );
  }

  @override
  Future<bool> clearCookies(Uri url) async {
    if (_usesScriptCookies) {
      final raw = await evaluateScript('document.cookie');
      final text = raw is String ? raw : '';
      final names = <String>[];
      for (final part in text.split(';')) {
        final item = part.trim();
        final index = item.indexOf('=');
        if (index > 0) {
          names.add(item.substring(0, index).trim());
        }
      }
      if (names.isEmpty) {
        return true;
      }
      final script = StringBuffer();
      for (final name in names) {
        script.writeln(
          'try { document.cookie = '
          '${jsonEncode('$name=; expires=Thu, 01 Jan 1970 00:00:00 GMT; path=/')}; '
          '} catch (_) {}',
        );
      }
      await evaluateScript('${script.toString()}\ntrue');
      return true;
    }
    return _cookieManager().deleteCookies(
      url: WebUri(url.toString()),
      webViewController: _requireController(),
    );
  }

  @override
  Future<BrowserScreenshot?> captureRect(BrowserRect rect) async {
    var x = rect.x;
    var y = rect.y;
    if (Platform.isWindows) {
      final offset = await _scrollOffset();
      x += offset[0];
      y += offset[1];
    }
    return _screenshot(
      BrowserRect(x: x, y: y, width: rect.width, height: rect.height),
    );
  }

  @override
  Future<BrowserScreenshot?> captureElement(String selector) async {
    final raw = await evaluateScript('''
(() => {
  const el = document.querySelector(${jsonEncode(selector)});
  if (!el) return JSON.stringify({found: false});
  el.scrollIntoView({block: 'center', inline: 'center'});
  const r = el.getBoundingClientRect();
  return JSON.stringify({
    found: true,
    viewX: r.left,
    viewY: r.top,
    pageX: r.left + window.scrollX,
    pageY: r.top + window.scrollY,
    width: r.width,
    height: r.height,
    innerWidth: window.innerWidth,
    innerHeight: window.innerHeight,
  });
})()
''');
    final data = _asJsonMap(raw);
    if (data == null || data['found'] != true) {
      return null;
    }
    final width = _asDouble(data['width']);
    final height = _asDouble(data['height']);
    if (width == null || height == null || width <= 0 || height <= 0) {
      return null;
    }
    if (Platform.isWindows) {
      final pageX = _asDouble(data['pageX']);
      final pageY = _asDouble(data['pageY']);
      if (pageX == null || pageY == null) {
        return null;
      }
      return _screenshot(
        BrowserRect(x: pageX, y: pageY, width: width, height: height),
      );
    }
    final viewX = _asDouble(data['viewX']);
    final viewY = _asDouble(data['viewY']);
    if (viewX == null || viewY == null) {
      return null;
    }
    final viewportWidth = _asDouble(data['innerWidth']) ?? (viewX + width);
    final viewportHeight = _asDouble(data['innerHeight']) ?? (viewY + height);
    final left = viewX.clamp(0.0, viewportWidth).toDouble();
    final top = viewY.clamp(0.0, viewportHeight).toDouble();
    final right = (viewX + width).clamp(0.0, viewportWidth).toDouble();
    final bottom = (viewY + height).clamp(0.0, viewportHeight).toDouble();
    if (right <= left || bottom <= top) {
      return null;
    }
    return _screenshot(
      BrowserRect(x: left, y: top, width: right - left, height: bottom - top),
    );
  }

  Future<List<double>> _scrollOffset() async {
    try {
      final raw = await evaluateScript(
        'JSON.stringify({x: window.scrollX, y: window.scrollY})',
      );
      final data = _asJsonMap(raw);
      if (data == null) {
        return const <double>[0, 0];
      }
      return <double>[_asDouble(data['x']) ?? 0, _asDouble(data['y']) ?? 0];
    } catch (_) {
      return const <double>[0, 0];
    }
  }

  Future<BrowserScreenshot?> _screenshot(BrowserRect rect) async {
    final bytes = await _requireController().takeScreenshot(
      screenshotConfiguration: ScreenshotConfiguration(
        rect: InAppWebViewRect(
          x: rect.x,
          y: rect.y,
          width: rect.width,
          height: rect.height,
        ),
        compressFormat: CompressFormat.PNG,
      ),
    );
    if (bytes == null) {
      return null;
    }
    return BrowserScreenshot(bytes: bytes, mimeType: 'image/png');
  }
}

Map<String, Object?>? _asJsonMap(Object? raw) {
  Object? decoded = raw;
  if (raw is String) {
    try {
      decoded = jsonDecode(raw);
    } catch (_) {
      return null;
    }
  }
  if (decoded is! Map) {
    return null;
  }
  final result = <String, Object?>{};
  decoded.forEach((key, value) {
    result['$key'] = value;
  });
  return result;
}

double? _asDouble(Object? value) {
  if (value is num) {
    return value.toDouble();
  }
  if (value is String) {
    return double.tryParse(value);
  }
  return null;
}

String _cookieAttributes({required String path, String? domain}) {
  final normalizedPath = path.trim().isEmpty ? '/' : path.trim();
  final buffer = StringBuffer('path=$normalizedPath');
  if (domain != null && domain.trim().isNotEmpty) {
    buffer.write('; domain=${domain.trim()}');
  }
  return buffer.toString();
}

String _initialCookieScript(List<BrowserCookie> cookies) {
  final lines = <String>[];
  for (final cookie in cookies) {
    final attrs = _cookieAttributes(
      path: cookie.path ?? '/',
      domain: cookie.domain,
    );
    lines.add(
      'try { document.cookie = '
      '${jsonEncode('${cookie.name}=${cookie.value}; $attrs')}; } catch (_) {}',
    );
  }
  return '(function(){\n${lines.join('\n')}\n})();';
}

int? _asInt(Object? value) {
  if (value is int) {
    return value;
  }
  if (value is num) {
    return value.toInt();
  }
  if (value is String) {
    return int.tryParse(value);
  }
  return null;
}

final class _OpenBrowserWindow {
  _OpenBrowserWindow({
    required this.pluginId,
    required this.route,
    required this.navigator,
  });

  final String pluginId;
  final MaterialPageRoute<void> route;
  final NavigatorState navigator;

  void close() {
    if (route.isActive) {
      navigator.removeRoute(route);
    }
  }
}

/// 全屏内置浏览器页面：基于系统 WebView（Windows WebView2 / macOS WKWebView）。
class BrowserWindowPage extends StatefulWidget {
  const BrowserWindowPage({
    super.key,
    required this.spec,
    this.onControllerCreated,
    this.onControllerDisposed,
    this.onEnvironmentCreated,
    this.onRequestIntercepted,
  });

  final BrowserSessionSpec spec;
  final void Function(InAppWebViewController)? onControllerCreated;
  final void Function(InAppWebViewController)? onControllerDisposed;
  final void Function(WebViewEnvironment?)? onEnvironmentCreated;
  final void Function(WebResourceRequest)? onRequestIntercepted;

  @override
  State<BrowserWindowPage> createState() => _BrowserWindowPageState();
}

class _BrowserWindowPageState extends State<BrowserWindowPage> {
  final TextEditingController _addressController = TextEditingController();

  WebViewEnvironment? _environment;
  InAppWebViewController? _controller;
  String _title = '';
  String _currentUrl = '';
  bool _environmentReady = false;
  String? _environmentError;
  String? _pageError;
  bool _loading = false;
  bool _canGoBack = false;
  bool _canGoForward = false;

  @override
  void initState() {
    super.initState();
    _title = widget.spec.title;
    _currentUrl = widget.spec.url.toString();
    _addressController.text = _currentUrl;
    unawaited(_prepareEnvironment());
  }

  Future<void> _prepareEnvironment() async {
    final runtime = widget.spec.runtime;
    if (!runtime.available) {
      setState(() {
        _environmentError = runtime.message;
      });
      return;
    }
    if (runtime.platform != 'windows' ||
        widget.spec.profileDirectory.trim().isEmpty) {
      if (runtime.platform != 'macos') {
        await _applyInitialCookies(null);
      }
      if (!mounted) {
        return;
      }
      setState(() {
        _environmentReady = true;
      });
      return;
    }
    try {
      final environment = await WebViewEnvironment.create(
        settings: WebViewEnvironmentSettings(
          userDataFolder: widget.spec.profileDirectory,
        ),
      );
      if (!mounted) {
        unawaited(environment.dispose());
        return;
      }
      widget.onEnvironmentCreated?.call(environment);
      await _applyInitialCookies(environment);
      if (!mounted) {
        return;
      }
      setState(() {
        _environment = environment;
        _environmentReady = true;
      });
    } catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _environmentError = '初始化 WebView2 失败：$error';
      });
    }
  }

  Future<void> _applyInitialCookies(WebViewEnvironment? environment) async {
    final cookies = widget.spec.initialCookies;
    if (cookies.isEmpty) {
      return;
    }
    final manager = CookieManager.instance(webViewEnvironment: environment);
    final url = WebUri(widget.spec.url.toString());
    for (final cookie in cookies) {
      try {
        await manager.setCookie(
          url: url,
          name: cookie.name,
          value: cookie.value,
          domain: cookie.domain,
          path: cookie.path ?? '/',
        );
      } catch (_) {
        // 单条 Cookie 写入失败不阻塞页面打开。
      }
    }
  }

  @override
  void dispose() {
    _addressController.dispose();
    final controller = _controller;
    if (controller != null) {
      widget.onControllerDisposed?.call(controller);
    }
    final environment = _environment;
    if (environment != null) {
      unawaited(environment.dispose());
    }
    super.dispose();
  }

  bool get _isIncognito => widget.spec.runtime.platform == 'macos';

  void _loadAddress(String raw) {
    final uri = BrowserUrlPolicy.normalize(raw);
    if (uri == null) {
      context.showAppError('请输入合法的 http/https 地址');
      return;
    }
    final controller = _controller;
    if (controller == null) {
      return;
    }
    setState(() {
      _pageError = null;
    });
    unawaited(
      controller.loadUrl(urlRequest: URLRequest(url: WebUri(uri.toString()))),
    );
  }

  Future<NavigationActionPolicy?> _shouldOverrideUrlLoading(
    InAppWebViewController controller,
    NavigationAction action,
  ) async {
    if (!BrowserUrlPolicy.allowsNavigation(action.request.url)) {
      return NavigationActionPolicy.CANCEL;
    }
    return NavigationActionPolicy.ALLOW;
  }

  Future<bool?> _onCreateWindow(
    InAppWebViewController controller,
    CreateWindowAction action,
  ) async {
    return false;
  }

  Future<PermissionResponse?> _onPermissionRequest(
    InAppWebViewController controller,
    PermissionRequest request,
  ) async {
    return PermissionResponse(action: PermissionResponseAction.DENY);
  }

  void _syncAddress(String? url) {
    final text = url ?? _currentUrl;
    _currentUrl = text;
    if (_addressController.text != text) {
      _addressController.text = text;
    }
  }

  Future<void> _syncNavigation() async {
    final controller = _controller;
    if (controller == null) {
      return;
    }
    final canBack = await controller.canGoBack();
    final canForward = await controller.canGoForward();
    if (!mounted) {
      return;
    }
    setState(() {
      _canGoBack = canBack;
      _canGoForward = canForward;
    });
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      backgroundColor: scheme.surface,
      appBar: AppBar(
        titleSpacing: AppSpacing.sm,
        title: Text(
          _title.isEmpty ? widget.spec.url.host : _title,
          overflow: TextOverflow.ellipsis,
        ),
        actions: <Widget>[
          IconButton(
            tooltip: '关闭浏览器',
            onPressed: () => Navigator.of(context).maybePop(),
            icon: const Icon(Icons.close_rounded),
          ),
        ],
      ),
      body: Column(
        children: <Widget>[
          _buildToolbar(scheme),
          if (_loading) const AppLinearProgress(minHeight: 2),
          Expanded(child: _buildContent(scheme)),
        ],
      ),
    );
  }

  Widget _buildToolbar(ColorScheme scheme) {
    return Container(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.sm,
        AppSpacing.xs,
        AppSpacing.sm,
        AppSpacing.xs,
      ),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest,
        border: Border(
          bottom: BorderSide(color: scheme.outlineVariant, width: 1),
        ),
      ),
      child: Row(
        children: <Widget>[
          IconButton(
            tooltip: '后退',
            visualDensity: VisualDensity.compact,
            onPressed: _canGoBack
                ? () => unawaited(_controller?.goBack())
                : null,
            icon: const Icon(Icons.arrow_back_rounded, size: 18),
          ),
          IconButton(
            tooltip: '前进',
            visualDensity: VisualDensity.compact,
            onPressed: _canGoForward
                ? () => unawaited(_controller?.goForward())
                : null,
            icon: const Icon(Icons.arrow_forward_rounded, size: 18),
          ),
          IconButton(
            tooltip: '刷新',
            visualDensity: VisualDensity.compact,
            onPressed: _controller != null
                ? () => unawaited(_controller?.reload())
                : null,
            icon: const Icon(Icons.refresh_rounded, size: 18),
          ),
          const SizedBox(width: AppSpacing.xs),
          Expanded(
            child: TextField(
              controller: _addressController,
              textInputAction: TextInputAction.go,
              style: TextStyle(fontSize: AppTextSizes.small),
              decoration: InputDecoration(
                isDense: true,
                hintText: '输入 http/https 地址',
                filled: true,
                fillColor: scheme.surface,
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: AppSpacing.sm,
                  vertical: AppSpacing.xs,
                ),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(AppRadii.sm),
                  borderSide: BorderSide(color: scheme.outlineVariant),
                ),
              ),
              onSubmitted: _loadAddress,
            ),
          ),
          IconButton(
            tooltip: '前往',
            visualDensity: VisualDensity.compact,
            onPressed: () => _loadAddress(_addressController.text),
            icon: const Icon(Icons.arrow_circle_right_outlined, size: 18),
          ),
        ],
      ),
    );
  }

  Widget _buildContent(ColorScheme scheme) {
    final environmentError = _environmentError;
    if (environmentError != null) {
      return _buildErrorView(scheme, environmentError);
    }
    if (!_environmentReady) {
      return const Center(child: AppLoadingIndicator(size: AppLoadingSize.md));
    }
    final pageError = _pageError;
    if (pageError != null && pageError.trim().isNotEmpty) {
      return _buildErrorView(scheme, pageError);
    }
    return InAppWebView(
      webViewEnvironment: _environment,
      initialUserScripts: UnmodifiableListView<UserScript>(<UserScript>[
        UserScript(
          source: _networkCaptureScript,
          injectionTime: UserScriptInjectionTime.AT_DOCUMENT_START,
          forMainFrameOnly: false,
        ),
        if (widget.spec.runtime.platform == 'macos' &&
            widget.spec.initialCookies.isNotEmpty)
          UserScript(
            source: _initialCookieScript(widget.spec.initialCookies),
            injectionTime: UserScriptInjectionTime.AT_DOCUMENT_START,
            forMainFrameOnly: false,
          ),
      ]),
      initialUrlRequest: URLRequest(url: WebUri(widget.spec.url.toString())),
      initialSettings: InAppWebViewSettings(
        userAgent: widget.spec.userAgent,
        javaScriptEnabled: true,
        javaScriptCanOpenWindowsAutomatically: false,
        useShouldOverrideUrlLoading: true,
        useShouldInterceptRequest: true,
        allowFileAccess: false,
        allowContentAccess: false,
        allowFileAccessFromFileURLs: false,
        supportZoom: true,
        horizontalScrollBarEnabled: false,
        incognito: _isIncognito,
      ),
      shouldOverrideUrlLoading: _shouldOverrideUrlLoading,
      shouldInterceptRequest: (controller, request) async {
        widget.onRequestIntercepted?.call(request);
        return null;
      },
      onCreateWindow: _onCreateWindow,
      onPermissionRequest: _onPermissionRequest,
      onWebViewCreated: (controller) {
        _controller = controller;
        widget.onControllerCreated?.call(controller);
      },
      onTitleChanged: (controller, title) {
        final next = title?.trim() ?? '';
        if (next.isEmpty || next == _title || !mounted) {
          return;
        }
        setState(() {
          _title = next;
        });
      },
      onLoadStart: (controller, url) {
        if (!mounted) {
          return;
        }
        setState(() {
          _loading = true;
          _pageError = null;
          _syncAddress(url?.toString());
        });
      },
      onLoadStop: (controller, url) {
        if (!mounted) {
          return;
        }
        setState(() {
          _loading = false;
          _syncAddress(url?.toString());
        });
        unawaited(_syncNavigation());
      },
      onUpdateVisitedHistory: (controller, url, isReload) {
        if (!mounted) {
          return;
        }
        setState(() {
          _syncAddress(url?.toString());
        });
        unawaited(_syncNavigation());
      },
      onReceivedError: (controller, request, error) {
        if (request.isForMainFrame != true || !mounted) {
          return;
        }
        setState(() {
          _loading = false;
          _pageError = error.description;
        });
      },
    );
  }

  Widget _buildErrorView(ColorScheme scheme, String message) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(AppSpacing.xl),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Icon(Icons.warning_amber_rounded, size: 36, color: scheme.error),
            const SizedBox(height: AppSpacing.sm),
            Text(
              message,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: AppTextSizes.body,
                color: scheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: AppSpacing.md),
            FilledButton.tonal(
              onPressed: () {
                setState(() {
                  _pageError = null;
                });
                final controller = _controller;
                if (controller != null) {
                  unawaited(controller.reload());
                } else {
                  _loadAddress(_addressController.text);
                }
              },
              child: const Text('重试'),
            ),
          ],
        ),
      ),
    );
  }
}
