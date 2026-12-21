import 'package:flutter/material.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';

import '../core/design_tokens.dart';

/// 应用使用说明的统一渲染入口。
///
/// 应用页与应用中心共用同一份 Markdown，避免两处文案漂移。说明由应用定义
/// 提供；空串时不渲染任何内容。
class AppInstructionsView extends StatelessWidget {
  const AppInstructionsView({
    super.key,
    required this.markdown,
    this.padding = EdgeInsets.zero,
    this.maxHeight,
  });

  final String markdown;
  final EdgeInsets padding;
  final double? maxHeight;

  @override
  Widget build(BuildContext context) {
    final text = markdown.trim();
    if (text.isEmpty) {
      return const SizedBox.shrink();
    }
    final scheme = Theme.of(context).colorScheme;
    final content = Markdown(
      data: text,
      selectable: true,
      noScroll: true,
      padding: padding,
      styleSheet: MarkdownStyleSheet(
        p: TextStyle(
          fontSize: AppTextSizes.small,
          height: 1.6,
          color: scheme.onSurfaceVariant,
        ),
        h1: TextStyle(
          fontSize: AppTextSizes.titleLarge,
          fontWeight: FontWeight.w700,
          color: scheme.onSurface,
        ),
        h2: TextStyle(
          fontSize: AppTextSizes.bodyLarge,
          fontWeight: FontWeight.w700,
          color: scheme.onSurface,
        ),
        h3: TextStyle(
          fontSize: AppTextSizes.body,
          fontWeight: FontWeight.w600,
          color: scheme.onSurface,
        ),
        listBullet: TextStyle(
          fontSize: AppTextSizes.small,
          color: scheme.onSurfaceVariant,
        ),
        code: TextStyle(
          fontSize: AppTextSizes.small,
          color: scheme.primary,
          backgroundColor: scheme.primary.withValues(alpha: 0.08),
        ),
        blockquoteDecoration: BoxDecoration(
          color: scheme.surfaceContainerHigh,
          borderRadius: BorderRadius.circular(AppRadii.sm),
        ),
      ),
    );
    if (maxHeight == null) {
      return content;
    }
    return ConstrainedBox(
      constraints: BoxConstraints(maxHeight: maxHeight!),
      child: SingleChildScrollView(child: content),
    );
  }
}
