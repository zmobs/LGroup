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
