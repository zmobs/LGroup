import 'package:flutter/material.dart';

import '../core/design_tokens.dart';

/// 工程卡片上的 Git 服务商标识（GitHub / Gitee / GitLab / 其他）。
class GitProviderBadge extends StatelessWidget {
  const GitProviderBadge({super.key, required this.label, this.tooltip});

  final String label;
  final String? tooltip;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final trimmed = label.trim();
    if (trimmed.isEmpty) {
      return const SizedBox.shrink();
    }
    final chip = Container(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.sm,
        vertical: 1,
      ),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest.withValues(alpha: 0.8),
        borderRadius: BorderRadius.circular(AppRadii.pill),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.code_rounded, size: 11, color: scheme.onSurfaceVariant),
          const SizedBox(width: AppSpacing.xxs),
          Text(
            trimmed,
            style: TextStyle(
              fontSize: AppTextSizes.caption,
              fontWeight: FontWeight.w600,
              color: scheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
    final tip = tooltip?.trim() ?? '';
    if (tip.isEmpty) {
      return chip;
    }
    return Tooltip(message: tip, child: chip);
  }
}
