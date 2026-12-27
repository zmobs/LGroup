import 'package:flutter/material.dart';

import 'design_tokens.dart';

/// 语义文本样式：一次给全「字号 + 字重 + 行高 + 颜色」。
///
/// [AppTextSizes] 只解决「多大」，页面里仍会各自补 `fontWeight` / `color` /
/// `withValues(alpha: …)`，同一层级的文字在不同页面长得不一样。这里按「这块
/// 文字是什么」命名，颜色随 [ColorScheme] 走，深浅色自动切换：
///
/// ```dart
/// final scheme = Theme.of(context).colorScheme;
/// Text('项目', style: AppTextStyles.pageTitle(scheme));
/// Text('最近更新 3 分钟前', style: AppTextStyles.small(scheme));
/// ```
///
/// 需要局部微调时用 `copyWith`，不要回退到手写 `TextStyle`。
///
/// 颜色一律取 `onSurface` / `onSurfaceVariant` 这类语义色，不再叠加
/// `withValues(alpha:)`——透明度叠层在深色主题下对比度不可控。
abstract final class AppTextStyles {
  /// 页面主标题：每页只有一个。
  static TextStyle pageTitle(ColorScheme scheme) => TextStyle(
    fontSize: AppTextSizes.headline,
    height: 1.25,
    fontWeight: FontWeight.w600,
    color: scheme.onSurface,
  );

  /// 区块标题：卡片组、设置分区、弹窗小节。
  static TextStyle sectionTitle(ColorScheme scheme) => TextStyle(
    fontSize: AppTextSizes.titleLarge,
    height: 1.4,
    fontWeight: FontWeight.w600,
    color: scheme.onSurface,
  );

  /// 卡片标题 / 列表主行。
  static TextStyle cardTitle(ColorScheme scheme) => TextStyle(
    fontSize: AppTextSizes.title,
    height: 1.4,
    fontWeight: FontWeight.w600,
    color: scheme.onSurface,
  );

  /// 正文。
  static TextStyle body(ColorScheme scheme) => TextStyle(
    fontSize: AppTextSizes.body,
    height: 1.5,
    color: scheme.onSurface,
  );

  /// 强调正文：需要压过普通正文一眼的地方。
  static TextStyle bodyStrong(ColorScheme scheme) => TextStyle(
    fontSize: AppTextSizes.bodyLarge,
    height: 1.5,
    fontWeight: FontWeight.w600,
    color: scheme.onSurface,
  );

  /// 次要正文：说明、副标题、时间与计数。
  static TextStyle bodyMuted(ColorScheme scheme) => TextStyle(
    fontSize: AppTextSizes.body,
    height: 1.5,
    color: scheme.onSurfaceVariant,
  );

  /// 辅助信息：标签、徽标、元信息。
  static TextStyle small(ColorScheme scheme) => TextStyle(
    fontSize: AppTextSizes.small,
    height: 1.4,
    color: scheme.onSurfaceVariant,
  );

  /// 极小元信息：角标、单位、次要注脚。
  static TextStyle caption(ColorScheme scheme) => TextStyle(
    fontSize: AppTextSizes.caption,
    height: 1.3,
    color: scheme.onSurfaceVariant,
  );

  /// 极淡的辅助文字：[caption] 尺寸、边框色，比分隔线略强、比 [small] 更弱。
  /// 用于占位提示、次要元信息，不用于需要阅读的正文。
  static TextStyle captionFaint(ColorScheme scheme) => TextStyle(
    fontSize: AppTextSizes.caption,
    height: 1.3,
    color: scheme.outline,
  );

  /// 极淡的小号文字：与 [captionFaint] 同色，尺寸升到 [AppTextSizes.small]。
  static TextStyle smallFaint(ColorScheme scheme) => TextStyle(
    fontSize: AppTextSizes.small,
    height: 1.4,
    color: scheme.outline,
  );

  /// 表单标签 / 表格表头。
  static TextStyle label(ColorScheme scheme) => TextStyle(
    fontSize: AppTextSizes.small,
    height: 1.4,
    fontWeight: FontWeight.w500,
    color: scheme.onSurfaceVariant,
  );

  /// 代码、日志、SQL 等等宽场景。
  static TextStyle code(ColorScheme scheme) => TextStyle(
    fontSize: AppTextSizes.body,
    height: 1.5,
    fontFamily: 'Consolas',
    fontFamilyFallback: const ['Cascadia Mono', 'Menlo', 'monospace'],
    color: scheme.onSurface,
  );

  /// 统计数字：等宽数字，数值变化时列宽不抖。
  static TextStyle numeric(
    ColorScheme scheme, {
    double size = AppTextSizes.display,
  }) => TextStyle(
    fontSize: size,
    height: 1.2,
    fontWeight: FontWeight.w600,
    fontFeatures: const [FontFeature.tabularFigures()],
    color: scheme.onSurface,
  );

  /// 插件主界面标题：沿用旧的 headline + w600 视觉基线。
  static TextStyle pluginPageTitle(ColorScheme scheme) => TextStyle(
    fontSize: AppTextSizes.headline,
    fontWeight: FontWeight.w600,
    color: scheme.onSurface,
  );
}
