import 'package:flutter/widgets.dart';

/// 插件可声明的卡片样式参数。
///
/// 只允许影响颜色、图标、数字格式与进度色，不允许布局、字号、间距或卡片外壳。
/// 颜色通过主题语义色或种子色表达，由数据大盘统一适配明暗主题。
class DashboardStyle {
  const DashboardStyle({
    this.accent,
    this.icon,
    this.valueFormat,
    this.precision = 0,
    this.progressColor,
  });

  /// 主题语义色；为空时跟随卡片所在主题。
  final Color? accent;

  /// 覆盖面板图标；为空时使用 [DashboardPanelSpec.icon]（如已声明）。
  final IconData? icon;

  /// 展示格式，例如 `'{}%'`、`'{} MB'`；`{}` 为数值占位符。
  final String? valueFormat;

  /// 小数位数，0..4。
  final int precision;

  /// 进度条颜色；为空时使用主题色。
  final Color? progressColor;

  DashboardStyle copyWith({
    Color? accent,
    IconData? icon,
    String? valueFormat,
    int? precision,
    Color? progressColor,
  }) {
    return DashboardStyle(
      accent: accent ?? this.accent,
      icon: icon ?? this.icon,
      valueFormat: valueFormat ?? this.valueFormat,
      precision: precision ?? this.precision,
      progressColor: progressColor ?? this.progressColor,
    );
  }
}
