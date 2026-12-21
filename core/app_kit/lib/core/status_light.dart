import 'package:flutter/material.dart';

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
                    child: CircularProgressIndicator(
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
