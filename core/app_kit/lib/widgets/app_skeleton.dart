import 'package:flutter/material.dart';

import '../core/design_tokens.dart';

/// 骨架屏基础块：数据没回来前占住位置，避免内容到达时整屏跳动。
///
/// 本身是静态的。需要呼吸动画时用 [AppSkeletonPulse] 包一层——一个子树上只放
/// 一个动画控制器，不要把每一块都做成独立 ticker。
class AppSkeleton extends StatelessWidget {
  const AppSkeleton({
    super.key,
    this.width,
    this.height = AppTextSizes.body,
    this.radius = AppRadii.xs,
  });

  /// 不传时由父级约束决定（通常在 [Expanded] / [Wrap] 里）。
  final double? width;

  final double height;
  final double radius;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      width: width,
      height: height,
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(radius),
      ),
    );
  }
}

/// 给一组骨架块加统一的明暗呼吸动画。
///
/// 系统开启「减少动画」时自动停用动画，只保留静态占位。
class AppSkeletonPulse extends StatefulWidget {
  const AppSkeletonPulse({super.key, required this.child});

  final Widget child;

  @override
  State<AppSkeletonPulse> createState() => _AppSkeletonPulseState();
}

class _AppSkeletonPulseState extends State<AppSkeletonPulse>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 900),
  );
  bool _reduceMotion = false;

  void _syncAnimation() {
    if (_reduceMotion) {
      _controller.stop();
      _controller.value = 0.5;
      return;
    }
    if (!_controller.isAnimating) {
      _controller.repeat(reverse: true);
    }
  }

  @override
  void initState() {
    super.initState();
    _controller.repeat(reverse: true);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final reduce = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    if (reduce != _reduceMotion) {
      _reduceMotion = reduce;
      _syncAnimation();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _controller,
      child: widget.child,
      builder: (context, child) =>
          Opacity(opacity: 0.55 + 0.45 * _controller.value, child: child),
    );
  }
}

/// 列表骨架：头像块 + 两行文字块，[rows] 行。
///
/// 屏幕阅读器只读一句「加载中」，不逐块朗读占位图形。
class AppSkeletonList extends StatelessWidget {
  const AppSkeletonList({
    super.key,
    this.rows = 6,
    this.padding = const EdgeInsets.all(AppSpacing.lg),
  });

  final int rows;
  final EdgeInsets padding;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      label: '加载中',
      child: ExcludeSemantics(
        child: AppSkeletonPulse(
          child: Padding(
            padding: padding,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: List.generate(
                rows,
                (index) => const Padding(
                  padding: EdgeInsets.only(bottom: AppSpacing.lg),
                  child: Row(
                    children: [
                      AppSkeleton(width: 36, height: 36, radius: 18),
                      AppGap.md(),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            AppSkeleton(height: AppTextSizes.bodyLarge),
                            AppGap.sm(),
                            AppSkeleton(width: 160, height: AppTextSizes.small),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 卡片网格骨架：给应用页、插件市场这类卡片流用，自动换行。
class AppSkeletonGrid extends StatelessWidget {
  const AppSkeletonGrid({
    super.key,
    this.count = 6,
    this.itemWidth = 220,
    this.itemHeight = 96,
    this.padding = AppSpacing.pagePadding,
  });

  final int count;
  final double itemWidth;
  final double itemHeight;
  final EdgeInsets padding;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      label: '加载中',
      child: ExcludeSemantics(
        child: SingleChildScrollView(
          padding: padding,
          physics: const NeverScrollableScrollPhysics(),
          child: Wrap(
            spacing: AppSpacing.lg,
            runSpacing: AppSpacing.lg,
            children: [
              for (var index = 0; index < count; index++)
                SizedBox(
                  width: itemWidth,
                  child: AppSkeletonCard(height: itemHeight),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 卡片骨架：给应用网格、插件市场这类卡片流用。
class AppSkeletonCard extends StatelessWidget {
  const AppSkeletonCard({super.key, this.height = 96, this.showFooter = true});

  final double height;
  final bool showFooter;

  @override
  Widget build(BuildContext context) {
    return AppSkeletonPulse(
      child: Container(
        height: height,
        padding: const EdgeInsets.all(AppSpacing.lg),
        decoration: BoxDecoration(
          color: Theme.of(context).colorScheme.surfaceContainerLow,
          borderRadius: BorderRadius.circular(AppRadii.md),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const AppSkeleton(width: 36, height: 36, radius: AppRadii.sm),
            const Spacer(),
            const AppSkeleton(width: 96, height: AppTextSizes.body),
            if (showFooter) ...[
              const AppGap.sm(),
              const AppSkeleton(width: 64, height: AppTextSizes.small),
            ],
          ],
        ),
      ),
    );
  }
}
