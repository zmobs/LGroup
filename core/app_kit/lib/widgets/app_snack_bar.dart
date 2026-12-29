import 'package:flutter/material.dart';

import '../core/design_tokens.dart';

/// 应用内底部浮层提示条的公共外壳。
///
/// 视觉对齐 [SnackBarThemeData] 的 floating 形态：底部居中、圆角、带外边距。
/// 它自己不带 Scaffold 定位，调用方把它放进页面 [Stack] 的底部覆盖层即可，
/// 这样提示出现时不会占用 Column 高度把页面内容挤下去。
class AppSnackBarSurface extends StatelessWidget {
  const AppSnackBarSurface({
    super.key,
    required this.child,
    this.backgroundColor,
    this.borderColor,
    this.onTap,
    this.maxWidth = 720,
  });

  final Widget child;
  final Color? backgroundColor;
  final Color? borderColor;
  final VoidCallback? onTap;
  final double maxWidth;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final shape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(AppRadii.lg),
      side: BorderSide(
        color: borderColor ?? scheme.outlineVariant.withValues(alpha: 0.45),
      ),
    );
    return SafeArea(
      top: false,
      child: Align(
        alignment: Alignment.bottomCenter,
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: maxWidth),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(
              AppSpacing.xl,
              0,
              AppSpacing.xl,
              AppSpacing.xl,
            ),
            child: Material(
              color: backgroundColor ?? scheme.inverseSurface,
              elevation: 6,
              shadowColor: Colors.black.withValues(alpha: 0.2),
              shape: shape,
              clipBehavior: Clip.antiAlias,
              child: InkWell(onTap: onTap, child: child),
            ),
          ),
        ),
      ),
    );
  }
}
