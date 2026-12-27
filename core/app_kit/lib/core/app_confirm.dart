import 'package:flutter/material.dart';

import 'app_logger.dart';

/// 应用根导航器句柄。
///
/// 后台服务（远程机器人代理、定时任务等）没有 BuildContext，需要弹二次确认时
/// 从这里取根导航器的上下文；与 `appScaffoldMessengerKey` 一样由 `LGroupApp`
/// 挂到 MaterialApp 上。
final GlobalKey<NavigatorState> appNavigatorKey = GlobalKey<NavigatorState>();

/// 应用内二次确认的统一入口。
///
/// 破坏性动作（删除 / 覆盖 / 清空 / 停用）必须先问一次；确认框要写清影响范围
/// 与能不能恢复，确认键的动词就是动作本身（「删除」「移除」「清空」），
/// 不要用「确定」「好」这种不含动作信息的词。
///
/// [destructive] 表示动作会丢数据（删除记录、清空列表），确认键用错误色；
/// 可逆动作（停止进程、清屏）用默认按钮色。
///
/// 完整约定见 `doc/ui-conventions.md` §4.1。
Future<bool> showAppConfirm(
  BuildContext context, {
  required String title,
  required String message,
  required String actionLabel,
  String cancelLabel = '取消',
  bool destructive = false,
}) async {
  final scheme = Theme.of(context).colorScheme;
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (dialogContext) {
      return AlertDialog(
        title: Text(title),
        content: Text(message),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(cancelLabel),
          ),
          FilledButton(
            style: destructive
                ? FilledButton.styleFrom(
                    backgroundColor: scheme.error,
                    foregroundColor: scheme.onError,
                  )
                : null,
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(actionLabel),
          ),
        ],
      );
    },
  );
  return confirmed == true;
}

/// 未保存修改离开确认：统一标题、说明与确认键动词。
///
/// 页面/弹窗/编辑器在丢弃草稿前统一调用它，不要自己拼「确定要离开吗」这类文案。
/// 完整约定见 `doc/ui-conventions.md` §4.3.3。
Future<bool> confirmDiscardChanges(
  BuildContext context, {
  String title = '放弃未保存的修改？',
  String message = '当前修改还没有保存，离开后会丢失。',
  String actionLabel = '放弃修改',
}) {
  return showAppConfirm(
    context,
    title: title,
    message: message,
    actionLabel: actionLabel,
    destructive: true,
  );
}

/// 后台服务用的全局二次确认。
///
/// 界面还没建好（如启动阶段）时返回 false 并写日志，避免写操作在无人确认的
/// 情况下被执行。
Future<bool> showGlobalAppConfirm({
  required String title,
  required String message,
  required String actionLabel,
  bool destructive = false,
}) {
  final context = appNavigatorKey.currentContext;
  if (context == null || !context.mounted) {
    AppLogger.instance.warn(
      'Confirm',
      '全局确认框无法显示：界面尚未就绪，按拒绝处理',
      error: message,
    );
    return Future<bool>.value(false);
  }
  return showAppConfirm(
    context,
    title: title,
    message: message,
    actionLabel: actionLabel,
    destructive: destructive,
  );
}
