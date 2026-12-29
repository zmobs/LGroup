import 'dart:async';

import 'package:flutter/material.dart';
import 'package:lgroup_reminder_core/lgroup_reminder_core.dart'
    show ReminderSeverity;

import '../../../../core/app_confirm.dart';
import '../../../../core/app_feedback.dart';
import '../../../../core/design_tokens.dart';
import '../../../../core/formatters.dart';
import '../../../../core/reminder_sources.dart';
import '../../../../core/web_link.dart';
import '../../application/attention_delivery.dart';
import '../../application/attention_rule_service.dart';
import '../../application/dashboard_service.dart';
import '../../application/reminder_service.dart';
import '../attention/pending_attention_list.dart';
import '../attention/rule_editor_dialog.dart';
import 'reminder_dialog.dart';
import 'reminder_list.dart';

/// 以邮件阅读页样式打开一条信息的详情。
///
/// 列表行点击后不再直接跳进编辑表单，而是先看详情：主题、发信人、时间、
/// 正文与元信息，底部提供完成 / 稍后 / 顺延 / 编辑 / 删除等动作。
Future<void> showReminderDetail(
  BuildContext context, {
  required ReminderListItem item,
  ReminderService? reminders,
  AttentionRuleService? rules,
  AttentionDelivery? delivery,
  DashboardService? dashboard,
  ReminderListItem Function()? resolveItem,
  Future<void> Function(ReminderSenderInfo sender)? onOpenSender,
}) {
  return showDialog<void>(
    context: context,
    builder: (_) => ReminderDetailDialog(
      item: item,
      reminders: reminders,
      rules: rules,
      delivery: delivery,
      dashboard: dashboard,
      resolveItem: resolveItem,
      onOpenSender: onOpenSender,
    ),
  );
}

class ReminderDetailDialog extends StatefulWidget {
  const ReminderDetailDialog({
    super.key,
    required this.item,
    this.reminders,
    this.rules,
    this.delivery,
    this.dashboard,
    this.resolveItem,
    this.onOpenSender,
  });

  final ReminderListItem item;
  final ReminderService? reminders;
  final AttentionRuleService? rules;
  final AttentionDelivery? delivery;
  final DashboardService? dashboard;

  /// 数据变化后重新构造条目，保证详情里的状态与列表同步。
  final ReminderListItem Function()? resolveItem;
  final Future<void> Function(ReminderSenderInfo sender)? onOpenSender;

  @override
  State<ReminderDetailDialog> createState() => _ReminderDetailDialogState();
}

class _ReminderDetailDialogState extends State<ReminderDetailDialog> {
  bool _busy = false;

  ReminderListItem get _item => widget.resolveItem?.call() ?? widget.item;

  Future<void> _run(Future<void> Function() action) async {
    if (_busy) {
      return;
    }
    setState(() => _busy = true);
    try {
      await action();
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _complete(ReminderListItem item) {
    return _run(() async {
      if (item.isCondition) {
        final event = item.event;
        final rules = widget.rules;
        final delivery = widget.delivery;
        if (event == null || rules == null || delivery == null) {
          return;
        }
        if (delivery.pendingEvents.any((e) => e.id == event.id)) {
          await delivery.acknowledge(event);
        } else {
          await rules.acknowledgeEvent(event.id);
        }
        if (!mounted) {
          return;
        }
        Navigator.of(context).pop();
        context.showAppMessage('已确认这条条件提醒');
        return;
      }
      final reminders = widget.reminders;
      final reminder = item.reminder;
      if (reminders == null || reminder == null) {
        return;
      }
      await reminders.markDone(reminder.id);
      if (!mounted) {
        return;
      }
      Navigator.of(context).pop();
      context.showAppMessage('已标记完成');
    });
  }

  Future<void> _snooze(ReminderListItem item) {
    return _run(() async {
      final reminders = widget.reminders;
      final reminder = item.reminder;
      if (reminders == null || reminder == null) {
        return;
      }
      await reminders.snooze(reminder.id);
      if (!mounted) {
        return;
      }
      Navigator.of(context).pop();
      context.showAppMessage('已稍后 10 分钟');
    });
  }

  Future<void> _postpone(ReminderListItem item) {
    return _run(() async {
      final reminders = widget.reminders;
      final reminder = item.reminder;
      if (reminders == null || reminder == null) {
        return;
      }
      await reminders.postpone(reminder.id);
      if (!mounted) {
        return;
      }
      Navigator.of(context).pop();
      context.showAppMessage('已顺延 1 天');
    });
  }

  Future<void> _delete(ReminderListItem item) {
    return _run(() async {
      final reminders = widget.reminders;
      final reminder = item.reminder;
      if (reminders == null || reminder == null) {
        return;
      }
      final confirmed = await showAppConfirm(
        context,
        title: '删除这条信息？',
        message: '删除后无法恢复，关联的提醒也会一并取消。',
        actionLabel: '删除',
        destructive: true,
      );
      if (!confirmed || !mounted) {
        return;
      }
      await reminders.removeReminder(reminder.id);
      if (!mounted) {
        return;
      }
      Navigator.of(context).pop();
      context.showAppMessage('已删除信息');
    });
  }

  Future<void> _edit(ReminderListItem item) {
    return _run(() async {
      if (item.isCondition) {
        final rules = widget.rules;
        final dashboard = widget.dashboard;
        final rule = item.rule;
        if (rules == null || dashboard == null || rule == null) {
          return;
        }
        await showAttentionRuleEditor(
          context,
          dashboard: dashboard,
          rules: rules,
          initial: rule,
        );
      } else {
        final reminders = widget.reminders;
        final reminder = item.reminder;
        if (reminders == null || reminder == null) {
          return;
        }
        await showDialog<void>(
          context: context,
          builder: (_) => ReminderDialog(
            service: reminders,
            date: reminder.scheduledAt,
            initialEditReminderId: reminder.id,
          ),
        );
      }
      if (mounted) {
        setState(() {});
      }
    });
  }

  Future<void> _openAttentionCenter() {
    final rules = widget.rules;
    final delivery = widget.delivery;
    final dashboard = widget.dashboard;
    if (rules == null || delivery == null || dashboard == null) {
      return Future<void>.value();
    }
    return showAttentionCenter(
      context,
      dashboard: dashboard,
      rules: rules,
      delivery: delivery,
    );
  }

  Future<void> _openLink(String raw) async {
    final opened = await openWebLink(raw);
    if (!opened && mounted) {
      context.showAppMessage('无法打开该链接');
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final listenables = <Listenable>[
      ?widget.reminders,
      ?widget.rules,
      ?widget.delivery,
    ];
    return Dialog(
      insetPadding: const EdgeInsets.all(32),
      backgroundColor: scheme.surface,
      surfaceTintColor: Colors.transparent,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppRadii.lg + 4),
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 680, maxHeight: 680),
        child: SizedBox(
          width: 680,
          child: ListenableBuilder(
            listenable: Listenable.merge(listenables),
            builder: (context, _) {
              final item = _item;
              return Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _buildToolbar(context, scheme, item),
                  Divider(
                    height: 1,
                    color: scheme.outlineVariant.withValues(alpha: 0.4),
                  ),
                  Flexible(
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.fromLTRB(
                        AppSpacing.xxl,
                        AppSpacing.xl,
                        AppSpacing.xxl,
                        AppSpacing.xl,
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          _buildSubject(context, scheme, item),
                          const SizedBox(height: AppSpacing.lg),
                          _buildSenderRow(context, scheme, item),
                          const SizedBox(height: AppSpacing.lg),
                          _buildBody(context, scheme, item),
                          if (item.reminder?.url != null &&
                              item.reminder!.url!.trim().isNotEmpty) ...[
                            const SizedBox(height: AppSpacing.md),
                            _buildLinkCard(
                              context,
                              scheme,
                              item.reminder!.url!.trim(),
                            ),
                          ],
                          const SizedBox(height: AppSpacing.xl),
                          Divider(
                            height: 1,
                            color: scheme.outlineVariant.withValues(
                              alpha: 0.35,
                            ),
                          ),
                          const SizedBox(height: AppSpacing.lg),
                          _buildMeta(context, scheme, item),
                        ],
                      ),
                    ),
                  ),
                  Divider(
                    height: 1,
                    color: scheme.outlineVariant.withValues(alpha: 0.4),
                  ),
                  _buildActions(context, scheme, item),
                ],
              );
            },
          ),
        ),
      ),
    );
  }

  Widget _buildToolbar(
    BuildContext context,
    ColorScheme scheme,
    ReminderListItem item,
  ) {
    final canEdit = item.reminder != null
        ? !item.reminder!.isNotice && item.kind == ReminderItemKind.timer
        : item.isCondition && item.rule != null;
    final canDelete = item.reminder != null;
    return Padding(
      padding: const EdgeInsets.fromLTRB(AppSpacing.sm, AppSpacing.sm, AppSpacing.sm, AppSpacing.sm),
      child: Row(
        children: [
          IconButton(
            tooltip: '返回列表',
            onPressed: () => Navigator.of(context).pop(),
            icon: const Icon(Icons.arrow_back_rounded, size: 20),
            visualDensity: VisualDensity.compact,
          ),
          const SizedBox(width: AppSpacing.xs),
          Text(
            '信息详情',
            style: TextStyle(
              fontSize: AppTextSizes.title,
              fontWeight: FontWeight.w700,
              color: scheme.onSurface,
            ),
          ),
          const SizedBox(width: AppSpacing.sm),
          _buildStatusPill(scheme, item),
          const Spacer(),
          if (canEdit)
            IconButton(
              tooltip: item.isCondition ? '编辑规则' : '编辑信息',
              onPressed: _busy ? null : () => unawaited(_edit(item)),
              icon: const Icon(Icons.edit_outlined, size: 18),
              visualDensity: VisualDensity.compact,
            ),
          if (canDelete)
            IconButton(
              tooltip: '删除信息',
              onPressed: _busy ? null : () => unawaited(_delete(item)),
              icon: const Icon(Icons.delete_outline_rounded, size: 18),
              visualDensity: VisualDensity.compact,
            ),
        ],
      ),
    );
  }

  Widget _buildStatusPill(ColorScheme scheme, ReminderListItem item) {
    final accent = item.stale
        ? scheme.tertiary
        : switch (item.state) {
            ReminderItemState.awaiting => scheme.tertiary,
            ReminderItemState.upcoming => scheme.primary,
            ReminderItemState.persistent => scheme.primary,
            ReminderItemState.done => scheme.onSurfaceVariant,
          };
    final label = item.stale
        ? '观察中断'
        : switch (item.state) {
            ReminderItemState.awaiting => '待确认',
            ReminderItemState.upcoming => '未来提醒',
            ReminderItemState.persistent => '持续生效',
            ReminderItemState.done => '已完成',
          };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        color: accent.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(AppRadii.pill),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: AppTextSizes.caption,
          fontWeight: FontWeight.w700,
          color: accent,
        ),
      ),
    );
  }

  Widget _buildSubject(
    BuildContext context,
    ColorScheme scheme,
    ReminderListItem item,
  ) {
    final reminder = item.reminder;
    final isError =
        reminder != null && reminder.isNotice && reminder.severity == ReminderSeverity.error;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (isError) ...[
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Icon(
              Icons.error_outline_rounded,
              size: 20,
              color: scheme.error,
            ),
          ),
          const SizedBox(width: AppSpacing.sm),
        ] else if (reminder != null &&
            reminder.isNotice &&
            reminder.severity == ReminderSeverity.warn) ...[
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Icon(
              Icons.warning_amber_rounded,
              size: 20,
              color: scheme.tertiary,
            ),
          ),
          const SizedBox(width: AppSpacing.sm),
        ],
        Expanded(
          child: SelectableText(
            item.title,
            style: TextStyle(
              fontSize: AppTextSizes.heading,
              fontWeight: FontWeight.w700,
              height: 1.35,
              color: scheme.onSurface,
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildSenderRow(
    BuildContext context,
    ColorScheme scheme,
    ReminderListItem item,
  ) {
    final sender = item.sender;
    final canOpenSender = widget.onOpenSender != null;
    final moment =
        item.reminder?.createdAt ??
        item.reminder?.scheduledAt ??
        item.sortAt;
    final content = Padding(
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.xs),
      child: Row(
        children: [
          Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(
              color: scheme.primary.withValues(alpha: 0.12),
              shape: BoxShape.circle,
            ),
            alignment: Alignment.center,
            child: Icon(sender.icon, size: 20, color: scheme.primary),
          ),
          const SizedBox(width: AppSpacing.md),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        sender.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: AppTextSizes.bodyLarge,
                          fontWeight: FontWeight.w700,
                          color: scheme.onSurface,
                        ),
                      ),
                    ),
                    if (sender.verified) ...[
                      const SizedBox(width: 4),
                      Icon(
                        Icons.verified_rounded,
                        size: 15,
                        color: scheme.primary,
                      ),
                    ],
                    const SizedBox(width: AppSpacing.sm),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 1,
                      ),
                      decoration: BoxDecoration(
                        color: scheme.surfaceContainerHigh,
                        borderRadius: BorderRadius.circular(AppRadii.pill),
                      ),
                      child: Text(
                        sender.kindLabel,
                        style: TextStyle(
                          fontSize: AppTextSizes.caption,
                          fontWeight: FontWeight.w600,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: AppSpacing.xxs),
                Text(
                  sender.sourceLabel != null
                      ? '${sender.sourceLabel} · ${sender.id}'
                      : sender.id,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: AppTextSizes.small,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: AppSpacing.md),
          Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              if (moment != null)
                Text(
                  formatDetailMoment(moment),
                  style: TextStyle(
                    fontSize: AppTextSizes.small,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              if (canOpenSender) ...[
                const SizedBox(height: AppSpacing.xxs),
                Text(
                  '查看发信人',
                  style: TextStyle(
                    fontSize: AppTextSizes.caption,
                    fontWeight: FontWeight.w600,
                    color: scheme.primary,
                  ),
                ),
              ],
            ],
          ),
        ],
      ),
    );
    if (!canOpenSender) {
      return content;
    }
    return InkWell(
      onTap: () => unawaited(widget.onOpenSender!(sender)),
      borderRadius: BorderRadius.circular(AppRadii.md),
      child: content,
    );
  }

  Widget _buildBody(
    BuildContext context,
    ColorScheme scheme,
    ReminderListItem item,
  ) {
    final reminder = item.reminder;
    final body = reminder?.body.trim() ?? '';
    final hasBody = body.isNotEmpty;
    return Container(
      width: double.infinity,
      constraints: const BoxConstraints(minHeight: 120),
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.lg,
        AppSpacing.lg,
        AppSpacing.lg,
        AppSpacing.lg,
      ),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(AppRadii.lg),
        border: Border.all(
          color: scheme.outlineVariant.withValues(alpha: 0.35),
        ),
      ),
      child: hasBody
          ? SelectableText(
              body,
              style: TextStyle(
                fontSize: AppTextSizes.bodyLarge,
                height: 1.7,
                color: scheme.onSurface,
              ),
            )
          : Text(
              item.isCondition
                  ? '条件提醒没有正文。条件满足时会触发并进入待确认。'
                  : '这条信息没有正文。',
              style: TextStyle(
                fontSize: AppTextSizes.body,
                height: 1.6,
                color: scheme.onSurfaceVariant,
              ),
            ),
    );
  }

  Widget _buildLinkCard(
    BuildContext context,
    ColorScheme scheme,
    String url,
  ) {
    return Material(
      color: scheme.primary.withValues(alpha: 0.06),
      borderRadius: BorderRadius.circular(AppRadii.md),
      child: InkWell(
        onTap: () => unawaited(_openLink(url)),
        borderRadius: BorderRadius.circular(AppRadii.md),
        child: Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.md,
            vertical: AppSpacing.sm,
          ),
          child: Row(
            children: [
              Icon(Icons.link_rounded, size: 18, color: scheme.primary),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: Text(
                  url,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: AppTextSizes.body,
                    color: scheme.primary,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              const SizedBox(width: AppSpacing.sm),
              Icon(
                Icons.open_in_new_rounded,
                size: 16,
                color: scheme.primary,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildMeta(
    BuildContext context,
    ColorScheme scheme,
    ReminderListItem item,
  ) {
    final reminders = widget.reminders;
    final reminder = item.reminder != null && reminders != null
        ? reminders.reminders
              .where((entry) => entry.id == item.reminder!.id)
              .firstOrNull
        : item.reminder;
    final createdAt = reminder?.createdAt;
    final notifiedAt = reminder?.notifiedAt;
    final completedAt = reminder?.completedAt;
    final fields = <({String label, String value})>[
      (label: '发信人', value: '${item.sender.name}（${item.sender.kindLabel}）'),
      (label: '来源', value: item.sourceLabel),
      (label: '触发条件', value: item.triggerLabel),
      (label: '范围', value: item.scopeLabel),
      (label: '方式', value: item.deliveryLabel),
      if (reminder != null && !reminder.isNotice)
        (label: '计划时间', value: formatDetailMoment(reminder.scheduledAt)),
      if (createdAt != null)
        (label: '创建时间', value: formatDetailMoment(createdAt)),
      if (notifiedAt != null)
        (label: '触发时间', value: formatDetailMoment(notifiedAt)),
      if (completedAt != null)
        (label: '完成时间', value: formatDetailMoment(completedAt)),
      if (reminder != null && reminder.remindDaily)
        (label: '每日提前', value: '已开启'),
      if (item.isCondition && item.rule != null)
        (label: '规则标识', value: item.rule!.id),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          '详细信息',
          style: TextStyle(
            fontSize: AppTextSizes.caption,
            fontWeight: FontWeight.w700,
            letterSpacing: 0.6,
            color: scheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: AppSpacing.sm),
        for (final field in fields)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 3),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(
                  width: 76,
                  child: Text(
                    field.label,
                    style: TextStyle(
                      fontSize: AppTextSizes.small,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ),
                Expanded(
                  child: SelectableText(
                    field.value,
                    style: TextStyle(
                      fontSize: AppTextSizes.small,
                      color: scheme.onSurface,
                    ),
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }

  Widget _buildActions(
    BuildContext context,
    ColorScheme scheme,
    ReminderListItem item,
  ) {
    final reminder = item.reminder;
    final isTimer =
        reminder != null && !reminder.isNotice && !reminder.isCondition;
    final canComplete = item.isCondition
        ? item.needsAction && item.event != null
        : reminder != null && !reminder.isDone;
    final canSnooze = isTimer && !reminder.isDone;
    final canOpenAttention = item.isCondition && widget.rules != null;

    final leading = <Widget>[
      if (item.needsAction)
        FilledButton.icon(
          onPressed: _busy ? null : () => unawaited(_complete(item)),
          icon: Icon(
            item.isCondition
                ? Icons.check_rounded
                : Icons.task_alt_rounded,
            size: 18,
          ),
          label: Text(item.isCondition ? '知道了' : '完成'),
        ),
      if (!item.needsAction && canComplete)
        FilledButton.icon(
          onPressed: _busy ? null : () => unawaited(_complete(item)),
          icon: const Icon(Icons.task_alt_rounded, size: 18),
          label: const Text('标记完成'),
        ),
      if (canSnooze)
        TextButton(
          onPressed: _busy ? null : () => unawaited(_snooze(item)),
          child: const Text('稍后 10 分钟'),
        ),
      if (canSnooze)
        TextButton(
          onPressed: _busy ? null : () => unawaited(_postpone(item)),
          child: const Text('顺延 1 天'),
        ),
      if (canOpenAttention)
        TextButton(
          onPressed: _busy ? null : () => unawaited(_openAttentionCenter()),
          child: const Text('条件提醒中心'),
        ),
    ];

    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.lg,
        AppSpacing.sm,
        AppSpacing.lg,
        AppSpacing.sm,
      ),
      child: Row(
        children: [
          Expanded(
            child: Wrap(
              spacing: AppSpacing.xs,
              runSpacing: AppSpacing.xs,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: leading,
            ),
          ),
          TextButton(
            onPressed: _busy ? null : () => Navigator.of(context).pop(),
            child: const Text('关闭'),
          ),
        ],
      ),
    );
  }
}

/// 详情里的绝对时间：年-月-日 时:分。
String formatDetailMoment(DateTime value) {
  final local = value.toLocal();
  return '${local.year}-${twoDigits(local.month)}-${twoDigits(local.day)} '
      '${twoDigits(local.hour)}:${twoDigits(local.minute)}';
}
