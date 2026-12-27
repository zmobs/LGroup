import '../pane_viewport.dart';

/// 插件主界面的空间档位（按插件页可用视窗宽高共同判定）。
enum PluginPageViewportClass {
  /// 最小保证视窗附近（360×480 起）。
  xs,

  /// 常规分栏。
  sm,

  /// 宽屏主内容区。
  md,

  /// 超宽视窗。
  lg;

  String get wire => name;
}

/// 插件主界面尺寸契约。
///
/// 宿主保证插件页至少按 360×480 的逻辑视窗排版（高度随系统字号缩放
/// 1.0–1.5 倍）；实际分栏小于该尺寸时提供横向/纵向滚动，不再把插件内容
/// 压到更窄。与数据看点卡片契约（240×140）各自独立，但同样通过 `env`
/// 暴露最小尺寸与空间档位。
class PluginPageSizeContract {
  PluginPageSizeContract._();

  static const double minWidth = 360;
  static const double minHeight = 480;
  static const double minTextScale = 1.0;
  static const double maxTextScale = 1.5;

  static double effectiveMinHeight(double textScale) {
    final scale = textScale.clamp(minTextScale, maxTextScale).toDouble();
    return minHeight * scale;
  }

  /// 按视窗宽高判定空间档位：宽/高各自分档后取较低的一档。
  ///
  /// 宽度：<480 xs / <760 sm / <1100 md / 其余 lg；
  /// 高度：<520 xs / <760 sm / <1000 md / 其余 lg。
  static PluginPageViewportClass resolveViewportClass(
    double width,
    double height,
  ) {
    final widthTier = _tier(width, const <double>[480, 760, 1100]);
    final heightTier = _tier(height, const <double>[520, 760, 1000]);
    return widthTier.index < heightTier.index ? widthTier : heightTier;
  }

  static PluginPageViewportClass _tier(double value, List<double> thresholds) {
    for (var index = 0; index < thresholds.length; index++) {
      if (value < thresholds[index]) {
        return PluginPageViewportClass.values[index];
      }
    }
    return PluginPageViewportClass.lg;
  }
}

/// 某次布局下插件主界面的有效视窗。
class PluginPageViewport {
  const PluginPageViewport({
    required this.width,
    required this.height,
    required this.actualWidth,
    required this.actualHeight,
    required this.textScale,
    required this.layoutClass,
    required this.viewportClass,
    required this.needsHorizontalScroll,
    this.paneRole = PaneRole.single,
  });

  /// 注入 `env.width` / `env.height` 的有效尺寸（不低于最小保证）。
  final double width;
  final double height;

  /// 分栏真实可用尺寸。
  final double actualWidth;
  final double actualHeight;

  final double textScale;
  final PaneLayoutClass layoutClass;
  final PluginPageViewportClass viewportClass;
  final bool needsHorizontalScroll;

  /// 分栏角色（主屏 / 副屏 / 单屏）；注入 `env.pane`。
  final PaneRole paneRole;

  Map<String, Object?> toPluginEnv() => <String, Object?>{
    ...PaneMetrics(
      width: width,
      height: height,
      layoutClass: layoutClass,
      paneRole: paneRole,
    ).toPluginEnv(),
    'viewportClass': viewportClass.wire,
    'textScale': textScale,
    'minWidth': PluginPageSizeContract.minWidth,
    'minHeight': PluginPageSizeContract.effectiveMinHeight(textScale),
  };
}

/// 解析插件页实际约束 → 有效视窗。
///
/// 宽高低于契约下限时向上取整到最小保证值，同时标记需要横向滚动；
/// `layoutClass` 基于有效宽度计算，避免极端窄栏下插件看到不一致档位。
PluginPageViewport resolvePluginPageViewport({
  required double width,
  required double height,
  required double textScale,
  PaneLayoutClass? previous,
  PaneRole paneRole = PaneRole.single,
}) {
  final normalizedScale = textScale.clamp(
    PluginPageSizeContract.minTextScale,
    PluginPageSizeContract.maxTextScale,
  );
  final minHeight = PluginPageSizeContract.effectiveMinHeight(normalizedScale);
  final safeWidth = width.isFinite && width > 0 ? width : 0.0;
  final safeHeight = height.isFinite && height > 0 ? height : 0.0;
  final effectiveWidth = safeWidth < PluginPageSizeContract.minWidth
      ? PluginPageSizeContract.minWidth
      : safeWidth;
  final effectiveHeight = safeHeight < minHeight ? minHeight : safeHeight;
  final layoutClass = resolvePaneLayoutClass(
    effectiveWidth,
    previous: previous,
  );
  return PluginPageViewport(
    width: effectiveWidth,
    height: effectiveHeight,
    actualWidth: safeWidth,
    actualHeight: safeHeight,
    textScale: normalizedScale.toDouble(),
    layoutClass: layoutClass,
    viewportClass: PluginPageSizeContract.resolveViewportClass(
      effectiveWidth,
      effectiveHeight,
    ),
    needsHorizontalScroll:
        safeWidth > 0 && safeWidth < PluginPageSizeContract.minWidth,
    paneRole: paneRole,
  );
}
