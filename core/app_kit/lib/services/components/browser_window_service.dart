import 'browser_runtime_service.dart';

/// 一次内置浏览器会话的参数。
final class BrowserSessionSpec {
  const BrowserSessionSpec({
    required this.pluginId,
    required this.url,
    required this.title,
    required this.profileDirectory,
    required this.runtime,
  });

  final String pluginId;
  final Uri url;
  final String title;

  /// 按插件隔离的 WebView 资料目录（Windows WebView2 的 userDataFolder）。
  final String profileDirectory;

  final BrowserRuntimeStatus runtime;
}

/// 内置浏览器窗口的界面实现。
///
/// 服务层只依赖该接口；具体窗口由界面层注册，避免 services 反向依赖 widgets。
abstract interface class BrowserWindowLauncher {
  Future<void> open(BrowserSessionSpec spec);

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
