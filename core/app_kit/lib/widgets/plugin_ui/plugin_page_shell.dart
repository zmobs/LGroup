import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/app_text_styles.dart';
import '../../core/design_tokens.dart';
import '../pane_chrome.dart';

/// 插件主界面的统一外壳：返回/关闭、标题、重载、busy/error 与滚动正文。
///
/// 头部动作固定由宿主提供（返回/关闭 + 重新加载），插件不在头部声明按钮；
/// `Esc` 等价于返回/关闭。声明式页与脚本页共用同一份外壳。
class PluginPageShell extends StatelessWidget {
  const PluginPageShell({
    super.key,
    required this.title,
    required this.child,
    this.subtitle,
    this.onBack,
    this.dismissIsClose = false,
    this.onReload,
    this.busy = false,
    this.error,
    this.onRetry,
    this.scrollKey,
  });

  final String title;
  final String? subtitle;
  final Widget child;

  /// 返回/关闭动作；为空时不显示头部左侧按钮。
  final VoidCallback? onBack;

  /// false：返回箭头（退出插件页回插件列表）；true：对话框关闭 `×`。
  final bool dismissIsClose;

  /// 重新加载动作；为空时不显示重载按钮。
  final VoidCallback? onReload;

  final bool busy;
  final String? error;
  final VoidCallback? onRetry;
  final PageStorageKey<String>? scrollKey;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final dismissLabel = dismissIsClose ? '关闭' : '返回';
    final dismissIcon = dismissIsClose
        ? Icons.close_rounded
        : Icons.arrow_back_rounded;
    final trimmedError = error?.trim() ?? '';
    final Widget body = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Padding(
          padding: const EdgeInsets.fromLTRB(
            AppSpacing.page,
            AppSpacing.xxl,
            AppSpacing.page,
            0,
          ),
          child: Row(
            children: <Widget>[
              if (onBack != null)
                IconButton(
                  tooltip: dismissLabel,
                  onPressed: onBack,
                  icon: Icon(dismissIcon),
                ),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppTextStyles.pluginPageTitle(scheme),
                    ),
                    if (subtitle != null && subtitle!.trim().isNotEmpty) ...[
                      const SizedBox(height: AppSpacing.xxs),
                      Text(
                        subtitle!.trim(),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: AppTextStyles.small(scheme),
                      ),
                    ],
                  ],
                ),
              ),
              if (onReload != null)
                IconButton(
                  tooltip: '重新加载',
                  onPressed: busy ? null : onReload,
                  icon: const Icon(Icons.refresh_rounded),
                ),
              const PaneHostActionButtons(),
            ],
          ),
        ),
        if (busy)
          const Padding(
            padding: EdgeInsets.only(top: AppSpacing.sm),
            child: LinearProgressIndicator(minHeight: 2),
          ),
        if (trimmedError.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(
              AppSpacing.page,
              AppSpacing.sm,
              AppSpacing.page,
              0,
            ),
            child: Container(
              padding: const EdgeInsets.all(AppSpacing.sm),
              decoration: BoxDecoration(
                color: scheme.errorContainer,
                borderRadius: BorderRadius.circular(AppRadii.sm),
              ),
              child: Row(
                children: <Widget>[
                  Icon(
                    Icons.error_outline_rounded,
                    size: 16,
                    color: scheme.onErrorContainer,
                  ),
                  const SizedBox(width: AppSpacing.xs),
                  Expanded(
                    child: Text(
                      trimmedError,
                      style: AppTextStyles.small(scheme)
                          .copyWith(color: scheme.onErrorContainer),
                    ),
                  ),
                  if (onRetry != null)
                    TextButton(
                      onPressed: busy ? null : onRetry,
                      child: const Text('重试'),
                    ),
                ],
              ),
            ),
          ),
        Expanded(
          child: SingleChildScrollView(
            key: scrollKey,
            padding: AppSpacing.pagePadding,
            child: child,
          ),
        ),
      ],
    );
    if (onBack == null) {
      return body;
    }
    // Esc 等价于返回/关闭：焦点在页面内任意控件（含输入框）时都能触发。
    return CallbackShortcuts(
      bindings: <ShortcutActivator, VoidCallback>{
        const SingleActivator(LogicalKeyboardKey.escape): onBack!,
      },
      child: Focus(autofocus: true, skipTraversal: true, child: body),
    );
  }
}
