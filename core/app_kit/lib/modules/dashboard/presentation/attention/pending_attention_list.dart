import 'dart:async';

import 'package:flutter/material.dart';

import '../../../../core/design_tokens.dart';
import '../../application/attention_delivery.dart';
import '../../application/attention_rule_service.dart';
import '../../application/dashboard_service.dart';
import '../../domain/attention_event.dart';
import '../../domain/attention_rule.dart';
import 'rule_editor_dialog.dart';

/// 条件提醒中心：规则列表 + 待确认事件列表。
///
/// 规则管理、待确认提醒与顶部「条件提醒」入口共用这一个对话框，避免用户
/// 在几个弹窗之间来回找。
Future<void> showAttentionCenter(
  BuildContext context, {
  required DashboardService dashboard,
  required AttentionRuleService rules,
  required AttentionDelivery delivery,
}) {
  return showDialog<void>(
    context: context,
    builder: (_) => AttentionCenterDialog(
      dashboard: dashboard,
      rules: rules,
      delivery: delivery,
    ),
  );
}

class AttentionCenterDialog extends StatelessWidget {
  const AttentionCenterDialog({
    super.key,
    required this.dashboard,
    required this.rules,
    required this.delivery,
  });

  final DashboardService dashboard;
  final AttentionRuleService rules;
  final AttentionDelivery delivery;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return AlertDialog(
      title: const Row(
        children: [
          Icon(Icons.notifications_active_outlined, size: 20),
          SizedBox(width: AppSpacing.sm),
          Expanded(child: Text('条件提醒')),
        ],
      ),
      content: SizedBox(
        width: 620,
        child: ListenableBuilder(
          listenable: Listenable.merge([rules, delivery, dashboard]),
          builder: (context, _) {
            return Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  '当面板指标越过阈值时提醒你。规则只在应用或托盘常驻期间生效。',
                  style: TextStyle(
                    fontSize: AppTextSizes.small,
                    color: scheme.onSurfaceVariant,
                    height: 1.5,
                  ),
                ),
                const SizedBox(height: AppSpacing.md),
                _sectionTitle(
                  context,
                  title: '待确认提醒',
                  count: delivery.pendingEvents.length,
                  onAdd: null,
                ),
                const SizedBox(height: AppSpacing.xs),
                if (delivery.pendingEvents.isEmpty)
                  _emptyHint(context, '没有待确认的提醒。')
                else
                  for (final event in delivery.pendingEvents)
                    _EventTile(
                      event: event,
                      onAcknowledge: () =>
                          unawaited(delivery.acknowledge(event)),
                    ),
                const SizedBox(height: AppSpacing.md),
                _sectionTitle(
                  context,
                  title: '规则',
                  count: rules.rules.length,
                  onAdd: () => unawaited(
                    showAttentionRuleEditor(
                      context,
                      dashboard: dashboard,
                      rules: rules,
                    ),
                  ),
                ),
                const SizedBox(height: AppSpacing.xs),
                if (rules.rules.isEmpty)
                  _emptyHint(context, '还没有条件提醒规则。')
                else
                  for (final rule in rules.rules)
                    _RuleTile(
                      rule: rule,
                      rules: rules,
                      dashboard: dashboard,
                      onEdit: () => unawaited(
                        showAttentionRuleEditor(
                          context,
                          dashboard: dashboard,
                          rules: rules,
                          initial: rule,
                        ),
                      ),
                    ),
              ],
            );
          },
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('关闭'),
        ),
      ],
    );
  }

  Widget _sectionTitle(
    BuildContext context, {
    required String title,
    required int count,
    required VoidCallback? onAdd,
  }) {
    final scheme = Theme.of(context).colorScheme;
    return Row(
      children: [
        Text(
          '$title（$count）',
          style: TextStyle(
            fontSize: AppTextSizes.body,
            fontWeight: FontWeight.w700,
            color: scheme.onSurface,
          ),
        ),
        const Spacer(),
        if (onAdd != null)
          TextButton.icon(
            onPressed: onAdd,
            style: TextButton.styleFrom(
              visualDensity: VisualDensity.compact,
              padding: const EdgeInsets.symmetric(horizontal: AppSpacing.sm),
            ),
            icon: const Icon(Icons.add_rounded, size: 16),
            label: const Text('新建规则'),
          ),
      ],
    );
  }

  Widget _emptyHint(BuildContext context, String text) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(AppRadii.md),
      ),
      child: Text(
        text,
        style: TextStyle(
          fontSize: AppTextSizes.small,
          color: scheme.onSurfaceVariant,
        ),
      ),
    );
  }
}

class _EventTile extends StatelessWidget {
  const _EventTile({required this.event, required this.onAcknowledge});

  final AttentionEvent event;
  final VoidCallback onAcknowledge;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      margin: const EdgeInsets.only(bottom: AppSpacing.xs),
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.md,
        AppSpacing.sm,
        AppSpacing.sm,
        AppSpacing.sm,
      ),
      decoration: BoxDecoration(
        color: scheme.errorContainer.withValues(alpha: 0.35),
        borderRadius: BorderRadius.circular(AppRadii.md),
      ),
      child: Row(
        children: [
          Icon(
            Icons.notification_important_rounded,
            size: 16,
            color: scheme.error,
          ),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Text(
              event.message,
              style: TextStyle(
                fontSize: AppTextSizes.small,
                color: scheme.onSurface,
              ),
            ),
          ),
          TextButton(onPressed: onAcknowledge, child: const Text('知道了')),
        ],
      ),
    );
  }
}

class _RuleTile extends StatelessWidget {
  const _RuleTile({
    required this.rule,
    required this.rules,
    required this.dashboard,
    required this.onEdit,
  });

  final AttentionRule rule;
  final AttentionRuleService rules;
  final DashboardService dashboard;
  final VoidCallback onEdit;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final state = rules.stateFor(rule.id);
    final metric = dashboard.metrics[rule.metricId];
    final current = metric == null
        ? '暂无当前值'
        : '当前 ${metric.value ?? metric.text}${metric.unit}';
    return ListTile(
      dense: true,
      contentPadding: EdgeInsets.zero,
      leading: Icon(
        rule.enabled ? Icons.rule_outlined : Icons.block_outlined,
        size: 18,
        color: rule.enabled ? scheme.primary : scheme.onSurfaceVariant,
      ),
      title: Text(
        '${rule.metricId} ${rule.comparatorLabel} ${rule.threshold}',
        style: TextStyle(
          fontSize: AppTextSizes.small,
          fontWeight: FontWeight.w600,
          color: scheme.onSurface,
        ),
      ),
      subtitle: Text(
        '$current · ${_phaseText(state.phase)} · '
        '${rule.delivery == AttentionDeliveryKind.confirm ? '需要确认' : '轻提示'}',
        style: TextStyle(
          fontSize: AppTextSizes.caption,
          color: scheme.onSurfaceVariant,
        ),
      ),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (state.phase != AttentionPhase.armed)
            TextButton(
              onPressed: () => unawaited(rules.acknowledgeRule(rule.id)),
              child: const Text('复位'),
            ),
          IconButton(
            onPressed: onEdit,
            tooltip: '编辑规则',
            icon: const Icon(Icons.edit_outlined, size: 16),
            visualDensity: VisualDensity.compact,
          ),
        ],
      ),
    );
  }

  static String _phaseText(AttentionPhase phase) {
    return switch (phase) {
      AttentionPhase.armed => '已武装',
      AttentionPhase.fired => '已触发',
      AttentionPhase.acknowledged => '已确认',
    };
  }
}
