import 'dart:async';

import 'package:flutter/material.dart';

import 'app_logger.dart';

/// 全局 ScaffoldMessenger 句柄。
///
/// 提示条统一挂在应用最外层的 Scaffold 上，弹窗、覆盖层里的页面也能正常弹出，
/// 不会出现"对话框一关提示就没了"或提示落在被覆盖页面下面的情况。
final GlobalKey<ScaffoldMessengerState> appScaffoldMessengerKey =
    GlobalKey<ScaffoldMessengerState>();

/// 普通提示的默认停留时间。
const Duration kAppMessageDuration = Duration(seconds: 4);

/// 带操作按钮提示的默认停留时间。
const Duration kAppActionMessageDuration = Duration(seconds: 8);

/// 底部全局消息槽当前是否被普通 SnackBar 占用。
///
/// 底部只有这一个消息槽：操作结果提示（普通 SnackBar）优先级高于提醒提示。
/// 普通提示显示期间这个值为 true，提醒提示条据此让位排队，等提示关闭后再展示，
/// 两条消息不会同屏重叠。提示被新提示替换时占用标记保持为 true。
final ValueNotifier<bool> appSnackBarVisible = ValueNotifier<bool>(false);
int _snackBarSequence = 0;

void _showTrackedSnackBar(ScaffoldMessengerState messenger, SnackBar snackBar) {
  final token = ++_snackBarSequence;
  // 丢掉排队中的旧提示，只保留最新一条。
  messenger.clearSnackBars();
  final controller = messenger.showSnackBar(snackBar);
  appSnackBarVisible.value = true;
  unawaited(
    controller.closed.then((_) {
      if (token == _snackBarSequence) {
        appSnackBarVisible.value = false;
      }
    }),
  );
}

/// 应用内轻提示的统一入口。
///
/// 三条规则，所有提示都必须遵守：
///
/// 1. **显式 `persist: false`**。Flutter 3.47 起（`snack_bar.dart`），
///    `SnackBar` 带 `action` 时会默认 `persist = true`，
///    超时计时器触发后直接 return，提示条**永远不会自动消失**。
///    所以这里一律显式传 `persist: false`。
/// 2. **新提示替换旧提示**。`ScaffoldMessenger` 默认会把提示排队，
///    连点几次就会堆出一列提示，每条都要等满时长才轮到下一条。
///    这里先 `clearSnackBars()` 再显示，保证同一时刻只有最新一条。
/// 3. **不丢消息**。找不到 `ScaffoldMessenger` 时写日志，不静默吞掉。
extension AppFeedback on BuildContext {
  /// 普通状态提示，例如"已复制路径""已删除 3 条"。
  void showAppMessage(String message, {Duration? duration}) {
    _showAppSnackBar(
      context: this,
      message: message,
      duration: duration ?? kAppMessageDuration,
    );
  }

  /// 错误提示，用错误色与普通提示区分开。
  void showAppError(String message, {Duration? duration}) {
    _showAppSnackBar(
      context: this,
      message: message,
      duration: duration ?? kAppMessageDuration,
      isError: true,
    );
  }

  /// 带操作按钮的提示，例如"打包调试 已完成" + "查看日志"。
  ///
  /// 必须显式传 `persist: false`，否则带 `action` 的提示会永久驻留在屏幕上。
  /// 同时给出关闭按钮，让用户可以自己决定什么时候收起。
  void showAppActionMessage(
    String message, {
    required String actionLabel,
    required VoidCallback onAction,
    Duration? duration,
  }) {
    _showAppSnackBar(
      context: this,
      message: message,
      duration: duration ?? kAppActionMessageDuration,
      actionLabel: actionLabel,
      onAction: onAction,
    );
  }
}

/// 后台任务（没有 BuildContext）使用的全局提示。
///
/// 只依赖应用最外层的 ScaffoldMessenger；通知到达时界面还没建好就写日志，
/// 不静默丢掉。
bool showGlobalAppMessage(String message, {Duration? duration}) {
  final messenger = appScaffoldMessengerKey.currentState;
  if (messenger == null) {
    AppLogger.instance.warn(
      'Feedback',
      '全局提示无法显示：ScaffoldMessenger 尚未就绪',
      error: message,
    );
    return false;
  }
  _showTrackedSnackBar(
    messenger,
    SnackBar(
      content: Text(message),
      duration: duration ?? kAppMessageDuration,
      // 与 AppFeedback 的规则一致：带 action 时 Flutter 会默认 persist。
      persist: false,
    ),
  );
  return true;
}

void _showAppSnackBar({
  required BuildContext context,
  required String message,
  required Duration duration,
  bool isError = false,
  String? actionLabel,
  VoidCallback? onAction,
}) {
  if (!context.mounted) {
    return;
  }
  final messenger =
      ScaffoldMessenger.maybeOf(context) ??
      appScaffoldMessengerKey.currentState;
  if (messenger == null) {
    AppLogger.instance.warn(
      'Feedback',
      '提示无法显示：找不到 ScaffoldMessenger',
      error: message,
    );
    return;
  }
  final scheme = Theme.of(context).colorScheme;
  final hasAction = actionLabel != null && onAction != null;
  _showTrackedSnackBar(
    messenger,
    SnackBar(
      // SnackBar 本身没有 contentTextStyle，内容文字由 DefaultTextStyle 套出来，
      // 这里直接给文字指定颜色，避免错误提示和普通提示看起来一样。
      content: Text(
        message,
        style: isError ? TextStyle(color: scheme.onErrorContainer) : null,
      ),
      duration: duration,
      // 关键：带 action 时 Flutter 会把 persist 默认成 true，提示就再也不会自动消失。
      persist: false,
      backgroundColor: isError ? scheme.errorContainer : null,
      showCloseIcon: hasAction,
      closeIconColor: isError ? scheme.onErrorContainer : null,
      action: hasAction
          ? SnackBarAction(
              label: actionLabel,
              onPressed: onAction,
              textColor: isError ? scheme.onErrorContainer : null,
            )
          : null,
    ),
  );
}
