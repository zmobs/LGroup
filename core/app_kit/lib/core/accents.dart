import 'package:flutter/material.dart';

import 'app_colors.dart';

Color accentColorFor(String seed, ColorScheme scheme) {
  final trimmed = seed.trim();
  if (trimmed.isEmpty) {
    return scheme.primary;
  }
  var hash = 0;
  for (final unit in trimmed.codeUnits) {
    hash = (hash * 31 + unit) & 0x7fffffff;
  }
  return AppColors.projectAccentPalette[hash %
      AppColors.projectAccentPalette.length];
}

String initialFor(String text) {
  final trimmed = text.trim();
  if (trimmed.isEmpty) {
    return '#';
  }
  return trimmed.substring(0, 1).toUpperCase();
}
