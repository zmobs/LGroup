import 'package:flutter/material.dart';

import '../core/design_tokens.dart';
import 'app_loading.dart';

/// 表单弹窗的统一外壳。
///
/// 统一标题区、内容宽度约束与底部动作顺序：附加动作（如「清除别名」）在左，
/// 取消在次，主行动按钮固定在右下；主按钮忙碌时自动禁用并显示统一转圈，
/// 避免每个表单弹窗各写一套按钮和忙碌反馈。
class AppFormDialog extends StatelessWidget {
  const AppFormDialog({
    super.key,
    required this.title,
    required this.child,
    required this.confirmLabel,
    required this.onConfirm,
    this.icon,
    this.width,
    this.cancelLabel = '取消',
    this.busy = false,
    this.confirmEnabled = true,
    this.leadingActions = const <Widget>[],
    this.secondaryActions = const <Widget>[],
  });

  final String title;
  final Widget child;
  final String confirmLabel;
  final VoidCallback? onConfirm;
  final IconData? icon;
  final double? width;
  final String cancelLabel;
  final bool busy;
  final bool confirmEnabled;
  final List<Widget> leadingActions;
  final List<Widget> secondaryActions;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final content = width == null
        ? child
        : SizedBox(width: width, child: child);
    return AlertDialog(
      title: icon == null
          ? Text(title)
          : Row(
              children: [
                Icon(icon, size: 20, color: scheme.primary),
                const AppGap.sm(),
                Expanded(child: Text(title)),
              ],
            ),
      content: content,
      actions: [
        ...leadingActions,
        TextButton(
          onPressed: busy ? null : () => Navigator.of(context).pop(),
          child: Text(cancelLabel),
        ),
        ...secondaryActions,
        FilledButton(
          onPressed: busy || !confirmEnabled ? null : onConfirm,
          child: busy
              ? Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    AppLoadingIndicator(
                      size: AppLoadingSize.xs,
                      strokeWidth: 2,
                      color: scheme.onPrimary,
                    ),
                    const AppGap.xs(),
                    Text(confirmLabel),
                  ],
                )
              : Text(confirmLabel),
        ),
      ],
    );
  }
}
