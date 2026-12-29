import 'dart:typed_data';

import 'browser_runtime_service.dart';

/// 截图区域，使用 CSS 像素，坐标相对当前视口左上角。
final class BrowserRect {
  const BrowserRect({
    required this.x,
    required this.y,
    required this.width,
    required this.height,
  });

  final double x;
  final double y;
  final double width;
  final double height;

  Map<String, Object?> toState() {
    return <String, Object?>{'x': x, 'y': y, 'width': width, 'height': height};
  }
}

/// 浏览器中的一条 Cookie。
final class BrowserCookie {
  const BrowserCookie({
    required this.name,
    required this.value,
    this.domain,
    this.path,
  });

  final String name;
  final String value;
  final String? domain;
  final String? path;

  Map<String, Object?> toState() {
    return <String, Object?>{
      'name': name,
      'value': value,
      if (domain != null) 'domain': domain,
      if (path != null) 'path': path,
    };
  }
}

/// 浏览器捕获到的一条网络请求记录。
final class BrowserNetworkEntry {
  const BrowserNetworkEntry({
    required this.url,
    required this.method,
    required this.headers,
    required this.isForMainFrame,
    required this.isRedirect,
    required this.timestampMs,
    this.requestBody = '',
    this.statusCode = 0,
    this.responseBody = '',
    this.source = '',
  });

  final String url;
  final String method;
  final Map<String, String> headers;
  final bool isForMainFrame;
  final bool isRedirect;
  final int timestampMs;
  final String requestBody;
  final int statusCode;
  final String responseBody;

  /// 捕获来源：windowsRequest（原生请求回调）/ fetch / xhr。
  final String source;

  Map<String, Object?> toState() {
    return <String, Object?>{
      'url': url,
      'method': method,
      'headers': Map<String, Object?>.from(headers),
      'isForMainFrame': isForMainFrame,
      'isRedirect': isRedirect,
      'timestampMs': timestampMs,
      if (source.isNotEmpty) 'source': source,
      if (requestBody.isNotEmpty) 'requestBody': requestBody,
      if (statusCode > 0) 'statusCode': statusCode,
      if (responseBody.isNotEmpty) 'responseBody': responseBody,
    };
  }
}

/// 一次截图的结果。
final class BrowserScreenshot {
  const BrowserScreenshot({required this.bytes, required this.mimeType});

  final Uint8List bytes;
  final String mimeType;
}

/// 已打开的内置浏览器会话，供宿主动作做 API 级操作。
abstract interface class BrowserSessionHandle {
  String get pluginId;

  /// 当前会话使用的渲染引擎名。
  String get engine;

  Future<Object?> evaluateScript(String source);

  Future<String?> currentUrl();

  Future<void> navigate(Uri url);

  Future<void> goBack();

  Future<void> goForward();

  Future<void> reload();

  Future<String?> getUserAgent();

  Future<void> setUserAgent(String userAgent);

  Future<List<BrowserCookie>> getCookies(Uri url);

  Future<bool> setCookie({
    required Uri url,
    required String name,
    required String value,
    String path = '/',
    String? domain,
  });

  Future<bool> deleteCookie({
    required Uri url,
    required String name,
    String path = '/',
    String? domain,
  });

  /// 清理指定地址下的 Cookie。
  Future<bool> clearCookies(Uri url);

  /// 按视口坐标矩形截图。
  Future<BrowserScreenshot?> captureRect(BrowserRect rect);

  /// 按 CSS 选择器滚入视口并截取该元素。
  Future<BrowserScreenshot?> captureElement(String selector);

  /// 当前平台是否支持请求捕获（Windows / macOS）。
  bool get networkCaptureSupported;

  /// 已捕获的网络请求记录（按时间先后）。
  Future<List<BrowserNetworkEntry>> networkEntries();

  /// 清空已捕获的网络请求记录。
  Future<void> clearNetworkEntries();
}

/// 一次内置浏览器会话的参数。
final class BrowserSessionSpec {
  const BrowserSessionSpec({
    required this.pluginId,
    required this.url,
    required this.title,
    required this.profileDirectory,
    required this.runtime,
    this.userAgent,
    this.initialCookies = const <BrowserCookie>[],
  });

  final String pluginId;
  final Uri url;
  final String title;

  /// 打开窗口时使用的初始 User-Agent；为空时沿用引擎默认值。
  final String? userAgent;

  /// 首次加载前写入的 Cookie；domain 为空时由 [url] 推导。
  final List<BrowserCookie> initialCookies;

  /// 按插件隔离的 WebView 资料目录（Windows WebView2 的 userDataFolder）。
  final String profileDirectory;

  final BrowserRuntimeStatus runtime;
}

/// 浏览器会话的当前状态快照，供插件 API 查询与事件推送复用。
final class BrowserSessionState {
  const BrowserSessionState({
    this.opened = false,
    this.url = '',
    this.title = '',
    this.isLoading = false,
    this.canGoBack = false,
    this.canGoForward = false,
  });

  final bool opened;
  final String url;
  final String title;
  final bool isLoading;
  final bool canGoBack;
  final bool canGoForward;

  BrowserSessionState copyWith({
    bool? opened,
    String? url,
    String? title,
    bool? isLoading,
    bool? canGoBack,
    bool? canGoForward,
  }) {
    return BrowserSessionState(
      opened: opened ?? this.opened,
      url: url ?? this.url,
      title: title ?? this.title,
      isLoading: isLoading ?? this.isLoading,
      canGoBack: canGoBack ?? this.canGoBack,
      canGoForward: canGoForward ?? this.canGoForward,
    );
  }

  Map<String, Object?> toState() {
    return <String, Object?>{
      'opened': opened,
      'url': url,
      'title': title,
      'isLoading': isLoading,
      'canGoBack': canGoBack,
      'canGoForward': canGoForward,
    };
  }

  Map<String, Object?> toEventPayload() {
    return <String, Object?>{
      'opened': opened,
      'url': url,
      'title': title,
      'isLoading': isLoading,
      'canGoBack': canGoBack,
      'canGoForward': canGoForward,
    };
  }
}

/// 可选实现：会话能直接提供当前状态快照。
abstract interface class BrowserSessionStateSource {
  BrowserSessionState get state;
}

/// 内置浏览器窗口的界面实现。
///
/// 服务层只依赖该接口；具体窗口由界面层注册，避免 services 反向依赖 widgets。
abstract interface class BrowserWindowLauncher {
  Future<void> open(BrowserSessionSpec spec);

  /// 当前插件已打开的会话；没有窗口时返回 null。
  BrowserSessionHandle? sessionOf(String pluginId);

  /// 关闭指定插件的窗口；没有窗口时返回 false。
  Future<bool> close(String pluginId);
}

/// 浏览器窗口启动器的全局注册点，由桌面入口在启动时注入。
final class BrowserWindowLaunch {
  const BrowserWindowLaunch._();

  static BrowserWindowLauncher? launcher;
}

/// 调用 `browser.open` 时可供用户选择的一个浏览器提供者。
final class BrowserProviderOption {
  const BrowserProviderOption({
    required this.id,
    required this.name,
    required this.pluginId,
    required this.builtin,
  });

  /// 选择结果里返回的稳定 id。
  final String id;

  /// 选择界面展示的名称。
  final String name;

  /// 提供者插件 id；宿主内置提供者为空。
  final String pluginId;

  /// 是否为宿主内置浏览器（WebView2 / WKWebView）。
  final bool builtin;
}

/// 多个浏览器提供者时的选择界面。
abstract interface class BrowserProviderChooser {
  /// 返回选中的 [BrowserProviderOption.id]；取消返回 null。
  Future<String?> choose({
    required String callerPluginId,
    required List<BrowserProviderOption> providers,
  });
}

/// 浏览器提供者选择界面的全局注册点，由桌面入口在启动时注入。
final class BrowserProviderChoice {
  const BrowserProviderChoice._();

  static BrowserProviderChooser? chooser;
}
