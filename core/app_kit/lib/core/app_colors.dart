import 'package:flutter/material.dart';

/// 全应用统一的颜色入口。
///
/// 基础色一律从 [ColorScheme] 取；[ColorScheme] 覆盖不到的语义色（成功、
/// 警告、Git 同步状态等）集中放在这里，并同时给出浅色/深色取值。切换主题
/// 时只需调整 [seed] 或这里的状态色，不需要再改页面。
abstract final class AppColors {
  /// Material 3 主题种子色。
  static const Color seed = Color(0xFF3C5A78);

  /// 工程卡片等处的点缀色，按名称哈希稳定选取。
  static const List<Color> projectAccentPalette = [
    Color(0xFF44618C),
    Color(0xFF2F6B57),
    Color(0xFF8C3B3B),
    Color(0xFF8A5A2B),
    Color(0xFF5F4B7A),
    Color(0xFF2F6A78),
    Color(0xFF7A6A2F),
  ];

  /// 日记标签可选颜色。
  static const List<Color> tagPalette = [
    Colors.blue,
    Colors.green,
    Colors.orange,
    Colors.red,
    Colors.purple,
    Colors.teal,
    Colors.pink,
    Colors.amber,
  ];

  /// 标签没有登记颜色时的兜底色。
  static const Color tagFallback = Colors.amber;

  /// 新建标签时的默认颜色。
  static const Color tagDefault = Colors.blue;

  static bool _isDark(ColorScheme scheme) =>
      scheme.brightness == Brightness.dark;

  /// 成功 / 工作区干净。
  static Color success(ColorScheme scheme) =>
      _isDark(scheme) ? const Color(0xFF81C784) : const Color(0xFF2E7D32);

  /// 警告 / 有未提交修改。
  static Color warning(ColorScheme scheme) =>
      _isDark(scheme) ? const Color(0xFFE0A85C) : const Color(0xFFA65D00);

  /// 危险 / 删除，深色模式使用更亮的红。
  static Color danger(ColorScheme scheme) =>
      _isDark(scheme) ? const Color(0xFFE57373) : scheme.error;

  /// Git 领先远端。
  static Color gitAhead(ColorScheme scheme) =>
      _isDark(scheme) ? const Color(0xFF82C7FF) : const Color(0xFF0D6EFD);

  /// Git 落后远端。
  static Color gitBehind(ColorScheme scheme) =>
      _isDark(scheme) ? const Color(0xFFFFB74D) : const Color(0xFFE8590C);

  /// 强调色背景上的文字/图标颜色。
  static Color onAccent(ColorScheme scheme) =>
      _isDark(scheme) ? scheme.onSurface : onSolid;

  /// 浅色主题下实色强调背景上的文字颜色。
  static const Color onSolid = Colors.white;

  /// 截图浮层：选区外的压暗遮罩。
  static const Color screenshotScrim = Color(0x99000000);

  /// 截图浮层：选区边框、手柄描边等强调色。
  static const Color screenshotAccent = Color(0xFF2F8BFF);

  /// 截图浮层：手柄填充色。
  static const Color screenshotHandle = Colors.white;

  /// 截图浮层：工具条、尺寸标签与放大镜的底色。
  static const Color screenshotToolbar = Color(0xE6191D24);

  /// 截图浮层：工具条与标签上的文字/图标颜色。
  static const Color screenshotToolbarText = Colors.white;
}
