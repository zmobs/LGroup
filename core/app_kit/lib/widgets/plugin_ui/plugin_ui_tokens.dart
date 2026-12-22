import 'package:flutter/material.dart';

import '../../core/app_colors.dart';
import '../../core/design_tokens.dart';

/// 把 UI 声明里的样式 token 映射到应用设计 token。
///
/// 插件不能写颜色/字号/像素；这里只认白名单 token，未知值走默认。
double pluginGap(String? token) {
  return switch (token) {
    'xs' => AppSpacing.xs,
    'sm' => AppSpacing.sm,
    'md' => AppSpacing.md,
    'lg' => AppSpacing.lg,
    'xl' => AppSpacing.xl,
    _ => AppSpacing.md,
  };
}

double pluginPadding(String? token) {
  return switch (token) {
    'none' => 0,
    'sm' => AppSpacing.sm,
    'md' => AppSpacing.md,
    'lg' => AppSpacing.lg,
    _ => AppSpacing.md,
  };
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
/// 只接受六位 RGB，不开放透明度：插件配色不应该能写出让文字不可读的值。
Color? pluginHexColor(Object? value) {
  if (value is! String) {
    return null;
  }
  final text = value.trim().replaceFirst('#', '');
  if (text.length != 6) {
    return null;
  }
  final rgb = int.tryParse(text, radix: 16);
  if (rgb == null) {
    return null;
  }
  return Color(0xFF000000 | rgb);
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
