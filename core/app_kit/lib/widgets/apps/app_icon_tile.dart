import 'package:lgroup_app_kit/core/app_colors.dart';
import 'package:lgroup_app_kit/core/design_tokens.dart';
import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';

/// 应用图标：优先渲染应用定义里上游官方提供的 `icon`（PNG / JPEG / WebP / SVG）。
///
/// 没有图标、地址不是 https 或加载失败时，回退到按应用 id 稳定取色的生成式
/// 色块 + 名称缩写：颜色来自 `AppColors.projectAccentPalette`（已有「按名称
/// 哈希稳定选取」的先例），缩写直接取应用名。灰显只作用在图标上，名称与状态
/// 仍保持可读。
class AppIconTile extends StatelessWidget {
  const AppIconTile({
    super.key,
    required this.appId,
    required this.name,
    this.iconUrl = '',
    this.dimmed = false,
    this.size = 56,
  });

  final String appId;
  final String name;

  /// 应用定义里的 `icon`：上游官方图标的 https 地址；空串走生成式兜底。
  final String iconUrl;

  /// 未订阅 / 未安装 / 不兼容时置灰。
  final bool dimmed;
  final double size;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final content = _buildIcon(context);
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
                child: content,
              ),
            )
          : content,
    );
  }

  Widget _buildIcon(BuildContext context) {
    final url = iconUrl.trim();
    if (url.startsWith('https://')) {
      final fallback = _buildGeneratedTile(context);
      if (url.toLowerCase().endsWith('.svg')) {
        return SvgPicture.network(
          url,
          width: size,
          height: size,
          fit: BoxFit.contain,
          placeholderBuilder: (_) => fallback,
          errorBuilder: (_, _, _) => fallback,
        );
      }
      return Image.network(
        url,
        width: size,
        height: size,
        fit: BoxFit.contain,
        errorBuilder: (_, _, _) => fallback,
        loadingBuilder: (context, child, progress) =>
            progress == null ? child : fallback,
      );
    }
    return _buildGeneratedTile(context);
  }

  Widget _buildGeneratedTile(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final palette = AppColors.projectAccentPalette;
    final accent = palette[appId.hashCode.abs() % palette.length];
    return Container(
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
