import 'package:flutter/material.dart';

import '../core/app_text_styles.dart';
import '../core/design_tokens.dart';
import 'app_loading.dart';
import 'empty_state.dart';

/// 异步区块的统一四态容器：加载中 / 失败可重试 / 空 / 有内容。
///
/// 约定见 `doc/ui-conventions.md` §4.3.2：
/// - [loading] 优先，首屏加载默认居中转圈，列表页可传 [loadingPlaceholder]
///   使用骨架屏；
/// - [error] 非空时显示 [AppErrorBanner] + 重试，不用空态冒充失败；
/// - [isEmpty] 时显示 [empty]（缺省是通用空态）；
/// - 其余情况渲染 [child]。
class AppAsyncView extends StatelessWidget {
  const AppAsyncView({
    super.key,
    required this.loading,
    required this.child,
    this.error,
    this.onRetry,
    this.isEmpty = false,
    this.empty,
    this.loadingPlaceholder,
    this.retryLabel = '重试',
  });

  final bool loading;
  final Widget child;
  final String? error;
  final VoidCallback? onRetry;
  final bool isEmpty;
  final Widget? empty;
  final Widget? loadingPlaceholder;
  final String retryLabel;

  @override
  Widget build(BuildContext context) {
    if (loading) {
      return loadingPlaceholder ??
          const Center(child: AppLoadingIndicator(size: AppLoadingSize.md));
    }
    final message = error?.trim() ?? '';
    if (message.isNotEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(AppSpacing.lg),
          child: AppErrorBanner(
            message: message,
            onRetry: onRetry,
            actionLabel: retryLabel,
          ),
        ),
      );
    }
    if (isEmpty) {
      return empty ??
          const EmptyState(
            icon: Icons.inbox_outlined,
            title: '暂无内容',
            message: '',
          );
    }
    return child;
  }
}

/// 行内错误条：统一错误底色、图标、文案样式与「重试」按钮。
///
/// 页面/面板的局部失败优先用它，整块内容不可用时配合 [AppAsyncView] 居中展示。
class AppErrorBanner extends StatelessWidget {
  const AppErrorBanner({
    super.key,
    required this.message,
    this.onRetry,
    this.actionLabel = '重试',
  });

  final String message;
  final VoidCallback? onRetry;
  final String actionLabel;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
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
          const AppGap.xs(),
          Expanded(
            child: Text(
              message,
              style: AppTextStyles.small(scheme)
                  .copyWith(color: scheme.onErrorContainer),
            ),
          ),
          if (onRetry != null) ...<Widget>[
            const AppGap.sm(),
            TextButton(onPressed: onRetry, child: Text(actionLabel)),
          ],
        ],
      ),
    );
  }
}
