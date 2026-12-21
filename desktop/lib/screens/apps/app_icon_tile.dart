import 'package:dobuilder_app_kit/core/app_colors.dart';
import 'package:dobuilder_app_kit/core/design_tokens.dart';
import 'package:flutter/material.dart';

/// 应用图标：按应用 id 稳定取色的生成式色块 + 名称缩写。
///
/// 应用定义还没有 `icon` 字段，这里不引入第二份目录：颜色来自
/// `AppColors.projectAccentPalette`（已有「按名称哈希稳定选取」的先例），
/// 缩写直接取应用名。灰显只作用在图标上，名称与状态仍保持可读。
class AppIconTile extends StatelessWidget {
  const AppIconTile({
    super.key,
    required this.appId,
    required this.name,
    this.dimmed = false,
    this.size = 56,
  });

  final String appId;
  final String name;

  /// 未订阅 / 未安装 / 不兼容时置灰。
  final bool dimmed;
  final double size;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final palette = AppColors.projectAccentPalette;
    final accent = palette[appId.hashCode.abs() % palette.length];
    final tile = Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: <Color>[accent, accent.withValues(alpha: 0.72)],
        ),
        borderRadius: BorderRadius.circular(AppRadii.lg),
        border: Border.all(color: scheme.surfaceContainerHighest),
      ),
      alignment: Alignment.center,
      child: Text(
        appIconAbbreviation(name),
        maxLines: 1,
        style: TextStyle(
          fontSize: AppTextSizes.heading,
          fontWeight: FontWeight.w700,
          color: AppColors.onAccent(scheme),
        ),
      ),
    );
    return Semantics(
      label: '$name 图标',
      image: true,
      child: dimmed
          ? Opacity(
              opacity: 0.5,
              child: ColorFiltered(
                colorFilter: ColorFilter.mode(
                  scheme.onSurfaceVariant.withValues(alpha: 0.55),
                  BlendMode.saturation,
                ),
                child: tile,
              ),
            )
          : tile,
    );
  }
}

/// 取名称缩写：拉丁字母取前两位大写，CJK 取首字。
String appIconAbbreviation(String name) {
  final trimmed = name.trim();
  if (trimmed.isEmpty) {
    return '?';
  }
  final first = trimmed.runes.first;
  if (first > 0x2E80) {
    return String.fromCharCode(first);
  }
  final letters = trimmed.replaceAll(RegExp('[^A-Za-z0-9]'), '');
  if (letters.isEmpty) {
    return String.fromCharCode(first).toUpperCase();
  }
  final head = letters.length >= 2 ? letters.substring(0, 2) : letters;
  return head.toUpperCase();
}
