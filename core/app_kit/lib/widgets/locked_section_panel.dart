import 'package:flutter/material.dart';

import '../core/design_tokens.dart';
import 'pane_chrome.dart';

/// 需要解锁才能查看的分区占位：图标 + 标题 + 说明 + 解锁按钮。
class LockedSectionPanel extends StatelessWidget {
  const LockedSectionPanel({
    super.key,
    required this.icon,
    required this.title,
    required this.message,
    this.onUnlock,
    this.actionLabel = '解锁',
  });

  final IconData icon;
  final String title;
  final String message;

  /// 为空时不显示操作按钮。
  final VoidCallback? onUnlock;

  /// 操作按钮文案：保险箱是「解锁」，账号门禁是「登录账号」。
  final String actionLabel;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Stack(
      children: [
        Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 390),
            child: Padding(
              padding: const EdgeInsets.all(28),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 58,
                    height: 58,
                    decoration: BoxDecoration(
                      color: scheme.primary.withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    alignment: Alignment.center,
                    child: Icon(icon, size: 27, color: scheme.primary),
                  ),
                  const SizedBox(height: 18),
                  Text(
                    title,
                    style: TextStyle(
                      fontSize: AppTextSizes.heading,
                      fontWeight: FontWeight.w700,
                      color: scheme.onSurface,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    message,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: AppTextSizes.body,
                      height: 1.6,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 20),
                  FilledButton.icon(
                    onPressed: onUnlock,
                    icon: const Icon(Icons.lock_open_rounded, size: 18),
                    label: Text(actionLabel),
                  ),
                ],
              ),
            ),
          ),
        ),
        const Positioned(top: 8, right: 8, child: PaneHostActionButtons()),
      ],
    );
  }
}
