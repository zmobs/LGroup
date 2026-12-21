import 'dart:async';

import 'package:flutter/material.dart';

import '../../../../core/design_tokens.dart';
import '../../domain/attention_event.dart';

/// 条件提醒的阻塞确认弹窗。
///
/// 只能用「知道了」或「复位」关闭，点击遮罩和返回键都不能绕过，确保提醒
/// 真正占用过用户注意力。两个按钮都会把规则状态推进到 acknowledged。
Future<void> showAttentionConfirmDialog(
  BuildContext context, {
  required AttentionEvent event,
  required Future<void> Function() onAcknowledge,
}) {
  return showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (dialogContext) =>
        AttentionConfirmDialog(event: event, onAcknowledge: onAcknowledge),
  );
}

class AttentionConfirmDialog extends StatelessWidget {
  const AttentionConfirmDialog({
    super.key,
    required this.event,
    required this.onAcknowledge,
  });

  final AttentionEvent event;
  final Future<void> Function() onAcknowledge;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return PopScope<void>(
      canPop: false,
      child: AlertDialog(
        title: Row(
          children: [
            Icon(Icons.notification_important_rounded, color: scheme.tertiary),
            const SizedBox(width: AppSpacing.sm),
            const Expanded(child: Text('数据大盘提醒')),
          ],
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              event.message,
              style: TextStyle(
                fontSize: AppTextSizes.bodyLarge,
                color: scheme.onSurface,
              ),
            ),
            const SizedBox(height: AppSpacing.sm),
            Text(
              '触发时间 ${_formatTime(event.firedAt)}',
              style: TextStyle(
                fontSize: AppTextSizes.caption,
                color: scheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => unawaited(_acknowledge(context)),
            child: const Text('复位'),
          ),
          FilledButton(
            onPressed: () => unawaited(_acknowledge(context)),
            child: const Text('知道了'),
          ),
        ],
      ),
    );
  }

  Future<void> _acknowledge(BuildContext dialogContext) async {
    await onAcknowledge();
    if (dialogContext.mounted) {
      Navigator.of(dialogContext).pop();
    }
  }

  static String _formatTime(DateTime time) {
    return '${time.hour.toString().padLeft(2, '0')}:'
        '${time.minute.toString().padLeft(2, '0')}';
  }
}
