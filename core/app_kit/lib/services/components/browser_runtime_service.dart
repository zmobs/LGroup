import 'dart:io';

import 'package:flutter_inappwebview/flutter_inappwebview.dart';

/// 内置浏览器的系统 WebView 运行时状态。
final class BrowserRuntimeStatus {
  const BrowserRuntimeStatus({
    required this.platform,
    required this.engine,
    required this.available,
    required this.version,
    required this.message,
  });

  /// 宿主平台 id：windows / macos / linux。
  final String platform;

  /// 渲染引擎名：WebView2 / WKWebView；不可用时为空。
  final String engine;

  final bool available;
  final String version;
  final String message;

  Map<String, Object?> toState() {
    return <String, Object?>{
      'supported': available,
      'platform': platform,
      'engine': engine,
      'version': version,
      'message': message,
    };
  }
}

/// 读取引擎版本的探测函数；返回值空串或 null 视为不可用。
typedef BrowserVersionProbe = Future<String?> Function();

/// 探测系统 WebView 运行时：Windows 用 WebView2，macOS 用 WKWebView。
final class BrowserRuntimeService {
  const BrowserRuntimeService({
    this.platform,
    this.windowsVersionProbe,
    this.macosVersionProbe,
  });

  /// 覆盖平台判定（测试用）；为空时按 [Platform] 判断。
  final String? platform;
  final BrowserVersionProbe? windowsVersionProbe;
  final BrowserVersionProbe? macosVersionProbe;

  String get _platform {
    final override = platform;
    if (override != null) {
      return override.trim().toLowerCase();
    }
    if (Platform.isWindows) {
      return 'windows';
    }
    if (Platform.isMacOS) {
      return 'macos';
    }
    if (Platform.isLinux) {
      return 'linux';
    }
    return Platform.operatingSystem.toLowerCase();
  }

  Future<BrowserRuntimeStatus> detect() async {
    final platformId = _platform;
    if (platformId == 'windows') {
      return _detectWebView2();
    }
    if (platformId == 'macos') {
      return _detectWKWebView();
    }
    return BrowserRuntimeStatus(
      platform: platformId,
      engine: '',
      available: false,
      version: '',
      message: platformId == 'linux'
          ? '当前平台暂未接入内置浏览器（需要系统 WebKitGTK）'
          : '当前平台暂不支持内置浏览器',
    );
  }

  Future<BrowserRuntimeStatus> _detectWebView2() async {
    String? version;
    var failure = '';
    try {
      version = await (windowsVersionProbe ?? _defaultWindowsProbe)();
    } catch (error) {
      failure = '$error';
    }
    final normalized = version?.trim() ?? '';
    if (normalized.isEmpty) {
      return BrowserRuntimeStatus(
        platform: 'windows',
        engine: '',
        available: false,
        version: '',
        message: failure.isEmpty
            ? '未检测到 WebView2 Runtime，请先安装 Microsoft Edge WebView2 Runtime'
            : '检测 WebView2 Runtime 失败：$failure',
      );
    }
    return BrowserRuntimeStatus(
      platform: 'windows',
      engine: 'WebView2',
      available: true,
      version: normalized,
      message: '系统 WebView2 可用',
    );
  }

  Future<BrowserRuntimeStatus> _detectWKWebView() async {
    String version = '';
    try {
      final raw = await (macosVersionProbe ?? _defaultMacosProbe)();
      version = raw?.trim() ?? '';
    } catch (_) {
      // WKWebView 是系统自带组件，读不到系统版本不影响可用性。
    }
    return BrowserRuntimeStatus(
      platform: 'macos',
      engine: 'WKWebView',
      available: true,
      version: version,
      message: '系统 WKWebView 可用',
    );
  }

  Future<String?> _defaultWindowsProbe() {
    return WebViewEnvironment.getAvailableVersion();
  }

  Future<String?> _defaultMacosProbe() async {
    try {
      final result = await Process.run('sw_vers', <String>['-productVersion']);
      if (result.exitCode != 0) {
        return null;
      }
      return result.stdout.toString().trim();
    } catch (_) {
      return null;
    }
  }
}
