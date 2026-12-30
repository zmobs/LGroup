import 'package:flutter/material.dart';

import '../widgets/app_loading.dart';
import 'app_colors.dart';
import 'design_tokens.dart';

/// 语义色解析函数：给定当前 [ColorScheme] 返回一个颜色。
typedef AppColorFn = Color Function(ColorScheme scheme);

/// 主界面顶部栏右侧的状态灯：一个小圆点 + 短标签，点击可触发跳转或重新检查。
///
/// 遵循 [doc/ui-conventions.md §1]：状态色取自 [AppColors] 语义色，圆角取自
/// [AppRadii]，文字色取自 [ColorScheme]；标签保持中性，只有圆点承载红/黄/绿，
/// 避免整排高饱和色块。
class StatusLight extends StatelessWidget {
  const StatusLight({
    super.key,
    required this.label,
    required this.dotColor,
    this.tooltip,
    this.onClick,
    this.busy = false,
  });

  /// 圆点状态色（红 / 黄 / 绿 / 灰）；文字保持中性色，只有圆点承载语义色。
  final AppColorFn dotColor;

  /// 短标签，例如「LLM」。状态含义写进 [tooltip]，不在标签里堆长句。
  final String label;

  /// 悬停提示，说明当前状态与点击后的动作。
  final String? tooltip;

  /// 点击动作（例如跳到设置页、重新检查连接）。为空时灯为只读展示。
  final VoidCallback? onClick;

  /// 正在检查中（例如网络探测进行中），圆点位置显示小号加载圈。
  final bool busy;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final color = dotColor(scheme);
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
          SizedBox(
            width: 12,
            height: 12,
            child: busy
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

/// 顶部栏右侧「内置功能」组里的模块入口：图标 + 标签 + 可选计数徽标。
///
/// 与 [StatusLight] 同一套尺寸与底色，但用图标而不是圆点，表明它是可进入的
/// 功能模块（提醒、任务中心），而不是只反映健康度的状态灯。待确认 / 运行中
/// 数量大于 0 时用告警色显示，保证「有提醒 / 有任务在跑但看不见」不会发生。
class TopBarModuleEntry extends StatelessWidget {
  const TopBarModuleEntry({
    super.key,
    required this.icon,
    required this.label,
    this.tooltip,
    this.onClick,
    this.count = 0,
    this.highlight = false,
    this.busy = false,
  });

  /// 模块图标；[busy] 为 true 时图标位置改为小号加载圈。
  final IconData icon;

  /// 短标签，例如「提醒」「任务中心」。
  final String label;

  /// 悬停提示，说明当前状态与点击后的动作。
  final String? tooltip;

  /// 点击动作（切到对应页面）。为空时只读展示。
  final VoidCallback? onClick;

  /// 计数徽标（待确认提醒数 / 运行中任务数）；为 0 时不显示徽标。
  final int count;

  /// 是否用告警色强调图标与计数（有待确认提醒）。
  final bool highlight;

  /// 是否显示加载圈（有任务正在运行）。
  final bool busy;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final enabled = onClick != null;
    final accent = highlight
        ? AppColors.warning(scheme)
        : scheme.onSurfaceVariant;
    final badgeAccent = highlight ? AppColors.warning(scheme) : scheme.primary;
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
          SizedBox(
            width: 14,
            height: 14,
            child: busy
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
                      icon,
                      size: 14,
                      color: enabled ? accent : accent.withValues(alpha: 0.7),
                    ),
                  ),
          ),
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
          if (count > 0) ...[
            const SizedBox(width: AppSpacing.xs),
            Container(
              constraints: const BoxConstraints(minWidth: 16),
              padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
              decoration: BoxDecoration(
                color: badgeAccent.withValues(alpha: 0.18),
                borderRadius: BorderRadius.circular(AppRadii.sm),
              ),
              child: Text(
                '$count',
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: AppTextSizes.caption,
                  fontWeight: FontWeight.w700,
                  color: badgeAccent,
                ),
              ),
            ),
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
