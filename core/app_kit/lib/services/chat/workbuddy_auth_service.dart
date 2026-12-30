import 'dart:async';

import 'package:lgroup_app_core/app_core.dart';
import 'package:url_launcher/url_launcher.dart';

export 'package:lgroup_app_core/app_core.dart'
    show
        WorkBuddyAuthRequest,
        WorkBuddyAuthResponse,
        WorkBuddyAuthResult,
        WorkBuddyLoginUrlHandler;

/// Flutter 宿主用的 WorkBuddy 授权入口：默认把登录链接交给系统浏览器打开。
///
/// 核心实现放在纯 Dart 的 `lgroup_app_core`，桌面主终端与无头 worker 共用同一份
/// 登录协议；这里只补 Flutter 侧的浏览器打开能力。
class WorkBuddyAuthService extends WorkBuddyAuthClient {
  WorkBuddyAuthService({
    super.request,
    Future<void> Function(Uri uri)? openBrowser,
    super.homeDirectory,
    super.pollInterval,
    super.timeout,
    super.renotifyInterval,
  }) : super(onLoginUrl: openBrowser ?? _defaultOpenBrowser);

  static Future<void> _defaultOpenBrowser(Uri uri) async {
    final launched = await launchUrl(uri, mode: LaunchMode.externalApplication);
    if (!launched) {
      throw StateError('系统未接受打开登录链接');
    }
  }
}
