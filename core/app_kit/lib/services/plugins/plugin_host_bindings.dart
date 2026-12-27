import '../../core/app_logger.dart';
import '../desktop_notification_service.dart';
import 'plugin_script_runtime.dart';

/// 宿主给插件脚本注入的默认出口（网络 / 通知）。
///
/// 工具页、数据大盘卡片和千里眼观测点都通过 `pluginDispatcherForEntry`
/// 装配脚本运行时；以前只有工具页显式传入 fetcher / notifier，同一份
/// `main.js` 在卡片或观测点里调用 `plugin.network.*` / `plugin.notify` 会
/// 直接失败（宿主没有提供出口）。
///
/// 这里放一份进程级默认值：组合根启动时 [configure] 一次，
/// `pluginDispatcherForEntry` 在调用方没有显式注入时回落到它。显式注入优先，
/// 测试可以 [reset] 清除。
final class PluginHostBindings {
  PluginHostBindings._();
  static PluginHttpFetcher? httpFetcher;
  static PluginHttpPostFetcher? httpPostFetcher;
  static PluginNotifyHandler? notifier;
  static PluginVisionReader? visionReader;

  /// 统一注册默认出口；任意参数为 null 时保留当前值（便于只覆盖其一）。
  static void configure({
    PluginHttpFetcher? httpFetcher,
    PluginHttpPostFetcher? httpPostFetcher,
    PluginNotifyHandler? notifier,
    PluginVisionReader? visionReader,
  }) {
    if (httpFetcher != null) {
      PluginHostBindings.httpFetcher = httpFetcher;
    }
    if (httpPostFetcher != null) {
      PluginHostBindings.httpPostFetcher = httpPostFetcher;
    }
    if (notifier != null) {
      PluginHostBindings.notifier = notifier;
    }
    if (visionReader != null) {
      PluginHostBindings.visionReader = visionReader;
    }
  }

  /// 清除全部默认出口；只用于测试，避免用例之间互相污染。
  static void reset() {
    httpFetcher = null;
    httpPostFetcher = null;
    notifier = null;
    visionReader = null;
  }

  /// 解析一次装配所需的出口：显式注入优先，其次进程级默认值。
  static PluginScriptBindings resolve({
    PluginHttpFetcher? httpFetcher,
    PluginHttpPostFetcher? httpPostFetcher,
    PluginNotifyHandler? notifier,
    PluginVisionReader? visionReader,
  }) {
    return PluginScriptBindings(
      httpFetcher: httpFetcher ?? PluginHostBindings.httpFetcher,
      httpPostFetcher:
          httpPostFetcher ?? PluginHostBindings.httpPostFetcher,
      notifier: notifier ?? PluginHostBindings.notifier,
      visionReader: visionReader ?? PluginHostBindings.visionReader,
    );
  }
}

/// 一次脚本装配实际使用的出口集合。
final class PluginScriptBindings {
  const PluginScriptBindings({
    this.httpFetcher,
    this.httpPostFetcher,
    this.notifier,
    this.visionReader,
  });

  final PluginHttpFetcher? httpFetcher;
  final PluginHttpPostFetcher? httpPostFetcher;
  final PluginNotifyHandler? notifier;
  final PluginVisionReader? visionReader;
}

/// 宿主默认通知实现：先记日志，再走系统通知。
///
/// 通知失败只降级为日志，不影响脚本动作本身的返回值。工具页、卡片 tick、
/// 千里眼共用这一份，避免各写一遍后行为漂移。
Future<void> notifyPluginHost(
  String pluginId,
  String title,
  String body,
) async {
  AppLogger.instance.info('Plugin', '插件 $pluginId 通知：$title');
  try {
    await DesktopNotificationService.instance.notify(title, body);
  } catch (error, stackTrace) {
    AppLogger.instance.warn(
      'Plugin',
      '插件 $pluginId 通知发送失败',
      error: error,
      stackTrace: stackTrace,
    );
  }
}
