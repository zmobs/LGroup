import 'dart:async';

import 'package:flutter/material.dart';

import '../core/app_logger.dart';
import '../core/app_text_styles.dart';
import '../core/design_tokens.dart';

/// Loading 指示器的统一尺寸档位。
enum AppLoadingSize {
  /// 按钮内联、图标位等紧凑场景（12px）。
  xs,

  /// 常规局部刷新（16px）。
  sm,

  /// 整块区域 / 遮罩（24px）。
  md,
}

/// 统一的转圈指示器：所有 `CircularProgressIndicator` 都应经由此组件。
///
/// 统一尺寸、线宽、语义（屏幕阅读器读「加载中」），并自动跟随主题主色。
class AppLoadingIndicator extends StatelessWidget {
  const AppLoadingIndicator({
    super.key,
    this.size = AppLoadingSize.sm,
    this.color,
    this.strokeWidth,
    this.semanticsLabel = '加载中',
  });

  final AppLoadingSize size;
  final Color? color;
  final double? strokeWidth;
  final String semanticsLabel;

  double get _dimension => switch (size) {
    AppLoadingSize.xs => 12,
    AppLoadingSize.sm => 16,
    AppLoadingSize.md => 24,
  };

  double get _strokeWidth =>
      strokeWidth ??
      switch (size) {
        AppLoadingSize.xs => 1.6,
        AppLoadingSize.sm => 2,
        AppLoadingSize.md => 2.5,
      };

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Semantics(
      label: semanticsLabel,
      child: ExcludeSemantics(
        child: SizedBox.square(
          dimension: _dimension,
          child: CircularProgressIndicator(
            strokeWidth: _strokeWidth,
            color: color ?? scheme.primary,
          ),
        ),
      ),
    );
  }
}

/// 统一的线性进度条：`value` 为空时显示不确定进度（来回滚动）。
///
/// 所有 `LinearProgressIndicator`（顶部刷新条、插件 `progress` 组件）都应
/// 经由此组件，保证高度、圆角与语义一致。
class AppLinearProgress extends StatelessWidget {
  const AppLinearProgress({
    super.key,
    this.value,
    this.minHeight = 2,
    this.color,
    this.backgroundColor,
    this.semanticsLabel = '加载中',
  });

  /// 0~1 的确定进度；为 null 时显示不确定进度动画。
  final double? value;

  final double minHeight;
  final Color? color;
  final Color? backgroundColor;
  final String semanticsLabel;

  @override
  Widget build(BuildContext context) {
    final double? normalized = value?.clamp(0.0, 1.0).toDouble();
    return Semantics(
      label: semanticsLabel,
      child: ExcludeSemantics(
        child: ClipRRect(
          borderRadius: BorderRadius.circular(AppRadii.pill),
          child: LinearProgressIndicator(
            value: normalized,
            minHeight: minHeight,
            color: color,
            backgroundColor: backgroundColor,
          ),
        ),
      ),
    );
  }
}

/// 延迟显示 Loading：`loading` 为 true 且持续超过 [delay] 才渲染 [child]。
///
/// 用来避免 100ms 内完成的快操作闪一下转圈/进度条；隐藏时不占位。
class AppDelayedLoading extends StatefulWidget {
  const AppDelayedLoading({
    super.key,
    required this.loading,
    required this.child,
    this.delay = AppMotion.loadingDelay,
  });

  final bool loading;
  final Widget child;
  final Duration delay;

  @override
  State<AppDelayedLoading> createState() => _AppDelayedLoadingState();
}

class _AppDelayedLoadingState extends State<AppDelayedLoading> {
  Timer? _timer;
  bool _visible = false;

  @override
  void initState() {
    super.initState();
    _sync();
  }

  @override
  void didUpdateWidget(covariant AppDelayedLoading oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.loading != widget.loading ||
        oldWidget.delay != widget.delay) {
      _sync();
    }
  }

  void _sync() {
    _timer?.cancel();
    _timer = null;
    if (!widget.loading) {
      _visible = false;
      return;
    }
    if (widget.delay <= Duration.zero) {
      _visible = true;
      return;
    }
    _timer = Timer(widget.delay, () {
      if (!mounted) {
        return;
      }
      setState(() => _visible = true);
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.loading || !_visible) {
      return const SizedBox.shrink();
    }
    return widget.child;
  }
}

/// 按钮风格：与宿主/插件统一的四种语义。
enum AppButtonVariant { primary, secondary, danger, text }

/// 带统一忙碌态的按钮：自动防重复提交、延迟显示转圈、最短展示时长。
///
/// - 点击后立即禁用按钮，阻止重复提交；
/// - 异步动作超过 [AppMotion.loadingDelay] 才在文字前显示标准转圈；
/// - 动作结束后至少展示 [AppMotion.minVisible]，避免一闪而过；
/// - 可配 [busyLabel] 在忙碌时替换文案（如「保存中…」）。
class AppBusyButton extends StatefulWidget {
  const AppBusyButton({
    super.key,
    required this.label,
    this.onPressed,
    this.variant = AppButtonVariant.secondary,
    this.icon,
    this.busyLabel,
    this.tooltip,
    this.enabled = true,
    this.busy = false,
    this.compact = false,
    this.loadingSize = AppLoadingSize.xs,
  });

  final String label;

  /// 异步动作；返回的 Future 完成前按钮保持忙碌态。
  final FutureOr<void> Function()? onPressed;

  final AppButtonVariant variant;
  final IconData? icon;
  final String? busyLabel;
  final String? tooltip;

  /// 外部业务条件禁用（与内部忙碌态叠加）。
  final bool enabled;

  /// 外部传入的忙碌态（例如宿主已知某个后台任务正在运行）。
  final bool busy;

  final bool compact;
  final AppLoadingSize loadingSize;

  @override
  State<AppBusyButton> createState() => _AppBusyButtonState();
}

class _AppBusyButtonState extends State<AppBusyButton> {
  bool _running = false;

  bool get _isBusy => _running || widget.busy;

  Future<void> _invoke() async {
    final action = widget.onPressed;
    if (_isBusy || !widget.enabled || action == null) {
      return;
    }
    final started = DateTime.now();
    setState(() => _running = true);
    try {
      await action();
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'UI',
        '按钮动作「${widget.label}」执行失败',
        error: error,
        stackTrace: stackTrace,
      );
    } finally {
      final elapsed = DateTime.now().difference(started);
      final remain = AppMotion.minVisible - elapsed;
      if (remain > Duration.zero) {
        await Future<void>.delayed(remain);
      }
      if (mounted) {
        setState(() => _running = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final busy = _isBusy;
    final busyLabel = widget.busyLabel?.trim() ?? '';
    final displayLabel = busy && busyLabel.isNotEmpty
        ? busyLabel
        : widget.label;
    final spinnerColor = switch (widget.variant) {
      AppButtonVariant.primary => scheme.onPrimary,
      AppButtonVariant.danger => scheme.onError,
      _ => scheme.primary,
    };
    final child = Row(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        if (busy)
          AppDelayedLoading(
            loading: true,
            child: Padding(
              padding: const EdgeInsets.only(right: AppSpacing.xs),
              child: AppLoadingIndicator(
                size: widget.loadingSize,
                color: spinnerColor,
              ),
            ),
          )
        else if (widget.icon != null) ...<Widget>[
          Icon(widget.icon, size: widget.compact ? 14 : 16),
          const SizedBox(width: AppSpacing.xs),
        ],
        Text(displayLabel),
      ],
    );
    final baseStyle = ButtonStyle(
      minimumSize: WidgetStatePropertyAll(Size(0, widget.compact ? 30 : 36)),
      padding: WidgetStatePropertyAll(
        EdgeInsets.symmetric(
          horizontal: widget.compact ? AppSpacing.sm : AppSpacing.md,
        ),
      ),
      shape: WidgetStatePropertyAll(
        RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppRadii.sm),
        ),
      ),
      tapTargetSize: widget.compact
          ? MaterialTapTargetSize.shrinkWrap
          : MaterialTapTargetSize.padded,
    );
    final onPressed = busy || !widget.enabled || widget.onPressed == null
        ? null
        : () => unawaited(_invoke());
    final Widget button = switch (widget.variant) {
      AppButtonVariant.primary => FilledButton(
        style: baseStyle,
        onPressed: onPressed,
        child: child,
      ),
      AppButtonVariant.danger => FilledButton(
        style: baseStyle.merge(
          FilledButton.styleFrom(
            backgroundColor: scheme.error,
            foregroundColor: scheme.onError,
          ),
        ),
        onPressed: onPressed,
        child: child,
      ),
      AppButtonVariant.text => TextButton(
        style: baseStyle,
        onPressed: onPressed,
        child: child,
      ),
      AppButtonVariant.secondary => OutlinedButton(
        style: baseStyle,
        onPressed: onPressed,
        child: child,
      ),
    };
    final tip = widget.tooltip?.trim() ?? '';
    if (tip.isEmpty) {
      return button;
    }
    return Tooltip(message: tip, child: button);
  }
}

/// 区块级 Loading 遮罩：盖在当前内容上并拦截点击，保留原内容避免闪白。
///
/// 只用于确实需要阻塞的局部区域；整屏/长任务优先用骨架屏或顶部进度条。
class AppLoadingOverlay extends StatelessWidget {
  const AppLoadingOverlay({
    super.key,
    required this.child,
    this.loading = false,
    this.label,
    this.delay = AppMotion.loadingDelay,
  });

  final Widget child;
  final bool loading;
  final String? label;
  final Duration delay;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = label?.trim() ?? '';
    return Stack(
      children: <Widget>[
        child,
        if (loading)
          Positioned.fill(
            child: AppDelayedLoading(
              loading: loading,
              delay: delay,
              child: AbsorbPointer(
                child: ColoredBox(
                  color: scheme.surface.withValues(alpha: 0.55),
                  child: Center(
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[
                          const AppLoadingIndicator(size: AppLoadingSize.md),
                          if (text.isNotEmpty) ...<Widget>[
                            const AppGap.sm(),
                            Text(text, style: AppTextStyles.small(scheme)),
                          ],
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}
