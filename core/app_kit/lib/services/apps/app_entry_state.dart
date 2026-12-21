import 'package:dobuilder_app_core/app_core.dart';

/// 图标网格里一个应用的可展示状态。
///
/// 安装态判定顺序（唯一真源，页面与详情弹窗都用这里，不许各自再算一遍）：
/// 1. 便携包已安装 → 已安装；
/// 2. 当前主机有便携产物 → 未安装（可以下载安装）；
/// 3. 旧检测说已安装 → 已安装（系统安装的应用，如微信）；
/// 4. 旧检测说本机不兼容 → 本机不兼容；
/// 5. 其它 → 未安装（可能靠安装包归档或系统包渠道）。
enum AppEntryAvailability { installed, notInstalled, unsupported, unsubscribed }

class AppEntryState {
  const AppEntryState({
    required this.definition,
    required this.app,
    required this.subscribed,
    required this.portableInstalled,
    required this.portableSupported,
    this.legacyStatus,
  });

  /// 用定义 + 订阅关系 + 检测结果组装一条网格状态。
  factory AppEntryState.resolve({
    required AppDefinition definition,
    required bool subscribed,
    required bool portableInstalled,
    required bool portableSupported,
    AppInstallStatus? legacyStatus,
  }) {
    return AppEntryState(
      definition: definition,
      app: managedAppView(definition),
      subscribed: subscribed,
      portableInstalled: portableInstalled,
      portableSupported: portableSupported,
      legacyStatus: legacyStatus,
    );
  }

  final AppDefinition definition;

  /// 旧运行时视图：安装检测、包渠道与受控调用说明仍从这里取。
  final ManagedApp app;
  final bool subscribed;
  final bool portableInstalled;
  final bool portableSupported;
  final AppInstallStatus? legacyStatus;

  bool get installed => portableInstalled || (legacyStatus?.installed ?? false);

  /// 当前主机是否能运行这个应用（便携产物或非 unsupported 的旧检测）。
  bool get hostSupported {
    if (portableInstalled || portableSupported) {
      return true;
    }
    if (legacyStatus == null) {
      return true;
    }
    return !legacyStatus!.unsupported;
  }

  AppEntryAvailability get availability {
    if (!subscribed) {
      return AppEntryAvailability.unsubscribed;
    }
    if (installed) {
      return AppEntryAvailability.installed;
    }
    if (hostSupported) {
      return AppEntryAvailability.notInstalled;
    }
    return AppEntryAvailability.unsupported;
  }

  /// 图标是否需要灰显：只有「已订阅且已安装」是彩色。
  bool get dimmed => availability != AppEntryAvailability.installed;

  String get statusLabel => switch (availability) {
    AppEntryAvailability.installed => '已安装',
    AppEntryAvailability.notInstalled => '未安装',
    AppEntryAvailability.unsupported => '本机不兼容',
    AppEntryAvailability.unsubscribed => '未订阅',
  };
}
