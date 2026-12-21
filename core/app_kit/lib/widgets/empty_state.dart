import 'package:flutter/material.dart';

import '../core/design_tokens.dart';

/// 空状态：页面或面板在「没有数据」时展示的统一形态。
///
/// [compact] 用于弹窗、卡片这类空间有限的地方（图标与间距收紧）；
/// [message] 传空串时不渲染说明文字。
class EmptyState extends StatelessWidget {
  const EmptyState({
    super.key,
    required this.icon,
    required this.title,
    required this.message,
    this.action,
    this.compact = false,
  });

  final IconData icon;
  final String title;
  final String message;
  final Widget? action;

  /// 紧凑模式：图标与留白收紧，给弹窗、卡片内的空态用。
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final boxSize = compact ? 44.0 : 76.0;
    final iconSize = compact ? 22.0 : 32.0;

    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 380),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: boxSize,
              height: boxSize,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: scheme.primary.withValues(alpha: 0.08),
              ),
              child: Icon(
                icon,
                size: iconSize,
                color: scheme.primary.withValues(alpha: 0.8),
              ),
            ),
            SizedBox(height: compact ? 10 : 18),
            Text(
              title,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: compact
                    ? AppTextSizes.titleLarge
                    : AppTextSizes.heading,
                fontWeight: FontWeight.w700,
                color: scheme.onSurface,
              ),
            ),
            if (message.isNotEmpty) ...[
              SizedBox(height: compact ? 4 : 8),
              Text(
                message,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: compact
                      ? AppTextSizes.body
                      : AppTextSizes.bodyLarge,
                  height: 1.6,
                  color: scheme.onSurfaceVariant.withValues(alpha: 0.8),
                ),
              ),
            ],
            if (action != null) ...[const SizedBox(height: 20), action!],
          ],
        ),
      ),
    );
  }
}
