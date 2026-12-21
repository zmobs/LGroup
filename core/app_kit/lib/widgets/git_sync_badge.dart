import 'package:flutter/material.dart';

import '../core/app_colors.dart';
import '../core/design_tokens.dart';

/// 领先远端的强调色：蓝色，和「有修改」的琥珀色区分开。
Color gitAheadColor(ColorScheme scheme) => AppColors.gitAhead(scheme);

/// 落后远端的强调色：橙色。
Color gitBehindColor(ColorScheme scheme) => AppColors.gitBehind(scheme);

/// 用胶囊标签展示相对远端的领先/落后提交数，列表和工作区共用同一套样式。
///
/// 两者都为 0 时返回空占位，调用方不需要自己判断。
class GitSyncBadge extends StatelessWidget {
  const GitSyncBadge({super.key, required this.ahead, required this.behind});

  final int ahead;
  final int behind;

  @override
  Widget build(BuildContext context) {
    if (ahead == 0 && behind == 0) {
      return const SizedBox.shrink();
    }
    final scheme = Theme.of(context).colorScheme;

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (ahead > 0)
          _SyncPill(
            icon: Icons.arrow_upward_rounded,
            count: ahead,
            color: gitAheadColor(scheme),
          ),
        if (ahead > 0 && behind > 0) const SizedBox(width: 5),
        if (behind > 0)
          _SyncPill(
            icon: Icons.arrow_downward_rounded,
            count: behind,
            color: gitBehindColor(scheme),
          ),
      ],
    );
  }
}

class _SyncPill extends StatelessWidget {
  const _SyncPill({
    required this.icon,
    required this.count,
    required this.color,
  });

  final IconData icon;
  final int count;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).colorScheme.brightness == Brightness.dark;
    // 浅色主题用实色胶囊 + 白色文字，深色主题用高饱和描边样式，
    // 保证在卡片背景上足够醒目。
    final foreground = dark ? color : AppColors.onSolid;
    return Container(
      padding: const EdgeInsets.fromLTRB(7, 3, 9, 3),
      decoration: BoxDecoration(
        color: dark ? color.withValues(alpha: 0.22) : color,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: dark ? color.withValues(alpha: 0.75) : color),
        boxShadow: dark
            ? null
            : [
                BoxShadow(
                  color: color.withValues(alpha: 0.28),
                  blurRadius: 6,
                  offset: const Offset(0, 1),
                ),
              ],
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 13.5, color: foreground),
          const SizedBox(width: 3),
          Text(
            '$count',
            style: TextStyle(
              fontSize: AppTextSizes.body,
              height: 1.1,
              fontWeight: FontWeight.w800,
              color: foreground,
            ),
          ),
        ],
      ),
    );
  }
}
