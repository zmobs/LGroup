import 'package:flutter/material.dart';

import '../core/design_tokens.dart';

/// 编辑器顶栏的紧凑操作入口：图标 + 文字 + 可选计数徽标。
///
/// 统一「主题 / 标签 / 提醒 / 搜索」等编辑器级入口的外观；[highlighted] 只影响
/// 图标颜色，用于表达开关类的激活态。
class DiaryToolbarActionButton extends StatelessWidget {
  const DiaryToolbarActionButton({
    super.key,
    required this.icon,
    required this.label,
    required this.onTap,
    this.count,
    this.highlighted = false,
    this.tooltip,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;

  /// 传入才显示徽标；传 0 会显示「0」。
  final int? count;

  /// 激活态：图标着色为主色，文字保持次要色。
  final bool highlighted;

  final String? tooltip;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final button = TextButton.icon(
      onPressed: onTap,
      icon: Icon(
        icon,
        size: 16,
        color: highlighted ? scheme.primary : scheme.onSurfaceVariant,
      ),
      label: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            label,
            style: TextStyle(
              fontSize: AppTextSizes.small,
              fontWeight: FontWeight.w600,
              color: scheme.onSurfaceVariant,
            ),
          ),
          if (count != null) ...[
            const SizedBox(width: 5),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
              decoration: BoxDecoration(
                color: scheme.primary.withValues(alpha: 0.1),
                borderRadius: BorderRadius.circular(AppRadii.xs),
              ),
              child: Text(
                '$count',
                style: TextStyle(
                  fontSize: AppTextSizes.caption,
                  fontWeight: FontWeight.w700,
                  color: scheme.primary,
                ),
              ),
            ),
          ],
        ],
      ),
      style: TextButton.styleFrom(
        visualDensity: VisualDensity.compact,
        padding: const EdgeInsets.symmetric(horizontal: AppSpacing.sm),
        minimumSize: const Size(0, 30),
      ),
    );
    if (tooltip == null) {
      return button;
    }
    return Tooltip(message: tooltip!, child: button);
  }
}
