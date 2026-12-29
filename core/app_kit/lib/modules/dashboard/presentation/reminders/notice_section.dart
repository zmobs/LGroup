import 'dart:async';

import 'package:lgroup_reminder_core/lgroup_reminder_core.dart'
    show ReminderSeverity;
import 'package:flutter/material.dart';

import '../../../../core/design_tokens.dart';
import '../../../../core/reminder_sources.dart';
import '../../../../core/web_link.dart';
import '../../../../models/diary_reminder.dart';
import '../../application/reminder_service.dart';
import 'reminder_format.dart';

/// 外部应用（构建守望等）投递的「通知」区块：投递即待确认，点「完成」后消失。
///
/// 与「日记提醒」分开展示：通知没有到点概念，也不占日记当天的提醒与日历圆点；
/// 数据来自提醒中心内核（CLI 与界面共用），这里只负责展示与确认。
class NoticeSection extends StatelessWidget {
  const NoticeSection({super.key, required this.service});

  final ReminderService? service;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final notices =
        service?.reminders
            .where((item) => item.isNotice && !item.isDone)
            .toList() ??
        const <DiaryReminder>[];
    if (notices.isEmpty) {
      return const SizedBox.shrink();
    }
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.lg),
      child: Card(
        margin: EdgeInsets.zero,
        child: Padding(
          padding: const EdgeInsets.all(AppSpacing.md),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Icon(
                    Icons.notifications_active_outlined,
                    size: 18,
                    color: scheme.tertiary,
                  ),
                  const SizedBox(width: AppSpacing.sm),
                  Text(
                    '通知',
                    style: TextStyle(
                      fontSize: AppTextSizes.title,
                      fontWeight: FontWeight.w700,
                      color: scheme.onSurface,
                    ),
                  ),
                  const SizedBox(width: AppSpacing.sm),
                  Text(
                    '待确认 ${notices.length}',
                    style: TextStyle(
                      fontSize: AppTextSizes.small,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: AppSpacing.sm),
              for (final notice in notices.take(5))
                _NoticeLine(
                  notice: notice,
                  onDone: () => unawaited(
                    service?.markDone(notice.id) ?? Future<void>.value(),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _NoticeLine extends StatelessWidget {
  const _NoticeLine({required this.notice, required this.onDone});

  final DiaryReminder notice;
  final VoidCallback onDone;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final accent = switch (notice.severity) {
      ReminderSeverity.error => scheme.error,
      ReminderSeverity.warn => scheme.tertiary,
      ReminderSeverity.info => scheme.primary,
    };
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          Icon(
            notice.severity == ReminderSeverity.error
                ? Icons.error_outline_rounded
                : Icons.info_outline_rounded,
            size: 16,
            color: accent,
          ),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  notice.message,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: AppTextSizes.small,
                    color: scheme.onSurface,
                  ),
                ),
                Text(
                  '${ReminderSenderCatalog.resolve(notice.sender, notice.source).displayName} · '
                  '${formatReminderMoment(notice.scheduledAt, DateTime.now())}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: AppTextSizes.caption,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
          if (notice.url != null)
            TextButton(
              onPressed: () => unawaited(openWebLink(notice.url!)),
              child: const Text('打开'),
            ),
          TextButton(onPressed: onDone, child: const Text('完成')),
        ],
      ),
    );
  }
}
