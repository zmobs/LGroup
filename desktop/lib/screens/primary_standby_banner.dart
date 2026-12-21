import 'package:flutter/material.dart';

import 'package:dobuilder_app_kit/core/design_tokens.dart';

/// 桌面主终端待机提示条。
///
/// 移动主终端在线并控制时显示在主界面上方；用户拒绝过一次「进入分身模式」
/// 后仍可在这里手动进入，不用等移动主终端重新上线。
class PrimaryStandbyBanner extends StatelessWidget {
  const PrimaryStandbyBanner({
    super.key,
    required this.onEnterSatellite,
    this.canEnter = true,
    this.entering = false,
  });

  final VoidCallback onEnterSatellite;
  final bool canEnter;
  final bool entering;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Material(
      color: scheme.secondaryContainer,
      child: SafeArea(
        bottom: false,
        child: Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.xl,
            vertical: AppSpacing.xs,
          ),
          child: Row(
            children: <Widget>[
              Icon(
                Icons.supervisor_account_outlined,
                size: 18,
                color: scheme.onSecondaryContainer,
              ),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: Text(
                  '移动主终端在线并控制中 · 本机当前为待机主终端',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSecondaryContainer,
                  ),
                ),
              ),
              if (canEnter)
                TextButton(
                  style: TextButton.styleFrom(
                    foregroundColor: scheme.onSecondaryContainer,
                  ),
                  onPressed: entering ? null : onEnterSatellite,
                  child: Text(entering ? '切换中…' : '进入分身模式'),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
