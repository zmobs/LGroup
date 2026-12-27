import 'package:flutter/material.dart';

import 'package:lgroup_app_kit/core/design_tokens.dart';

/// 单个内容分栏（主屏 / 副屏右栏）的布局档位。
///
/// 档位按**分栏自身可用宽度**判定，而不是整窗宽度：双屏时右栏默认只占 38%，
/// 按窗口宽度算会把副屏误判成宽屏。
enum PaneLayoutClass {
  /// 窄栏 / 副屏：单列布局，二级列表转为抽屉或弹层。
  compact,

  /// 主屏常规：保留左侧栏 + 主内容区。
  medium,

  /// 宽屏 / 最大化：可在主内容之外增加第三栏或更宽的内容区。
  expanded,
}

/// 分栏视口尺寸与档位快照。
class PaneMetrics {
  const PaneMetrics({
    required this.width,
    required this.height,
    required this.layoutClass,
  });

  factory PaneMetrics.fromSize(Size size, {PaneLayoutClass? previous}) =>
      PaneMetrics(
        width: size.width,
        height: size.height,
        layoutClass: resolvePaneLayoutClass(size.width, previous: previous),
      );

  final double width;
  final double height;
  final PaneLayoutClass layoutClass;

  bool get isCompact => layoutClass == PaneLayoutClass.compact;
  bool get isMedium => layoutClass == PaneLayoutClass.medium;
  bool get isExpanded => layoutClass == PaneLayoutClass.expanded;

  /// 页面左右外边距：窄栏收紧，避免内容区被挤没。
  double get pageHorizontalInset => isCompact ? AppSpacing.md : AppSpacing.page;
}

/// 档位断点与回退迟滞：拖动分隔条时避免在边界反复抖动。
const double kPaneCompactBreakpoint = 480;
const double kPaneExpandedBreakpoint = 760;
const double kPaneHysteresis = 30;

PaneLayoutClass resolvePaneLayoutClass(
  double width, {
  PaneLayoutClass? previous,
}) {
  if (previous == null) {
    if (width < kPaneCompactBreakpoint) {
      return PaneLayoutClass.compact;
    }
    if (width < kPaneExpandedBreakpoint) {
      return PaneLayoutClass.medium;
    }
    return PaneLayoutClass.expanded;
  }
  final compactExit = kPaneCompactBreakpoint;
  final compactEnter = kPaneCompactBreakpoint - kPaneHysteresis;
  final expandedEnter = kPaneExpandedBreakpoint;
  final expandedExit = kPaneExpandedBreakpoint - kPaneHysteresis;
  switch (previous) {
    case PaneLayoutClass.compact:
      if (width >= expandedEnter) {
        return PaneLayoutClass.expanded;
      }
      if (width >= compactExit) {
        return PaneLayoutClass.medium;
      }
      return PaneLayoutClass.compact;
    case PaneLayoutClass.medium:
      if (width < compactEnter) {
        return PaneLayoutClass.compact;
      }
      if (width >= expandedEnter) {
        return PaneLayoutClass.expanded;
      }
      return PaneLayoutClass.medium;
    case PaneLayoutClass.expanded:
      if (width < compactEnter) {
        return PaneLayoutClass.compact;
      }
      if (width < expandedExit) {
        return PaneLayoutClass.medium;
      }
      return PaneLayoutClass.expanded;
  }
}

/// 按局部约束向下提供 [PaneMetrics] 的视口。
///
/// 宿主要在每个独立分栏外各包一层（见 `DualPaneFrame` 左右栏的装配处）。
/// 模块内部用 [PaneViewport.maybeOf] 读取档位，不要再用 `MediaQuery.sizeOf`。
class PaneViewport extends StatefulWidget {
  const PaneViewport({super.key, required this.child});

  final Widget child;

  /// 读取当前视口指标；不在 [PaneViewport] 下时返回 null。
  static PaneMetrics? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_PaneViewportScope>()?.metrics;

  /// 读取当前视口指标；不在 [PaneViewport] 下时抛错。
  static PaneMetrics of(BuildContext context) {
    final metrics = maybeOf(context);
    if (metrics == null) {
      throw FlutterError(
        'PaneViewport.of() 找不到祖先 PaneViewport：请在分栏入口包一层，'
        '或用 PaneViewport.maybeOf 做降级。',
      );
    }
    return metrics;
  }

  @override
  State<PaneViewport> createState() => _PaneViewportState();
}

class _PaneViewportState extends State<PaneViewport> {
  PaneLayoutClass? _layoutClass;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final media = MediaQuery.sizeOf(context);
        final width = constraints.hasBoundedWidth
            ? constraints.maxWidth
            : media.width;
        final height = constraints.hasBoundedHeight
            ? constraints.maxHeight
            : media.height;
        final layoutClass = resolvePaneLayoutClass(
          width,
          previous: _layoutClass,
        );
        _layoutClass = layoutClass;
        return _PaneViewportScope(
          metrics: PaneMetrics(
            width: width,
            height: height,
            layoutClass: layoutClass,
          ),
          child: widget.child,
        );
      },
    );
  }
}

class _PaneViewportScope extends InheritedWidget {
  const _PaneViewportScope({required this.metrics, required super.child});

  final PaneMetrics metrics;

  @override
  bool updateShouldNotify(_PaneViewportScope oldWidget) =>
      metrics.width != oldWidget.metrics.width ||
      metrics.height != oldWidget.metrics.height ||
      metrics.layoutClass != oldWidget.metrics.layoutClass;
}
