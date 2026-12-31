import 'package:flutter/material.dart';

import '../../core/app_colors.dart';
import '../../core/design_tokens.dart';

/// 把 UI 声明里的样式 token 映射到应用设计 token。
///
/// 插件不能写颜色/字号/像素；这里只认白名单 token，未知值走默认。
///
/// **默认间距是 `md`（12px）**：没写 `gap` 的 `row` / `column` / `section`
/// 仍按 12px 排布（官方插件包与第三方包都依赖这个默认值）。紧凑卡片里
/// 每一处间距都要算进高度预算，插件应显式写更小的 `gap`。
double pluginGap(String? token) {
  return switch (token) {
    'none' => 0,
    'xs' => AppSpacing.xs,
    'sm' => AppSpacing.sm,
    'md' => AppSpacing.md,
    'lg' => AppSpacing.lg,
    'xl' => AppSpacing.xl,
    _ => AppSpacing.md,
  };
}

double pluginPadding(String? token) => pluginGap(token);

/// 把 DSL 里的 `gap` 值折成像素：数值（0–96）按 dp、token 走 [pluginGap]，
/// 其他值走 [fallback] 对应的默认间距。
double pluginGapValue(Object? value, {String fallback = 'md'}) {
  if (value is num) {
    return value.toDouble().clamp(0, 96).toDouble();
  }
  if (value is String) {
    return pluginGap(value);
  }
  return pluginGap(fallback);
}

double pluginTextSize(String? token) {
  return switch (token) {
    'small' => AppTextSizes.small,
    'title' => AppTextSizes.title,
    'large' => AppTextSizes.headline,
    _ => AppTextSizes.body,
  };
}

FontWeight pluginWeight(String? token) {
  return switch (token) {
    'medium' => FontWeight.w500,
    'bold' => FontWeight.w700,
    _ => FontWeight.w400,
  };
}

CrossAxisAlignment pluginCrossAlign(String? token) {
  return switch (token) {
    'center' => CrossAxisAlignment.center,
    'end' => CrossAxisAlignment.end,
    'stretch' => CrossAxisAlignment.stretch,
    _ => CrossAxisAlignment.start,
  };
}

MainAxisAlignment pluginMainAlign(String? token) {
  return switch (token) {
    'center' => MainAxisAlignment.center,
    'end' => MainAxisAlignment.end,
    'spaceBetween' => MainAxisAlignment.spaceBetween,
    _ => MainAxisAlignment.start,
  };
}

Color pluginToneColor(BuildContext context, String? tone) {
  final scheme = Theme.of(context).colorScheme;
  return switch (tone) {
    'primary' => scheme.primary,
    'normal' => scheme.primary,
    'error' => AppColors.danger(scheme),
    'success' => AppColors.success(scheme),
    'warning' => AppColors.warning(scheme),
    'unavailable' => scheme.onSurfaceVariant,
    _ => scheme.onSurfaceVariant,
  };
}

/// 解析插件给的 `#RRGGBB` / `RRGGBB` 颜色；非法返回 null 由调用方回退 tone。
///
/// 支持六位 RGB 与八位 RGBA（`#RRGGBBAA`）：卡片底色经常需要在宿主表面上
/// 叠一层半透明强调色，只给不透明色时插件只能自己猜一个底色去混，结果就是
/// 卡片底和真实表面对不上（看起来很亮/很突兀）。
Color? pluginHexColor(Object? value) {
  if (value is! String) {
    return null;
  }
  final text = value.trim().replaceFirst('#', '');
  if (text.length != 6 && text.length != 8) {
    return null;
  }
  final rgb = int.tryParse(text.substring(0, 6), radix: 16);
  if (rgb == null) {
    return null;
  }
  if (text.length == 6) {
    return Color(0xFF000000 | rgb);
  }
  final alpha = int.tryParse(text.substring(6, 8), radix: 16);
  if (alpha == null) {
    return null;
  }
  return Color((alpha << 24) | rgb);
}

/// 把宿主颜色写成插件可用的 `#RRGGBB` 字面量。
String pluginHexString(Color color) {
  final argb = color.toARGB32();
  final rgb = argb & 0x00FFFFFF;
  return '#${rgb.toRadixString(16).padLeft(6, '0').toUpperCase()}';
}

/// 自然宽度组件：在 `row` 里按自身尺寸排布，不参与剩余空间分配。
///
/// 这类组件（按钮、状态行、图片、占位）尺寸由自身内容决定，套一层弹性
/// 约束会让它们被塞进半区——尾部图标按钮会跑到卡片正中，正文被挤成半宽。
const Set<String> kPluginNaturalWidthComponents = <String>{
  'button',
  'status',
  'image',
  'spacer',
};

/// 宿主的表面语义色，注入 `env` 供插件按真实底色调色。
///
/// 插件以前只能假定底色（写死 `#FFFFFF` / `#16181D`），与宿主真实的
/// Material 3 表面并不一致；把真实值给出去，插件就不必再猜。
Map<String, Object?> pluginThemeEnv(BuildContext context) {
  final scheme = Theme.of(context).colorScheme;
  return <String, Object?>{
    'brightness': scheme.brightness == Brightness.dark ? 'dark' : 'light',
    'surface': pluginHexString(scheme.surface),
    'surfaceContainerLow': pluginHexString(scheme.surfaceContainerLow),
    'surfaceContainer': pluginHexString(scheme.surfaceContainer),
    'onSurface': pluginHexString(scheme.onSurface),
    'onSurfaceVariant': pluginHexString(scheme.onSurfaceVariant),
  };
}

IconData pluginStatusIcon(String? name) {
  return switch (name) {
    'success' => Icons.check_circle_outline_rounded,
    'warning' => Icons.warning_amber_rounded,
    'error' => Icons.error_outline_rounded,
    _ => Icons.info_outline_rounded,
  };
}

/// 通用动作图标；未识别的 token 回退到「更多」，避免按钮空白。
IconData pluginActionIcon(String? name) {
  return switch (name) {
    'add' => Icons.add_rounded,
    'check' => Icons.check_rounded,
    'close' => Icons.close_rounded,
    'delete' => Icons.delete_outline_rounded,
    'edit' => Icons.edit_outlined,
    'next' => Icons.skip_next_rounded,
    'open' => Icons.open_in_new_rounded,
    'pause' => Icons.pause_rounded,
    'play' => Icons.play_arrow_rounded,
    'previous' => Icons.skip_previous_rounded,
    'refresh' => Icons.refresh_rounded,
    'search' => Icons.search_rounded,
    'settings' => Icons.settings_outlined,
    'stop' => Icons.stop_rounded,
    _ => Icons.more_horiz_rounded,
  };
}
