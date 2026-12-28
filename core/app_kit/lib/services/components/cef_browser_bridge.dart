import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';

import 'browser_window_service.dart';

/// CEF 内核可用性探测结果。
final class CefProbeResult {
  const CefProbeResult({
    required this.available,
    this.version = '',
    this.message = '',
  });

  final bool available;
  final String version;
  final String message;
}

/// CEF 原生桥接的 Dart 侧接口。
///
/// 原生实现负责从可选组件目录加载 CEF、管理多进程 helper 与窗口渲染，
/// 并暴露与 [BrowserSessionHandle] 对齐的操作。
abstract interface class CefBrowserBridge {
  Future<CefProbeResult> probe({required String componentRoot});

  Future<void> open({
    required String pluginId,
    required Uri url,
    required String title,
    required String profileDirectory,
    String? userAgent,
    required List<BrowserCookie> initialCookies,
  });

  Future<void> close(String pluginId);

  Future<Object?> evaluateScript(String pluginId, String source);

  Future<String?> currentUrl(String pluginId);

  Future<void> navigate(String pluginId, Uri url);

  Future<void> goBack(String pluginId);

  Future<void> goForward(String pluginId);

  Future<void> reload(String pluginId);

  Future<String?> getUserAgent(String pluginId);

  Future<void> setUserAgent(String pluginId, String userAgent);

  Future<List<BrowserCookie>> getCookies(String pluginId, Uri url);

  Future<bool> setCookie(
    String pluginId, {
    required Uri url,
    required String name,
    required String value,
    String path,
    String? domain,
  });

  Future<bool> deleteCookie(
    String pluginId, {
    required Uri url,
    required String name,
    String path,
    String? domain,
  });

  Future<bool> clearCookies(String pluginId, Uri url);

  Future<BrowserScreenshot?> captureRect(String pluginId, BrowserRect rect);

  Future<BrowserScreenshot?> captureElement(String pluginId, String selector);

  Future<List<BrowserNetworkEntry>> networkEntries(String pluginId);

  Future<void> clearNetworkEntries(String pluginId);

  bool get networkCaptureSupported;
}

/// 通过平台通道调用原生 CEF 桥接的默认实现。
final class MethodChannelCefBrowserBridge implements CefBrowserBridge {
  MethodChannelCefBrowserBridge({MethodChannel? channel})
    : _channel = channel ?? const MethodChannel('lgroup/browser_cef');

  final MethodChannel _channel;

  @override
  Future<CefProbeResult> probe({required String componentRoot}) async {
    try {
      final raw = await _channel.invokeMethod<Object?>(
        'probe',
        <String, Object?>{'componentRoot': componentRoot},
      );
      if (raw is! Map) {
        return const CefProbeResult(
          available: false,
          message: 'CEF 原生桥接未返回探测结果',
        );
      }
      return CefProbeResult(
        available: raw['available'] == true,
        version: '${raw['version'] ?? ''}',
        message: '${raw['message'] ?? ''}',
      );
    } on MissingPluginException {
      return const CefProbeResult(
        available: false,
        message: '当前构建未包含 CEF 原生桥接',
      );
    } on PlatformException catch (error) {
      return CefProbeResult(
        available: false,
        message: error.message?.trim().isNotEmpty == true
            ? error.message!.trim()
            : 'CEF 原生桥接探测失败',
      );
    }
  }

  @override
  Future<void> open({
    required String pluginId,
    required Uri url,
    required String title,
    required String profileDirectory,
    String? userAgent,
    required List<BrowserCookie> initialCookies,
  }) async {
    await _channel.invokeMethod<void>('open', <String, Object?>{
      'pluginId': pluginId,
      'url': url.toString(),
      'title': title,
      'profileDirectory': profileDirectory,
      if (userAgent != null && userAgent.isNotEmpty) 'userAgent': userAgent,
      'initialCookies': <Object?>[
        for (final cookie in initialCookies) cookie.toState(),
      ],
    });
  }

  @override
  Future<void> close(String pluginId) {
    return _channel.invokeMethod<void>('close', <String, Object?>{
      'pluginId': pluginId,
    });
  }

  @override
  Future<Object?> evaluateScript(String pluginId, String source) {
    return _channel.invokeMethod<Object?>('evaluateScript', <String, Object?>{
      'pluginId': pluginId,
      'source': source,
    });
  }

  @override
  Future<String?> currentUrl(String pluginId) {
    return _channel.invokeMethod<String>('currentUrl', <String, Object?>{
      'pluginId': pluginId,
    });
  }

  @override
  Future<void> navigate(String pluginId, Uri url) {
    return _channel.invokeMethod<void>('navigate', <String, Object?>{
      'pluginId': pluginId,
      'url': url.toString(),
    });
  }

  @override
  Future<void> goBack(String pluginId) {
    return _channel.invokeMethod<void>('goBack', <String, Object?>{
      'pluginId': pluginId,
    });
  }

  @override
  Future<void> goForward(String pluginId) {
    return _channel.invokeMethod<void>('goForward', <String, Object?>{
      'pluginId': pluginId,
    });
  }

  @override
  Future<void> reload(String pluginId) {
    return _channel.invokeMethod<void>('reload', <String, Object?>{
      'pluginId': pluginId,
    });
  }

  @override
  Future<String?> getUserAgent(String pluginId) {
    return _channel.invokeMethod<String>('getUserAgent', <String, Object?>{
      'pluginId': pluginId,
    });
  }

  @override
  Future<void> setUserAgent(String pluginId, String userAgent) {
    return _channel.invokeMethod<void>('setUserAgent', <String, Object?>{
      'pluginId': pluginId,
      'userAgent': userAgent,
    });
  }

  @override
  Future<List<BrowserCookie>> getCookies(String pluginId, Uri url) async {
    final raw = await _channel.invokeMethod<Object?>(
      'getCookies',
      <String, Object?>{'pluginId': pluginId, 'url': url.toString()},
    );
    if (raw is! List) {
      return const <BrowserCookie>[];
    }
    final cookies = <BrowserCookie>[];
    for (final item in raw) {
      if (item is! Map) {
        continue;
      }
      final name = '${item['name'] ?? ''}';
      if (name.isEmpty) {
        continue;
      }
      final domain = item['domain'];
      final path = item['path'];
      cookies.add(
        BrowserCookie(
          name: name,
          value: '${item['value'] ?? ''}',
          domain: domain is String && domain.isNotEmpty ? domain : null,
          path: path is String && path.isNotEmpty ? path : null,
        ),
      );
    }
    return cookies;
  }

  @override
  Future<bool> setCookie(
    String pluginId, {
    required Uri url,
    required String name,
    required String value,
    String path = '/',
    String? domain,
  }) async {
    final result = await _channel.invokeMethod<bool>(
      'setCookie',
      <String, Object?>{
        'pluginId': pluginId,
        'url': url.toString(),
        'name': name,
        'value': value,
        'path': path,
        if (domain != null && domain.isNotEmpty) 'domain': domain,
      },
    );
    return result ?? false;
  }

  @override
  Future<bool> deleteCookie(
    String pluginId, {
    required Uri url,
    required String name,
    String path = '/',
    String? domain,
  }) async {
    final result = await _channel.invokeMethod<bool>(
      'deleteCookie',
      <String, Object?>{
        'pluginId': pluginId,
        'url': url.toString(),
        'name': name,
        'path': path,
        if (domain != null && domain.isNotEmpty) 'domain': domain,
      },
    );
    return result ?? false;
  }

  @override
  Future<bool> clearCookies(String pluginId, Uri url) async {
    final result = await _channel.invokeMethod<bool>(
      'clearCookies',
      <String, Object?>{'pluginId': pluginId, 'url': url.toString()},
    );
    return result ?? false;
  }

  @override
  Future<BrowserScreenshot?> captureRect(
    String pluginId,
    BrowserRect rect,
  ) async {
    final raw = await _channel.invokeMethod<String?>(
      'captureRect',
      <String, Object?>{'pluginId': pluginId, 'rect': rect.toState()},
    );
    return _decodeScreenshot(raw);
  }

  @override
  Future<BrowserScreenshot?> captureElement(
    String pluginId,
    String selector,
  ) async {
    final raw = await _channel.invokeMethod<String?>(
      'captureElement',
      <String, Object?>{'pluginId': pluginId, 'selector': selector},
    );
    return _decodeScreenshot(raw);
  }

  @override
  Future<List<BrowserNetworkEntry>> networkEntries(String pluginId) async {
    final raw = await _channel.invokeMethod<Object?>(
      'networkEntries',
      <String, Object?>{'pluginId': pluginId},
    );
    if (raw is! List) {
      return const <BrowserNetworkEntry>[];
    }
    final entries = <BrowserNetworkEntry>[];
    for (final item in raw) {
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
  }

  @override
  Future<void> clearNetworkEntries(String pluginId) {
    return _channel.invokeMethod<void>('clearNetworkEntries', <String, Object?>{
      'pluginId': pluginId,
    });
  }

  @override
  bool get networkCaptureSupported => Platform.isWindows || Platform.isMacOS;

  BrowserScreenshot? _decodeScreenshot(String? base64Data) {
    if (base64Data == null || base64Data.isEmpty) {
      return null;
    }
    try {
      return BrowserScreenshot(
        bytes: base64Decode(base64Data),
        mimeType: 'image/png',
      );
    } catch (_) {
      return null;
    }
  }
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

/// CEF 原生桥接的全局注册点，由桌面入口在启动时注入。
final class BrowserCefLaunch {
  const BrowserCefLaunch._();

  static CefBrowserBridge? bridge;
  static BrowserWindowLauncher? launcher;
}

/// 基于 CEF 原生桥接的窗口启动器：实现与系统 WebView 相同的 [BrowserWindowLauncher]。
final class CefBrowserWindowLauncher implements BrowserWindowLauncher {
  CefBrowserWindowLauncher({required this.bridge});

  final CefBrowserBridge bridge;
  final Map<String, _CefBrowserSession> _sessions =
      <String, _CefBrowserSession>{};

  @override
  Future<void> open(BrowserSessionSpec spec) async {
    await bridge.open(
      pluginId: spec.pluginId,
      url: spec.url,
      title: spec.title,
      profileDirectory: spec.profileDirectory,
      userAgent: spec.userAgent,
      initialCookies: spec.initialCookies,
    );
    _sessions[spec.pluginId] = _CefBrowserSession(
      pluginId: spec.pluginId,
      bridge: bridge,
    );
  }

  @override
  BrowserSessionHandle? sessionOf(String pluginId) => _sessions[pluginId];

  @override
  Future<bool> close(String pluginId) async {
    if (!_sessions.containsKey(pluginId)) {
      return false;
    }
    await bridge.close(pluginId);
    _sessions.remove(pluginId);
    return true;
  }
}

final class _CefBrowserSession implements BrowserSessionHandle {
  _CefBrowserSession({required this.pluginId, required this.bridge});

  @override
  final String pluginId;

  final CefBrowserBridge bridge;

  @override
  String get engine => 'CEF';

  @override
  Future<Object?> evaluateScript(String source) {
    return bridge.evaluateScript(pluginId, source);
  }

  @override
  Future<String?> currentUrl() => bridge.currentUrl(pluginId);

  @override
  Future<void> navigate(Uri url) => bridge.navigate(pluginId, url);

  @override
  Future<void> goBack() => bridge.goBack(pluginId);

  @override
  Future<void> goForward() => bridge.goForward(pluginId);

  @override
  Future<void> reload() => bridge.reload(pluginId);

  @override
  Future<String?> getUserAgent() => bridge.getUserAgent(pluginId);

  @override
  Future<void> setUserAgent(String userAgent) {
    return bridge.setUserAgent(pluginId, userAgent);
  }

  @override
  Future<List<BrowserCookie>> getCookies(Uri url) {
    return bridge.getCookies(pluginId, url);
  }

  @override
  Future<bool> setCookie({
    required Uri url,
    required String name,
    required String value,
    String path = '/',
    String? domain,
  }) {
    return bridge.setCookie(
      pluginId,
      url: url,
      name: name,
      value: value,
      path: path,
      domain: domain,
    );
  }

  @override
  Future<bool> deleteCookie({
    required Uri url,
    required String name,
    String path = '/',
    String? domain,
  }) {
    return bridge.deleteCookie(
      pluginId,
      url: url,
      name: name,
      path: path,
      domain: domain,
    );
  }

  @override
  Future<bool> clearCookies(Uri url) => bridge.clearCookies(pluginId, url);

  @override
  Future<BrowserScreenshot?> captureRect(BrowserRect rect) {
    return bridge.captureRect(pluginId, rect);
  }

  @override
  Future<BrowserScreenshot?> captureElement(String selector) {
    return bridge.captureElement(pluginId, selector);
  }

  @override
  bool get networkCaptureSupported => bridge.networkCaptureSupported;

  @override
  Future<List<BrowserNetworkEntry>> networkEntries() {
    return bridge.networkEntries(pluginId);
  }

  @override
  Future<void> clearNetworkEntries() {
    return bridge.clearNetworkEntries(pluginId);
  }
}
