import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:lgroup_plugin_engine/lgroup_plugin_engine.dart'
    show PluginEventBus;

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

/// CEF 宿主推送给 Dart 的浏览器事件。
sealed class CefBrowserEvent {
  const CefBrowserEvent({required this.pluginId});

  final String pluginId;
}

/// 页面地址、标题、加载状态或前进后退能力变化。
final class CefBrowserStateEvent extends CefBrowserEvent {
  const CefBrowserStateEvent({required super.pluginId, required this.state});

  final BrowserSessionState state;
}

/// 主框架加载失败。
final class CefBrowserErrorEvent extends CefBrowserEvent {
  const CefBrowserErrorEvent({
    required super.pluginId,
    required this.url,
    required this.errorCode,
    required this.errorText,
  });

  final String url;
  final int errorCode;
  final String errorText;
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

/// 无头（windowless/OSR）浏览器会话的桥接扩展。
///
/// 会话仍复用 [CefBrowserBridge] 的按 key 调用方法（[sessionId] 即 session key），
/// 仅打开方式与视口控制额外走这里；可用实现为 [ProcessCefBrowserBridge]。
abstract interface class CefHeadlessBrowserBridge implements CefBrowserBridge {
  Future<void> openHeadless({
    required String sessionId,
    required Uri url,
    required String title,
    required String profileDirectory,
    required int viewportWidth,
    required int viewportHeight,
    String? userAgent,
    required List<BrowserCookie> initialCookies,
  });

  Future<void> setViewport(String sessionId, int width, int height);
}

/// 可选实现的会话事件来源：原生宿主报告窗口关闭与页面状态变化。
abstract interface class CefSessionEventSource {
  set onSessionClosed(void Function(String pluginId)? listener);

  /// 页面状态与加载错误事件流。
  Stream<CefBrowserEvent> get browserEvents;
}

/// CEF 宿主进程的可执行文件解析。
///
/// 优先级：显式环境变量 `LGROUP_CEF_HOST` → 组件目录 `Release/`（与 libcef.dll 同目录，
/// 保证 CEF 子进程按 exe 目录加载运行时）→ 组件根目录 → 当前应用可执行文件同目录。
String? resolveCefHostExecutable(String componentRoot) {
  final override = Platform.environment['LGROUP_CEF_HOST'];
  if (override != null &&
      override.trim().isNotEmpty &&
      File(override.trim()).existsSync()) {
    return override.trim();
  }
  final name = Platform.isWindows ? 'lgroup_cef_host.exe' : 'lgroup_cef_host';
  final sep = Platform.pathSeparator;
  final candidates = <String>[
    [componentRoot, 'Release', name].join(sep),
    [componentRoot, name].join(sep),
  ];
  final exeDir = File(Platform.resolvedExecutable).parent.path;
  candidates.add([exeDir, name].join(sep));
  for (final candidate in candidates) {
    if (File(candidate).existsSync()) {
      return candidate;
    }
  }
  return null;
}

/// CEF 宿主进程的通信传输（默认实现为 stdio 行协议，测试可注入内存实现）。
abstract interface class CefHostTransport {
  bool get isStarted;

  Future<void> start({
    required String executable,
    required List<String> arguments,
  });

  Future<Object?> send(String method, Map<String, Object?> params);

  Stream<String> get sessionClosed;

  Stream<CefBrowserEvent> get browserEvents;

  Future<void> dispose();
}

/// stdio 行协议：一行一条 JSON-RPC 请求/响应，宿主另会推送 `sessionClosed` 事件。
final class StdioCefHostTransport implements CefHostTransport {
  Process? _process;
  int _nextId = 1;
  final Map<int, Completer<Object?>> _pending = <int, Completer<Object?>>{};
  final StreamController<String> _sessionClosed =
      StreamController<String>.broadcast();
  final StreamController<CefBrowserEvent> _browserEvents =
      StreamController<CefBrowserEvent>.broadcast();

  @override
  bool get isStarted => _process != null;

  @override
  Stream<String> get sessionClosed => _sessionClosed.stream;

  @override
  Stream<CefBrowserEvent> get browserEvents => _browserEvents.stream;

  @override
  Future<void> start({
    required String executable,
    required List<String> arguments,
  }) async {
    if (_process != null) {
      return;
    }
    final process = await Process.start(
      executable,
      arguments,
      workingDirectory: File(executable).parent.path,
    );
    _process = process;
    process.stderr
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen((_) {}, onError: (_) {});
    process.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen(_handleLine, onError: (_) {});
    unawaited(process.exitCode.then(_handleExit));
  }

  void _handleLine(String line) {
    if (line.trim().isEmpty) {
      return;
    }
    final Object? decoded;
    try {
      decoded = jsonDecode(line);
    } catch (_) {
      return;
    }
    if (decoded is! Map) {
      return;
    }
    final event = decoded['event'];
    if (event is String) {
      final params = decoded['params'];
      if (params is! Map) {
        return;
      }
      final pluginId = params['pluginId'];
      if (pluginId is! String || pluginId.isEmpty) {
        return;
      }
      if (event == 'sessionClosed') {
        _sessionClosed.add(pluginId);
      } else if (event == 'browserState') {
        _browserEvents.add(
          CefBrowserStateEvent(
            pluginId: pluginId,
            state: BrowserSessionState(
              opened: true,
              url: '${params['url'] ?? ''}',
              title: '${params['title'] ?? ''}',
              isLoading: params['isLoading'] == true,
              canGoBack: params['canGoBack'] == true,
              canGoForward: params['canGoForward'] == true,
            ),
          ),
        );
      } else if (event == 'browserError') {
        _browserEvents.add(
          CefBrowserErrorEvent(
            pluginId: pluginId,
            url: '${params['url'] ?? ''}',
            errorCode: _asInt(params['errorCode']) ?? 0,
            errorText: '${params['errorText'] ?? ''}',
          ),
        );
      }
      return;
    }
    final id = _asInt(decoded['id']);
    if (id == null) {
      return;
    }
    final completer = _pending.remove(id);
    if (completer == null) {
      return;
    }
    final error = decoded['error'];
    if (error is Map) {
      final message = '${error['message'] ?? 'CEF 宿主调用失败'}';
      completer.completeError(StateError(message));
      return;
    }
    completer.complete(decoded['result']);
  }

  void _handleExit(int code, [Object? _]) {
    _process = null;
    final pending = Map<int, Completer<Object?>>.from(_pending);
    _pending.clear();
    for (final completer in pending.values) {
      if (!completer.isCompleted) {
        completer.completeError(StateError('CEF 宿主进程已退出（$code）'));
      }
    }
  }

  @override
  Future<Object?> send(String method, Map<String, Object?> params) {
    final process = _process;
    if (process == null) {
      return Future<Object?>.error(StateError('CEF 宿主进程尚未启动'));
    }
    final id = _nextId++;
    final completer = Completer<Object?>();
    _pending[id] = completer;
    process.stdin.writeln(
      jsonEncode(<String, Object?>{
        'id': id,
        'method': method,
        'params': params,
      }),
    );
    return completer.future.timeout(
      const Duration(seconds: 60),
      onTimeout: () {
        _pending.remove(id);
        throw StateError('CEF 宿主调用超时：$method');
      },
    );
  }

  @override
  Future<void> dispose() async {
    final process = _process;
    _process = null;
    if (process != null) {
      try {
        await process.stdin.close();
      } catch (_) {}
      try {
        await process.exitCode.timeout(const Duration(seconds: 5));
      } on Object {
        process.kill();
      }
    }
    final pending = Map<int, Completer<Object?>>.from(_pending);
    _pending.clear();
    for (final completer in pending.values) {
      if (!completer.isCompleted) {
        completer.completeError(StateError('CEF 宿主进程已关闭'));
      }
    }
    _handleExit(-1);
  }
}

/// 通过可执行宿主进程（`lgroup_cef_host`）驱动 CEF 内核的桥接实现。
///
/// 宿主进程惰性启动：首次 `probe` 或操作时按组件根目录解析宿主 exe 并拉起，
/// 之后所有调用走 stdio JSON-RPC；宿主上报窗口关闭时触发 [onSessionClosed]。
final class ProcessCefBrowserBridge
    implements
        CefBrowserBridge,
        CefHeadlessBrowserBridge,
        CefSessionEventSource {
  ProcessCefBrowserBridge({
    CefHostTransport Function()? transportFactory,
    String? hostExecutablePath,
  }) : _transportFactory = transportFactory ?? (() => StdioCefHostTransport()),
       _explicitHostPath = hostExecutablePath {
    _transport = _transportFactory();
    _bindTransport();
  }

  final CefHostTransport Function() _transportFactory;
  final String? _explicitHostPath;
  late CefHostTransport _transport;
  String? _componentRoot;
  final StreamController<CefBrowserEvent> _browserEvents =
      StreamController<CefBrowserEvent>.broadcast();
  void Function(String pluginId)? _onSessionClosed;

  void _bindTransport() {
    _transport.sessionClosed.listen(_emitSessionClosed);
    _transport.browserEvents.listen(_browserEvents.add);
  }

  @override
  Stream<CefBrowserEvent> get browserEvents => _browserEvents.stream;

  @override
  set onSessionClosed(void Function(String pluginId)? listener) {
    _onSessionClosed = listener;
  }

  void _emitSessionClosed(String pluginId) {
    _onSessionClosed?.call(pluginId);
  }

  Future<void> _ensureStarted(String? componentRoot) async {
    if (_transport.isStarted) {
      return;
    }
    final root = componentRoot ?? _componentRoot;
    if (root == null || root.trim().isEmpty) {
      throw StateError('缺少 CEF 组件根目录，无法启动宿主进程');
    }
    _componentRoot = root;
    final executable = _explicitHostPath ?? resolveCefHostExecutable(root);
    if (executable == null) {
      throw StateError('未找到 CEF 宿主程序 lgroup_cef_host（需放在 CEF 组件 Release 目录）');
    }
    try {
      await _transport.start(
        executable: executable,
        arguments: <String>['--component-root=$root'],
      );
    } catch (error) {
      // 重新创建传输，避免残留半启动状态。
      _transport = _transportFactory();
      _bindTransport();
      rethrow;
    }
  }

  Future<Object?> _send(
    String pluginId,
    String method,
    Map<String, Object?> params,
  ) async {
    await _ensureStarted(null);
    return _transport.send(method, <String, Object?>{
      'pluginId': pluginId,
      ...params,
    });
  }

  @override
  Future<CefProbeResult> probe({required String componentRoot}) async {
    try {
      await _ensureStarted(componentRoot);
      final raw = await _transport.send('probe', <String, Object?>{
        'componentRoot': componentRoot,
      });
      if (raw is! Map) {
        return const CefProbeResult(
          available: false,
          message: 'CEF 宿主进程未返回探测结果',
        );
      }
      return CefProbeResult(
        available: raw['available'] == true,
        version: '${raw['version'] ?? ''}',
        message: '${raw['message'] ?? ''}',
      );
    } on Object catch (error) {
      return CefProbeResult(
        available: false,
        message: error is StateError ? error.message : 'CEF 宿主进程不可用：$error',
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
    await _send(pluginId, 'open', <String, Object?>{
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
  Future<void> openHeadless({
    required String sessionId,
    required Uri url,
    required String title,
    required String profileDirectory,
    required int viewportWidth,
    required int viewportHeight,
    String? userAgent,
    required List<BrowserCookie> initialCookies,
  }) async {
    await _send(sessionId, 'open', <String, Object?>{
      'sessionId': sessionId,
      'mode': 'headless',
      'url': url.toString(),
      'title': title,
      'profileDirectory': profileDirectory,
      'viewport': <String, Object?>{
        'width': viewportWidth,
        'height': viewportHeight,
      },
      if (userAgent != null && userAgent.isNotEmpty) 'userAgent': userAgent,
      'initialCookies': <Object?>[
        for (final cookie in initialCookies) cookie.toState(),
      ],
    });
  }

  @override
  Future<void> setViewport(String sessionId, int width, int height) async {
    await _send(sessionId, 'setViewport', <String, Object?>{
      'viewport': <String, Object?>{'width': width, 'height': height},
    });
  }

  @override
  Future<void> close(String pluginId) async {
    await _send(pluginId, 'close', const <String, Object?>{});
  }

  @override
  Future<Object?> evaluateScript(String pluginId, String source) {
    return _send(pluginId, 'evaluateScript', <String, Object?>{
      'source': source,
    });
  }

  @override
  Future<String?> currentUrl(String pluginId) async {
    final raw = await _send(pluginId, 'currentUrl', const <String, Object?>{});
    return raw is String ? raw : null;
  }

  @override
  Future<void> navigate(String pluginId, Uri url) async {
    await _send(pluginId, 'navigate', <String, Object?>{'url': url.toString()});
  }

  @override
  Future<void> goBack(String pluginId) async {
    await _send(pluginId, 'goBack', const <String, Object?>{});
  }

  @override
  Future<void> goForward(String pluginId) async {
    await _send(pluginId, 'goForward', const <String, Object?>{});
  }

  @override
  Future<void> reload(String pluginId) async {
    await _send(pluginId, 'reload', const <String, Object?>{});
  }

  @override
  Future<String?> getUserAgent(String pluginId) async {
    final raw = await _send(
      pluginId,
      'getUserAgent',
      const <String, Object?>{},
    );
    return raw is String ? raw : null;
  }

  @override
  Future<void> setUserAgent(String pluginId, String userAgent) async {
    await _send(pluginId, 'setUserAgent', <String, Object?>{
      'userAgent': userAgent,
    });
  }

  @override
  Future<List<BrowserCookie>> getCookies(String pluginId, Uri url) async {
    final raw = await _send(pluginId, 'getCookies', <String, Object?>{
      'url': url.toString(),
    });
    return parseBrowserCookies(raw);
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
    final raw = await _send(pluginId, 'setCookie', <String, Object?>{
      'url': url.toString(),
      'name': name,
      'value': value,
      'path': path,
      if (domain != null && domain.isNotEmpty) 'domain': domain,
    });
    return raw == true;
  }

  @override
  Future<bool> deleteCookie(
    String pluginId, {
    required Uri url,
    required String name,
    String path = '/',
    String? domain,
  }) async {
    final raw = await _send(pluginId, 'deleteCookie', <String, Object?>{
      'url': url.toString(),
      'name': name,
      'path': path,
      if (domain != null && domain.isNotEmpty) 'domain': domain,
    });
    return raw == true;
  }

  @override
  Future<bool> clearCookies(String pluginId, Uri url) async {
    final raw = await _send(pluginId, 'clearCookies', <String, Object?>{
      'url': url.toString(),
    });
    return raw == true;
  }

  @override
  Future<BrowserScreenshot?> captureRect(
    String pluginId,
    BrowserRect rect,
  ) async {
    final raw = await _send(pluginId, 'captureRect', <String, Object?>{
      'rect': rect.toState(),
    });
    return decodeBrowserScreenshot(raw is String ? raw : null);
  }

  @override
  Future<BrowserScreenshot?> captureElement(
    String pluginId,
    String selector,
  ) async {
    final raw = await _send(pluginId, 'captureElement', <String, Object?>{
      'selector': selector,
    });
    return decodeBrowserScreenshot(raw is String ? raw : null);
  }

  @override
  Future<List<BrowserNetworkEntry>> networkEntries(String pluginId) async {
    final raw = await _send(
      pluginId,
      'networkEntries',
      const <String, Object?>{},
    );
    return parseBrowserNetworkEntries(raw);
  }

  @override
  Future<void> clearNetworkEntries(String pluginId) async {
    await _send(pluginId, 'clearNetworkEntries', const <String, Object?>{});
  }

  @override
  bool get networkCaptureSupported => Platform.isWindows;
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
    return parseBrowserCookies(raw);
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
    return parseBrowserNetworkEntries(raw);
  }

  @override
  Future<void> clearNetworkEntries(String pluginId) {
    return _channel.invokeMethod<void>('clearNetworkEntries', <String, Object?>{
      'pluginId': pluginId,
    });
  }

  @override
  bool get networkCaptureSupported => Platform.isWindows || Platform.isMacOS;

  BrowserScreenshot? _decodeScreenshot(String? base64Data) =>
      decodeBrowserScreenshot(base64Data);
}

List<BrowserCookie> parseBrowserCookies(Object? raw) {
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

List<BrowserNetworkEntry> parseBrowserNetworkEntries(Object? raw) {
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

BrowserScreenshot? decodeBrowserScreenshot(String? base64Data) {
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
  CefBrowserWindowLauncher({required this.bridge, PluginEventBus? events})
    : _events = events ?? PluginEventBus.instance {
    final Object source = bridge;
    if (source is CefSessionEventSource) {
      source.onSessionClosed = _handleSessionClosed;
      source.browserEvents.listen(_handleBrowserEvent);
    }
  }

  final CefBrowserBridge bridge;
  final PluginEventBus _events;
  final Map<String, _CefBrowserSession> _sessions =
      <String, _CefBrowserSession>{};

  void _handleSessionClosed(String pluginId) {
    final removed = _sessions.remove(pluginId);
    if (removed == null) {
      return;
    }
    removed.applyState(removed.state.copyWith(opened: false, isLoading: false));
    _publishClosed(pluginId);
  }

  void _handleBrowserEvent(CefBrowserEvent event) {
    if (event is CefBrowserStateEvent) {
      _sessions[event.pluginId]?.applyState(event.state);
      _events.publish(
        PluginEventBus.browserSessionSourceId,
        name: 'state',
        channel: event.pluginId,
        payload: <String, Object?>{
          'pluginId': event.pluginId,
          ...event.state.toEventPayload(),
        },
      );
      return;
    }
    if (event is CefBrowserErrorEvent) {
      _events.publish(
        PluginEventBus.browserSessionSourceId,
        name: 'error',
        channel: event.pluginId,
        payload: <String, Object?>{
          'pluginId': event.pluginId,
          'url': event.url,
          'errorCode': event.errorCode,
          'errorText': event.errorText,
        },
      );
    }
  }

  void _publishClosed(String pluginId) {
    _events.publish(
      PluginEventBus.browserSessionSourceId,
      name: 'closed',
      channel: pluginId,
      payload: <String, Object?>{'pluginId': pluginId, 'opened': false},
    );
  }

  @override
  Future<void> open(BrowserSessionSpec spec) async {
    final session = _CefBrowserSession(
      pluginId: spec.pluginId,
      bridge: bridge,
      initialState: BrowserSessionState(
        opened: true,
        url: spec.url.toString(),
        title: spec.title,
        isLoading: true,
      ),
    );
    _sessions[spec.pluginId] = session;
    try {
      await bridge.open(
        pluginId: spec.pluginId,
        url: spec.url,
        title: spec.title,
        profileDirectory: spec.profileDirectory,
        userAgent: spec.userAgent,
        initialCookies: spec.initialCookies,
      );
    } catch (_) {
      if (identical(_sessions[spec.pluginId], session)) {
        _sessions.remove(spec.pluginId);
      }
      rethrow;
    }
  }

  @override
  BrowserSessionHandle? sessionOf(String pluginId) => _sessions[pluginId];

  @override
  Future<bool> close(String pluginId) async {
    final session = _sessions[pluginId];
    if (session == null) {
      return false;
    }
    await bridge.close(pluginId);
    if (identical(_sessions[pluginId], session)) {
      _sessions.remove(pluginId);
    }
    session.applyState(session.state.copyWith(opened: false, isLoading: false));
    _publishClosed(pluginId);
    return true;
  }
}

final class _CefBrowserSession
    implements BrowserSessionHandle, BrowserSessionStateSource {
  _CefBrowserSession({
    required this.pluginId,
    required this.bridge,
    BrowserSessionState? initialState,
  }) : _state = initialState ?? const BrowserSessionState(opened: true);

  @override
  final String pluginId;

  final CefBrowserBridge bridge;
  BrowserSessionState _state;

  @override
  BrowserSessionState get state => _state;

  void applyState(BrowserSessionState next) {
    _state = next;
  }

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
