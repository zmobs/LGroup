import 'package:flutter/material.dart';

import '../core/app_colors.dart';
import '../core/design_tokens.dart';
import 'app_loading.dart';

/// 顶部栏右侧第二组（状态组）的状态等级。
///
/// 不是简单的正确/错误二元：除正常/告警/异常外，还有「尚未就绪/未连接」
/// 这类中性状态，避免把未配置误报成错误。
enum TopBarStatus { ok, warn, error, unknown }

/// 顶部栏右侧第一组（计数组）的数据模型：模块入口 + 数量徽标。
class TopBarCountIndicator {
  const TopBarCountIndicator({
    required this.id,
    required this.icon,
    required this.label,
    this.count = 0,
    this.highlight = false,
    this.busy = false,
    this.tooltip,
    this.onClick,
  });

  /// 稳定标识，用于构造 `top-bar-<id>` 的 widget key。
  final String id;

  /// 模块图标；[busy] 为 true 时图标位置改为小号加载圈。
  final IconData icon;

  /// 短标签，例如「提醒」「任务中心」。
  final String label;

  /// 计数徽标（待确认提醒数 / 运行中任务数）；为 0 时不显示徽标。
  final int count;

  /// 是否用告警色强调图标与计数（有待确认提醒）。
  final bool highlight;

  /// 是否显示加载圈（有任务正在运行）。
  final bool busy;

  /// 悬停提示，说明当前状态与点击后的动作。
  final String? tooltip;

  /// 点击动作（切到对应页面）。为空时只读展示。
  final VoidCallback? onClick;
}

/// 顶部栏右侧第二组（状态组）的数据模型：只有状态等级，不进入模块页面。
class TopBarStatusIndicator {
  const TopBarStatusIndicator({
    required this.id,
    required this.label,
    required this.status,
    this.tooltip,
    this.onClick,
    this.busy = false,
  });

  /// 稳定标识，用于构造 `top-bar-<id>` 的 widget key。
  final String id;

  /// 短标签，例如「LLM」「保险箱」「云端」。
  final String label;

  /// 状态等级；文字保持中性色，只有圆点承载语义色。
  final TopBarStatus status;

  /// 悬停提示，说明当前状态与点击后的动作。
  final String? tooltip;

  /// 点击动作（例如跳到设置页、重新检查连接）。为空时灯为只读展示。
  final VoidCallback? onClick;

  /// 正在检查中（例如网络探测进行中），圆点位置显示小号加载圈。
  final bool busy;
}

/// 顶部栏右侧指示器的公共外壳：同一套尺寸、底色、圆角、点击与 Tooltip。
class _TopBarPill extends StatelessWidget {
  const _TopBarPill({
    super.key,
    required this.leading,
    required this.label,
    required this.tooltip,
    required this.onClick,
    this.trailing,
  });

  final Widget leading;
  final String label;
  final String? tooltip;
  final VoidCallback? onClick;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final enabled = onClick != null;
    final child = Container(
      height: 28,
      margin: const EdgeInsets.only(left: AppSpacing.xs),
      padding: const EdgeInsets.symmetric(horizontal: AppSpacing.sm),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest.withValues(alpha: 0.6),
        borderRadius: BorderRadius.circular(AppRadii.sm),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          leading,
          const SizedBox(width: AppSpacing.xs),
          Text(
            label,
            style: TextStyle(
              fontSize: AppTextSizes.small,
              color: enabled
                  ? scheme.onSurfaceVariant
                  : scheme.onSurfaceVariant.withValues(alpha: 0.7),
            ),
          ),
          if (trailing != null) ...[
            const SizedBox(width: AppSpacing.xs),
            trailing!,
          ],
        ],
      ),
    );
    final Widget result = enabled
        ? InkWell(
            onTap: onClick,
            borderRadius: BorderRadius.circular(AppRadii.sm),
            child: child,
          )
        : child;
    if (tooltip == null) {
      return result;
    }
    return Tooltip(
      message: tooltip!,
      waitDuration: const Duration(milliseconds: 300),
      child: result,
    );
  }
}

/// 顶部栏右侧「计数组」指示器：图标 + 标签 + 可选计数徽标。
///
/// 与 [StatusIndicator] 同一套外壳尺寸与底色，但用图标和计数表明它是可
/// 进入的功能模块（提醒、任务中心），而不是只反映健康度的状态灯。待确认 /
/// 运行中数量大于 0 时用告警色或加载圈强调，保证「有提醒 / 有任务在跑但
/// 看不见」不会发生。
class CountIndicator extends StatelessWidget {
  const CountIndicator({super.key, required this.indicator});

  final TopBarCountIndicator indicator;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final enabled = indicator.onClick != null;
    final accent = indicator.highlight
        ? AppColors.warning(scheme)
        : scheme.onSurfaceVariant;
    final badgeAccent = indicator.highlight
        ? AppColors.warning(scheme)
        : scheme.primary;
    return _TopBarPill(
      key: ValueKey('top-bar-${indicator.id}'),
      label: indicator.label,
      tooltip: indicator.tooltip,
      onClick: indicator.onClick,
      leading: SizedBox(
        width: 14,
        height: 14,
        child: indicator.busy
            ? Padding(
                padding: const EdgeInsets.all(1.5),
                child: AppLoadingIndicator(
                  size: AppLoadingSize.xs,
                  strokeWidth: 2,
                  color: scheme.primary,
                ),
              )
            : Center(
                child: Icon(
                  indicator.icon,
                  size: 14,
                  color: enabled ? accent : accent.withValues(alpha: 0.7),
                ),
              ),
      ),
      trailing: indicator.count > 0
          ? Container(
              constraints: const BoxConstraints(minWidth: 16),
              padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
              decoration: BoxDecoration(
                color: badgeAccent.withValues(alpha: 0.18),
                borderRadius: BorderRadius.circular(AppRadii.sm),
              ),
              child: Text(
                '${indicator.count}',
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: AppTextSizes.caption,
                  fontWeight: FontWeight.w700,
                  color: badgeAccent,
                ),
              ),
            )
          : null,
    );
  }
}

/// 顶部栏右侧「状态组」指示器：小圆点 + 短标签，点击可触发跳转或重新检查。
///
/// 遵循 [doc/ui-conventions.md §1]：状态色取自 [AppColors] 语义色，圆角取自
/// [AppRadii]，文字色取自 [ColorScheme]；标签保持中性，只有圆点承载状态色。
class StatusIndicator extends StatelessWidget {
  const StatusIndicator({super.key, required this.indicator});

  final TopBarStatusIndicator indicator;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final color = _statusColor(scheme, indicator.status);
    return _TopBarPill(
      key: ValueKey('top-bar-${indicator.id}'),
      label: indicator.label,
      tooltip: indicator.tooltip,
      onClick: indicator.onClick,
      leading: SizedBox(
        width: 12,
        height: 12,
        child: indicator.busy
            ? Padding(
                padding: const EdgeInsets.all(2),
                child: AppLoadingIndicator(
                  size: AppLoadingSize.xs,
                  strokeWidth: 2,
                  color: color,
                ),
              )
            : Center(
                child: Container(
                  width: 9,
                  height: 9,
                  decoration: BoxDecoration(
                    color: color,
                    shape: BoxShape.circle,
                  ),
                ),
              ),
      ),
    );
  }

  static Color _statusColor(ColorScheme scheme, TopBarStatus status) {
    return switch (status) {
      TopBarStatus.ok => AppColors.success(scheme),
      TopBarStatus.warn => AppColors.warning(scheme),
      TopBarStatus.error => AppColors.danger(scheme),
      TopBarStatus.unknown => scheme.outline,
    };
  }
}
