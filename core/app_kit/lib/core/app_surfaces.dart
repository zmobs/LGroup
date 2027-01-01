import 'package:flutter/material.dart';

import 'design_tokens.dart';

/// 界面表面层级与阴影的统一入口。
///
/// 把「页面底色 → 面板 → 浮起卡片 → 浮层」的明度阶梯、描边、悬停填充与投影
/// 集中在这里，避免各处只画描边造成全平面观感；深浅色都只从 [ColorScheme]
/// 推导，无需调用方判断主题。
abstract final class AppSurfaces {
  static bool _isDark(ColorScheme scheme) =>
      scheme.brightness == Brightness.dark;

  /// 面板 / 卡片的基础填充色：浅色趋近纯白，深色从页面底色抬高一层。
  static Color panel(ColorScheme scheme) => _isDark(scheme)
      ? Color.lerp(scheme.surface, scheme.surfaceContainerHigh, 0.45)!
      : Color.lerp(scheme.surface, Colors.white, 0.55)!;

  /// 浮起的卡片、悬停项等再上一层的填充色。
  static Color raised(ColorScheme scheme) => _isDark(scheme)
      ? Color.lerp(panel(scheme), Colors.white, 0.05)!
      : Colors.white;

  /// 内嵌区域（输入框、代码块、轨道）的填充色，比页面底色更沉。
  static Color inset(ColorScheme scheme) => _isDark(scheme)
      ? Color.lerp(scheme.surface, Colors.black, 0.24)!
      : Color.lerp(scheme.surface, scheme.outlineVariant, 0.5)!;

  /// 对话框、菜单等最上层浮层的填充色。
  static Color overlay(ColorScheme scheme) => _isDark(scheme)
      ? Color.lerp(scheme.surfaceContainerHigh, scheme.primary, 0.04)!
      : Colors.white;

  /// 常规描边色：卡片边框、分隔线。
  static Color border(ColorScheme scheme) => _isDark(scheme)
      ? Color.lerp(
          scheme.outlineVariant,
          Colors.white,
          0.1,
        )!.withValues(alpha: 0.55)
      : scheme.outlineVariant.withValues(alpha: 0.9);

  /// 高光描边：卡片顶部内高光、悬停 / 聚焦边框。
  static Color highlightBorder(ColorScheme scheme) => _isDark(scheme)
      ? Color.lerp(scheme.outline, Colors.white, 0.45)!.withValues(alpha: 0.55)
      : Color.lerp(scheme.outlineVariant, Colors.white, 0.35)!;

  /// 悬停 / 选中的淡色填充。
  static Color hover(ColorScheme scheme) =>
      scheme.primary.withValues(alpha: _isDark(scheme) ? 0.16 : 0.08);

  /// 卡片投影：浅色柔和多层，深色克制但保留轮廓。
  static List<BoxShadow> cardShadow(Brightness brightness) {
    if (brightness == Brightness.dark) {
      return const <BoxShadow>[
        BoxShadow(
          color: Color(0x59000000),
          blurRadius: 16,
          offset: Offset(0, 6),
          spreadRadius: -4,
        ),
        BoxShadow(
          color: Color(0x33000000),
          blurRadius: 3,
          offset: Offset(0, 1),
        ),
      ];
    }
    return const <BoxShadow>[
      BoxShadow(
        color: Color(0x14101B2C),
        blurRadius: 18,
        offset: Offset(0, 8),
        spreadRadius: -6,
      ),
      BoxShadow(color: Color(0x0F101B2C), blurRadius: 6, offset: Offset(0, 2)),
      BoxShadow(color: Color(0x08000000), blurRadius: 1, offset: Offset(0, 1)),
    ];
  }

  /// 浮层（对话框、菜单）投影，比卡片更深、更远。
  static List<BoxShadow> overlayShadow(Brightness brightness) {
    if (brightness == Brightness.dark) {
      return const <BoxShadow>[
        BoxShadow(
          color: Color(0x99000000),
          blurRadius: 40,
          offset: Offset(0, 16),
          spreadRadius: -8,
        ),
        BoxShadow(
          color: Color(0x55000000),
          blurRadius: 12,
          offset: Offset(0, 4),
        ),
      ];
    }
    return const <BoxShadow>[
      BoxShadow(
        color: Color(0x26101B2C),
        blurRadius: 40,
        offset: Offset(0, 18),
        spreadRadius: -8,
      ),
      BoxShadow(color: Color(0x14101B2C), blurRadius: 12, offset: Offset(0, 4)),
      BoxShadow(color: Color(0x0A000000), blurRadius: 2, offset: Offset(0, 1)),
    ];
  }

  /// 卡片 / 面板的统一装饰：顶部内高光渐变 + 1px 描边 + 投影。
  static BoxDecoration card(
    ColorScheme scheme, {
    bool raised = false,
    double radius = AppRadii.lg,
  }) {
    final dark = _isDark(scheme);
    final fill = raised ? AppSurfaces.raised(scheme) : panel(scheme);
    final top = Color.lerp(fill, Colors.white, dark ? 0.06 : 0.45)!;
    return BoxDecoration(
      borderRadius: BorderRadius.circular(radius),
      border: Border.all(color: border(scheme), width: 1),
      gradient: LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: <Color>[top, fill],
        stops: const <double>[0, 0.32],
      ),
      boxShadow: cardShadow(scheme.brightness),
    );
  }
}
