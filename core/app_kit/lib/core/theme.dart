import 'package:flutter/material.dart';

import 'app_colors.dart';
import 'app_surfaces.dart';
import 'design_tokens.dart';

/// 构建全局主题。
///
/// 在 [ColorScheme.fromSeed] 之上显式调整表面层级与主色，避免默认灰暗结果；
/// 卡片、对话框、按钮、输入框等统一接到 [AppSurfaces] 的层级与描边体系。
ThemeData buildAppTheme(Brightness brightness) {
  final scheme = _buildScheme(brightness);
  final dark = brightness == Brightness.dark;
  final shadowColor = dark ? const Color(0x66000000) : const Color(0x1F101B2C);
  final base = ThemeData(
    useMaterial3: true,
    colorScheme: scheme,
    fontFamily: AppFonts.family,
    fontFamilyFallback: AppFonts.fallback,
    visualDensity: VisualDensity.standard,
  );

  return base.copyWith(
    scaffoldBackgroundColor: scheme.surface,
    textTheme: _appTextTheme(base.textTheme),
    dividerTheme: DividerThemeData(
      color: AppSurfaces.border(scheme),
      thickness: 1,
      space: 1,
    ),
    appBarTheme: AppBarTheme(
      backgroundColor: scheme.surface,
      foregroundColor: scheme.onSurface,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      scrolledUnderElevation: 0.5,
      shadowColor: shadowColor,
      titleTextStyle: TextStyle(
        fontFamily: AppFonts.family,
        fontFamilyFallback: AppFonts.fallback,
        fontSize: AppTextSizes.titleLarge,
        fontWeight: FontWeight.w600,
        color: scheme.onSurface,
      ),
    ),
    cardTheme: CardThemeData(
      color: AppSurfaces.panel(scheme),
      surfaceTintColor: Colors.transparent,
      elevation: dark ? 1 : 2,
      shadowColor: shadowColor,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppRadii.lg),
        side: BorderSide(color: AppSurfaces.border(scheme), width: 1),
      ),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: AppSurfaces.overlay(scheme),
      surfaceTintColor: Colors.transparent,
      elevation: dark ? 8 : 10,
      shadowColor: shadowColor,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppRadii.lg),
        side: BorderSide(
          color: AppSurfaces.highlightBorder(scheme).withValues(alpha: 0.6),
        ),
      ),
      titleTextStyle: TextStyle(
        fontFamily: AppFonts.family,
        fontFamilyFallback: AppFonts.fallback,
        fontSize: AppTextSizes.heading,
        fontWeight: FontWeight.w600,
        color: scheme.onSurface,
      ),
    ),
    popupMenuTheme: PopupMenuThemeData(
      color: AppSurfaces.overlay(scheme),
      surfaceTintColor: Colors.transparent,
      elevation: 8,
      shadowColor: shadowColor,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppRadii.md),
        side: BorderSide(color: AppSurfaces.border(scheme)),
      ),
      textStyle: TextStyle(
        fontFamily: AppFonts.family,
        fontFamilyFallback: AppFonts.fallback,
        fontSize: AppTextSizes.bodyLarge,
        color: scheme.onSurface,
      ),
      menuPadding: const EdgeInsets.symmetric(vertical: AppSpacing.xs),
    ),
    menuTheme: MenuThemeData(
      style: MenuStyle(
        backgroundColor: WidgetStatePropertyAll<Color>(
          AppSurfaces.overlay(scheme),
        ),
        surfaceTintColor: const WidgetStatePropertyAll<Color>(
          Colors.transparent,
        ),
        shadowColor: WidgetStatePropertyAll<Color>(shadowColor),
        elevation: const WidgetStatePropertyAll<double>(8),
        shape: WidgetStatePropertyAll<OutlinedBorder>(
          RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(AppRadii.md),
            side: BorderSide(color: AppSurfaces.border(scheme)),
          ),
        ),
      ),
    ),
    chipTheme: ChipThemeData(
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppRadii.sm),
      ),
      labelStyle: TextStyle(
        fontFamily: AppFonts.family,
        fontFamilyFallback: AppFonts.fallback,
        fontSize: AppTextSizes.small,
      ),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: AppSurfaces.inset(scheme),
      contentPadding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.lg,
        vertical: AppSpacing.lg,
      ),
      hintStyle: TextStyle(
        color: scheme.onSurfaceVariant.withValues(alpha: 0.65),
      ),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(AppRadii.md),
        borderSide: BorderSide(color: AppSurfaces.border(scheme)),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(AppRadii.md),
        borderSide: BorderSide(color: AppSurfaces.border(scheme)),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(AppRadii.md),
        borderSide: BorderSide(color: scheme.primary, width: 1.8),
      ),
      errorBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(AppRadii.md),
        borderSide: BorderSide(color: scheme.error),
      ),
      focusedErrorBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(AppRadii.md),
        borderSide: BorderSide(color: scheme.error, width: 1.8),
      ),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: ButtonStyle(
        padding: const WidgetStatePropertyAll<EdgeInsetsGeometry>(
          EdgeInsets.symmetric(
            horizontal: AppSpacing.xl,
            vertical: AppSpacing.lg,
          ),
        ),
        textStyle: WidgetStatePropertyAll<TextStyle>(
          _controlTextStyle(AppTextSizes.title),
        ),
        shape: WidgetStatePropertyAll<OutlinedBorder>(
          RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(AppRadii.md),
          ),
        ),
        foregroundColor: WidgetStateProperty.resolveWith<Color?>((states) {
          if (states.contains(WidgetState.disabled)) {
            return scheme.onSurface.withValues(alpha: 0.38);
          }
          return scheme.onPrimary;
        }),
        backgroundColor: WidgetStateProperty.resolveWith<Color?>((states) {
          if (states.contains(WidgetState.disabled)) {
            return scheme.onSurface.withValues(alpha: 0.12);
          }
          if (states.contains(WidgetState.pressed)) {
            return Color.lerp(scheme.primary, Colors.black, 0.12);
          }
          if (states.contains(WidgetState.hovered)) {
            return Color.lerp(scheme.primary, Colors.white, 0.08);
          }
          return scheme.primary;
        }),
        overlayColor: WidgetStateProperty.resolveWith<Color?>((states) {
          if (states.contains(WidgetState.pressed)) {
            return scheme.onPrimary.withValues(alpha: 0.18);
          }
          if (states.contains(WidgetState.hovered)) {
            return scheme.onPrimary.withValues(alpha: 0.1);
          }
          return null;
        }),
        elevation: WidgetStateProperty.resolveWith<double?>((states) {
          if (states.contains(WidgetState.disabled) ||
              states.contains(WidgetState.pressed)) {
            return 0;
          }
          if (states.contains(WidgetState.hovered)) {
            return 3;
          }
          return 1.5;
        }),
        shadowColor: WidgetStatePropertyAll<Color>(
          scheme.primary.withValues(alpha: 0.35),
        ),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: ButtonStyle(
        textStyle: WidgetStatePropertyAll<TextStyle>(
          _controlTextStyle(AppTextSizes.title),
        ),
        shape: WidgetStatePropertyAll<OutlinedBorder>(
          RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(AppRadii.md),
          ),
        ),
        foregroundColor: WidgetStateProperty.resolveWith<Color?>((states) {
          if (states.contains(WidgetState.disabled)) {
            return scheme.onSurface.withValues(alpha: 0.38);
          }
          return scheme.onSurface;
        }),
        backgroundColor: WidgetStateProperty.resolveWith<Color?>((states) {
          if (states.contains(WidgetState.disabled)) {
            return null;
          }
          if (states.contains(WidgetState.pressed)) {
            return scheme.primary.withValues(alpha: dark ? 0.22 : 0.12);
          }
          if (states.contains(WidgetState.hovered)) {
            return AppSurfaces.hover(scheme);
          }
          return null;
        }),
        overlayColor: WidgetStateProperty.resolveWith<Color?>((states) {
          if (states.contains(WidgetState.pressed)) {
            return scheme.primary.withValues(alpha: 0.16);
          }
          if (states.contains(WidgetState.hovered)) {
            return scheme.primary.withValues(alpha: 0.08);
          }
          return null;
        }),
        side: WidgetStateProperty.resolveWith<BorderSide?>((states) {
          if (states.contains(WidgetState.disabled)) {
            return BorderSide(
              color: AppSurfaces.border(scheme).withValues(alpha: 0.4),
            );
          }
          if (states.contains(WidgetState.focused)) {
            return BorderSide(color: scheme.primary, width: 1.4);
          }
          if (states.contains(WidgetState.hovered) ||
              states.contains(WidgetState.pressed)) {
            return BorderSide(
              color: AppSurfaces.highlightBorder(scheme),
              width: 1,
            );
          }
          return BorderSide(color: AppSurfaces.border(scheme), width: 1);
        }),
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: ButtonStyle(
        padding: const WidgetStatePropertyAll<EdgeInsetsGeometry>(
          EdgeInsets.symmetric(
            horizontal: AppSpacing.lg,
            vertical: AppSpacing.md,
          ),
        ),
        textStyle: WidgetStatePropertyAll<TextStyle>(
          _controlTextStyle(AppTextSizes.bodyLarge),
        ),
        shape: WidgetStatePropertyAll<OutlinedBorder>(
          RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(AppRadii.md),
          ),
        ),
        foregroundColor: WidgetStateProperty.resolveWith<Color?>((states) {
          if (states.contains(WidgetState.disabled)) {
            return scheme.onSurface.withValues(alpha: 0.38);
          }
          return scheme.primary;
        }),
        overlayColor: WidgetStateProperty.resolveWith<Color?>((states) {
          if (states.contains(WidgetState.pressed)) {
            return scheme.primary.withValues(alpha: 0.16);
          }
          if (states.contains(WidgetState.hovered)) {
            return AppSurfaces.hover(scheme);
          }
          return null;
        }),
      ),
    ),
    iconButtonTheme: IconButtonThemeData(
      style: ButtonStyle(
        shape: WidgetStatePropertyAll<OutlinedBorder>(
          RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(AppRadii.md),
          ),
        ),
        foregroundColor: WidgetStateProperty.resolveWith<Color?>((states) {
          if (states.contains(WidgetState.disabled)) {
            return scheme.onSurface.withValues(alpha: 0.38);
          }
          if (states.contains(WidgetState.selected)) {
            return scheme.primary;
          }
          return scheme.onSurfaceVariant;
        }),
        overlayColor: WidgetStateProperty.resolveWith<Color?>((states) {
          if (states.contains(WidgetState.pressed)) {
            return scheme.primary.withValues(alpha: 0.18);
          }
          if (states.contains(WidgetState.hovered)) {
            return AppSurfaces.hover(scheme);
          }
          return null;
        }),
      ),
    ),
    segmentedButtonTheme: SegmentedButtonThemeData(
      style: ButtonStyle(
        shape: WidgetStatePropertyAll<OutlinedBorder>(
          RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(AppRadii.md),
          ),
        ),
        side: WidgetStateProperty.resolveWith<BorderSide?>((states) {
          return BorderSide(color: AppSurfaces.border(scheme), width: 1);
        }),
        backgroundColor: WidgetStateProperty.resolveWith<Color?>((states) {
          if (states.contains(WidgetState.selected)) {
            return scheme.primary.withValues(alpha: dark ? 0.2 : 0.12);
          }
          if (states.contains(WidgetState.hovered)) {
            return AppSurfaces.hover(scheme);
          }
          return AppSurfaces.panel(scheme);
        }),
        foregroundColor: WidgetStateProperty.resolveWith<Color?>((states) {
          if (states.contains(WidgetState.disabled)) {
            return scheme.onSurface.withValues(alpha: 0.38);
          }
          if (states.contains(WidgetState.selected)) {
            return scheme.primary;
          }
          return scheme.onSurfaceVariant;
        }),
        overlayColor: WidgetStateProperty.resolveWith<Color?>((states) {
          if (states.contains(WidgetState.pressed)) {
            return scheme.primary.withValues(alpha: 0.16);
          }
          if (states.contains(WidgetState.hovered)) {
            return AppSurfaces.hover(scheme);
          }
          return null;
        }),
      ),
    ),
    scrollbarTheme: ScrollbarThemeData(
      thickness: WidgetStateProperty.resolveWith<double?>((states) {
        if (states.contains(WidgetState.hovered) ||
            states.contains(WidgetState.dragged)) {
          return 7;
        }
        return 5;
      }),
      radius: const Radius.circular(3),
      thumbColor: WidgetStateProperty.resolveWith<Color?>((states) {
        final base = scheme.onSurfaceVariant;
        if (states.contains(WidgetState.dragged)) {
          return base.withValues(alpha: 0.55);
        }
        if (states.contains(WidgetState.hovered)) {
          return base.withValues(alpha: 0.42);
        }
        return base.withValues(alpha: 0.28);
      }),
      trackColor: const WidgetStatePropertyAll<Color>(Colors.transparent),
    ),
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppRadii.sm),
      ),
      insetPadding: const EdgeInsets.all(AppSpacing.xl),
    ),
    tooltipTheme: TooltipThemeData(
      waitDuration: const Duration(milliseconds: 400),
      decoration: BoxDecoration(
        color: scheme.inverseSurface,
        borderRadius: BorderRadius.circular(AppRadii.sm),
        border: Border.all(
          color: AppSurfaces.highlightBorder(scheme).withValues(alpha: 0.25),
        ),
      ),
      textStyle: TextStyle(
        color: scheme.onInverseSurface,
        fontSize: AppTextSizes.small,
      ),
    ),
  );
}

/// 在种子色基础上显式校正主色与表面层级，确保浅色清爽、深色微带蓝且层次分明。
ColorScheme _buildScheme(Brightness brightness) {
  final seeded = ColorScheme.fromSeed(
    seedColor: AppColors.seed,
    brightness: brightness,
  );
  if (brightness == Brightness.dark) {
    return seeded.copyWith(
      primary: const Color(0xFF6FA9FF),
      onPrimary: const Color(0xFF061A33),
      primaryContainer: const Color(0xFF1C3B63),
      onPrimaryContainer: const Color(0xFFD4E4FF),
      secondary: const Color(0xFF9DB7D9),
      surface: const Color(0xFF11161D),
      onSurface: const Color(0xFFE6EBF3),
      onSurfaceVariant: const Color(0xFFA9B4C5),
      surfaceContainerLowest: const Color(0xFF0C1016),
      surfaceContainerLow: const Color(0xFF161C24),
      surfaceContainer: const Color(0xFF1A212B),
      surfaceContainerHigh: const Color(0xFF212A36),
      surfaceContainerHighest: const Color(0xFF2A3442),
      outline: const Color(0xFF3D495C),
      outlineVariant: const Color(0xFF2B3444),
    );
  }
  return seeded.copyWith(
    primary: const Color(0xFF2563EB),
    onPrimary: Colors.white,
    primaryContainer: const Color(0xFFD9E6FF),
    onPrimaryContainer: const Color(0xFF0B2A63),
    secondary: const Color(0xFF46648F),
    surface: const Color(0xFFF4F6FA),
    onSurface: const Color(0xFF151A22),
    onSurfaceVariant: const Color(0xFF4C5768),
    surfaceContainerLowest: const Color(0xFFFFFFFF),
    surfaceContainerLow: const Color(0xFFFCFDFF),
    surfaceContainer: const Color(0xFFF0F3F8),
    surfaceContainerHigh: const Color(0xFFE8EDF5),
    surfaceContainerHighest: const Color(0xFFE0E7F0),
    outline: const Color(0xFFA9B4C4),
    outlineVariant: const Color(0xFFD9E1EC),
  );
}

TextStyle _controlTextStyle(double fontSize) {
  return TextStyle(
    fontFamily: AppFonts.family,
    fontFamilyFallback: AppFonts.fallback,
    fontSize: fontSize,
    fontWeight: FontWeight.w600,
  );
}

/// 把 Material 默认文字样式也接到统一字号阶梯上，未显式设字号的文字同样可控。
TextTheme _appTextTheme(TextTheme base) {
  return base.copyWith(
    displayLarge: base.displayLarge?.copyWith(fontSize: AppTextSizes.displayXl),
    displayMedium: base.displayMedium?.copyWith(
      fontSize: AppTextSizes.displayLarge,
    ),
    displaySmall: base.displaySmall?.copyWith(fontSize: AppTextSizes.display),
    headlineLarge: base.headlineLarge?.copyWith(
      fontSize: AppTextSizes.displayLarge,
    ),
    headlineMedium: base.headlineMedium?.copyWith(
      fontSize: AppTextSizes.display,
    ),
    headlineSmall: base.headlineSmall?.copyWith(
      fontSize: AppTextSizes.headline,
    ),
    titleLarge: base.titleLarge?.copyWith(fontSize: AppTextSizes.heading),
    titleMedium: base.titleMedium?.copyWith(fontSize: AppTextSizes.titleLarge),
    titleSmall: base.titleSmall?.copyWith(fontSize: AppTextSizes.title),
    bodyLarge: base.bodyLarge?.copyWith(fontSize: AppTextSizes.bodyLarge),
    bodyMedium: base.bodyMedium?.copyWith(fontSize: AppTextSizes.body),
    bodySmall: base.bodySmall?.copyWith(fontSize: AppTextSizes.small),
    labelLarge: base.labelLarge?.copyWith(fontSize: AppTextSizes.bodyLarge),
    labelMedium: base.labelMedium?.copyWith(fontSize: AppTextSizes.small),
    labelSmall: base.labelSmall?.copyWith(fontSize: AppTextSizes.caption),
  );
}
