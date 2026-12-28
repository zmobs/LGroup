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

/// 分栏在当前屏幕布局中的角色，注入插件 `env.pane`。
///
/// - [main]：双屏可见时的主屏（左栏）；
/// - [side]：双屏可见时的副屏（右栏，固定窄栏）；
/// - [single]：单屏 / 独立弹窗 / 未包在 `PaneViewport` 下的页面与卡片。
enum PaneRole {
  main,
  side,
  single;

  String get wire => name;
}

/// 分栏视口尺寸与档位快照。
class PaneMetrics {
  const PaneMetrics({
    required this.width,
    required this.height,
    required this.layoutClass,
    this.paneRole = PaneRole.single,
  });

  factory PaneMetrics.fromSize(
    Size size, {
    PaneLayoutClass? previous,
    PaneRole paneRole = PaneRole.single,
  }) => PaneMetrics(
    width: size.width,
    height: size.height,
    layoutClass: resolvePaneLayoutClass(size.width, previous: previous),
    paneRole: paneRole,
  );

  final double width;
  final double height;
  final PaneLayoutClass layoutClass;

  /// 分栏角色；独立入口/测试默认 [PaneRole.single]。
  final PaneRole paneRole;

  bool get isCompact => layoutClass == PaneLayoutClass.compact;
  bool get isMedium => layoutClass == PaneLayoutClass.medium;
  bool get isExpanded => layoutClass == PaneLayoutClass.expanded;

  /// 对外/对插件暴露的档位名：`compact` / `medium` / `expanded`。
  String get layoutClassName => layoutClass.name;

  /// 页面左右外边距：窄栏收紧，避免内容区被挤没。
  double get pageHorizontalInset => isCompact ? AppSpacing.md : AppSpacing.page;

  /// 注入插件 `env` 的响应式字段。
  ///
  /// `compact` / `layoutClass` 为兼容旧插件保留；新代码优先用
  /// `viewportClass`（页面）或 `sizeClass`（卡片）。
  Map<String, Object?> toPluginEnv() => <String, Object?>{
    'compact': isCompact,
    'layoutClass': layoutClassName,
    'pane': paneRole.wire,
    'width': width,
    'height': height,
  };
}

/// 模块响应式矩阵测试使用的宽度集合。
const List<double> kPaneTestWidths = <double>[320, 380, 460, 560, 720, 960];

/// 档位断点与回退迟滞：拖动分隔条时避免在边界反复抖动。
const double kPaneCompactBreakpoint = 480;
const double kPaneExpandedBreakpoint = 760;

/// 页头/工具栏并排阈值：低于此宽度时标题与操作按钮分两行，避免中等窄栏
/// （如双屏左屏 700 左右）被长工具栏挤成逐字换行。
const double kPaneNarrowBreakpoint = 800;
const double kPaneHysteresis = 30;

/// 分栏宽度是否处于「页头需换行」的窄档（含副屏与双屏左屏）。
bool isPaneNarrowWidth(double width) => width < kPaneNarrowBreakpoint;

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
  const PaneViewport({
    super.key,
    required this.child,
    this.paneRole = PaneRole.single,
  });

  final Widget child;

  /// 当前分栏角色；由 `HomeShell` 在左右栏装配处传入。
  final PaneRole paneRole;

  /// 读取当前视口指标；不在 [PaneViewport] 下时返回 null。
  static PaneMetrics? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_PaneViewportScope>()?.metrics;

  /// 模块读取视口指标的推荐入口：优先取分栏 [PaneViewport]，
  /// 不在分栏内（独立测试 / 单页入口）时按当前窗口尺寸降级。
  static PaneMetrics metricsOf(BuildContext context) =>
      maybeOf(context) ?? PaneMetrics.fromSize(MediaQuery.sizeOf(context));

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
            paneRole: widget.paneRole,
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
      metrics.layoutClass != oldWidget.metrics.layoutClass ||
      metrics.paneRole != oldWidget.metrics.paneRole;
}
