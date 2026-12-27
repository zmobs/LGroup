/// 数据大盘 / 顶部实时面板共用的卡片尺寸契约。
///
/// 宿主用一个统一的最小槽位尺寸保证插件卡片在任何位置都能完整展示；
/// 顶部实时面板与千里眼（数据大盘）页使用同一套尺寸与档位，插件只需
/// 针对这一套契约做一次适配，不再区分两个入口。
///
/// 纯 Dart，不含 Flutter 类型；展示层的像素计算继续留在 presentation。
library;

/// 卡片槽位的空间档位（按槽位宽高共同判定）。
///
/// 与分栏档位 [PaneLayoutClass] 无关：后者描述整栏，前者描述单块卡片。
enum DashboardCardSizeClass {
  /// 处于宿主保证的最小尺寸附近（240×140 起）。
  xs,

  /// 常规尺寸。
  sm,

  /// 较宽 / 较高的槽位。
  md,

  /// 宽屏大槽位。
  lg;

  /// 对外/对插件暴露的档位名。
  String get wire => name;
}

/// 卡片最小展示尺寸与统一内边距。
class DashboardCardSizeContract {
  DashboardCardSizeContract._();

  /// 宿主保证的最小槽位宽度（逻辑像素）。
  static const double minWidth = 240;

  /// 宿主保证的最小槽位高度（逻辑像素，textScale = 1.0 时）。
  static const double minHeight = 140;

  /// 卡片宿主统一内边距：左右 12、上下 10。
  static const double horizontalPadding = 12;
  static const double verticalPadding = 10;

  /// 顶部实时面板槽位间距。
  static const double slotGap = 10;

  /// 最小字号缩放上限（与卡片高度缩放一致）。
  static const double minTextScale = 1.0;
  static const double maxTextScale = 1.5;

  /// 当前字号缩放下的最小保证高度：宿主槽位高度按同一比例放大。
  static double effectiveMinHeight(double textScale) {
    final scale = textScale.clamp(minTextScale, maxTextScale).toDouble();
    return minHeight * scale;
  }

  /// 按槽位宽高判定空间档位。
  ///
  /// 宽度档位：<280 xs / <380 sm / <560 md / 其余 lg；
  /// 高度档位：<120 xs / <160 sm / <220 md / 其余 lg；
  /// 取两者中更低的一档，避免“很宽但很矮”被当成大槽位。
  static DashboardCardSizeClass resolveSizeClass(double width, double height) {
    final widthTier = _tier(width, const <double>[280, 380, 560]);
    final heightTier = _tier(height, const <double>[120, 160, 220]);
    return widthTier.index < heightTier.index ? widthTier : heightTier;
  }

  static DashboardCardSizeClass _tier(double value, List<double> thresholds) {
    for (var index = 0; index < thresholds.length; index++) {
      if (value < thresholds[index]) {
        return DashboardCardSizeClass.values[index];
      }
    }
    return DashboardCardSizeClass.lg;
  }
}
