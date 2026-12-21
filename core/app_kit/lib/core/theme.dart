import 'package:flutter/material.dart';

import 'app_colors.dart';
import 'design_tokens.dart';

ThemeData buildAppTheme(Brightness brightness) {
  final scheme = ColorScheme.fromSeed(
    seedColor: AppColors.seed,
    brightness: brightness,
  );
  final base = ThemeData(
    useMaterial3: true,
    colorScheme: scheme,
    fontFamily: AppFonts.family,
    visualDensity: VisualDensity.standard,
  );

  return base.copyWith(
    scaffoldBackgroundColor: scheme.surface,
    textTheme: _appTextTheme(base.textTheme),
    dividerTheme: DividerThemeData(
      color: scheme.outlineVariant.withValues(alpha: 0.45),
      thickness: 1,
      space: 1,
    ),
    cardTheme: CardThemeData(
      color: scheme.surfaceContainerLow,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppRadii.md),
        side: BorderSide(color: scheme.outlineVariant.withValues(alpha: 0.4)),
      ),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: scheme.surface,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppRadii.lg),
      ),
      titleTextStyle: TextStyle(
        fontSize: AppTextSizes.heading,
        fontWeight: FontWeight.w600,
        color: scheme.onSurface,
      ),
    ),
    chipTheme: ChipThemeData(
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppRadii.sm),
      ),
      labelStyle: TextStyle(fontSize: AppTextSizes.small),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: scheme.surfaceContainerHighest.withValues(alpha: 0.35),
      contentPadding: EdgeInsets.symmetric(
        horizontal: AppSpacing.lg,
        vertical: AppSpacing.lg,
      ),
      hintStyle: TextStyle(
        color: scheme.onSurfaceVariant.withValues(alpha: 0.65),
      ),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(AppRadii.sm),
        borderSide: BorderSide.none,
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(AppRadii.sm),
        borderSide: BorderSide.none,
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(AppRadii.sm),
        borderSide: BorderSide(color: scheme.primary, width: 1.4),
      ),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        padding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.xl,
          vertical: AppSpacing.lg,
        ),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppRadii.sm),
        ),
        textStyle: const TextStyle(
          fontSize: AppTextSizes.title,
          fontWeight: FontWeight.w600,
        ),
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        padding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.lg,
          vertical: AppSpacing.md,
        ),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppRadii.xs),
        ),
        textStyle: const TextStyle(
          fontSize: AppTextSizes.bodyLarge,
          fontWeight: FontWeight.w600,
        ),
      ),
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
        borderRadius: BorderRadius.circular(AppRadii.xs),
      ),
      textStyle: TextStyle(
        color: scheme.onInverseSurface,
        fontSize: AppTextSizes.small,
      ),
    ),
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
