import 'package:flutter/material.dart';

import '../../../../core/design_tokens.dart';
import '../../../../models/diary_reminder.dart';
import '../../domain/attention_event.dart';
import '../../domain/attention_rule.dart';

/// 列表状态筛选。
enum ReminderStatusFilter { all, awaiting, upcoming, done }

/// 一条提醒在收件箱里的生命周期状态。
enum ReminderItemState {
  /// 到点未确认、待确认通知、已触发的条件提醒。
  awaiting,

  /// 有明确到点时间的未来提醒。
  upcoming,

  /// 持续生效、没有确定到点时间的条件规则。
  persistent,

  /// 已完成 / 已确认 / 已停用。
  done,
}

/// 条目类型，决定点击后打开哪个编辑器。
enum ReminderItemKind { timer, notice, condition }

/// 收件箱里的一行（提醒、通知或条件规则的展示投影）。
///
/// 只承载展示需要的字段：时间与状态在构建时算好，行组件不再访问服务，
/// 便于单测和后续把列表抽成独立页面。
class ReminderListItem {
  const ReminderListItem({
    required this.key,
    required this.kind,
    required this.state,
    required this.title,
    required this.sourceRaw,
    required this.sourceLabel,
    required this.scopeLabel,
    required this.triggerLabel,
    required this.deliveryLabel,
    required this.momentLabel,
    this.detail = '',
    this.sortAt,
    this.stale = false,
    this.reminder,
    this.event,
    this.rule,
  });

  final String key;
  final ReminderItemKind kind;
  final ReminderItemState state;
  final String title;
  final String detail;
  final String sourceRaw;
  final String sourceLabel;
  final String scopeLabel;
  final String triggerLabel;
  final String deliveryLabel;
  final String momentLabel;
  final DateTime? sortAt;

  /// 条件规则引用的指标已超过新鲜度上限：观察中断，不参与触发。
  final bool stale;

  /// 定时提醒 / 通知的原始数据；条件规则条目为空。
  final DiaryReminder? reminder;

  /// 条件规则当前待确认的触发事件；没有时为 null。
  final AttentionEvent? event;

  /// 条件规则定义；提醒条目为空。
  final AttentionRule? rule;

  bool get isCondition => kind == ReminderItemKind.condition;

  bool get needsAction => state == ReminderItemState.awaiting;
}

/// 列表表头：列宽与 [ReminderRow] 保持一致。
class ReminderTableHeader extends StatelessWidget {
  const ReminderTableHeader({super.key});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final style = TextStyle(
      fontSize: AppTextSizes.caption,
      fontWeight: FontWeight.w600,
      color: scheme.onSurfaceVariant,
    );
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.sm,
        AppSpacing.xs,
        AppSpacing.sm,
        AppSpacing.xs,
      ),
      child: Row(
        children: [
          const SizedBox(width: 22),
          const SizedBox(width: AppSpacing.sm),
          Expanded(flex: 4, child: Text('内容', style: style)),
          SizedBox(width: 88, child: Text('来源', style: style)),
          SizedBox(width: 68, child: Text('范围', style: style)),
          Expanded(flex: 2, child: Text('触发条件', style: style)),
          SizedBox(width: 84, child: Text('方式', style: style)),
          SizedBox(width: 96, child: Text('发起/触发', style: style)),
          const SizedBox(width: 64),
        ],
      ),
    );
  }
}

/// 单行：状态点 + 内容 + 来源/范围/触发条件/方式/时间 + 行内动作。
class ReminderRow extends StatelessWidget {
  const ReminderRow({
    super.key,
    required this.item,
    this.onTap,
    this.onPrimaryAction,
    this.primaryLabel,
  });

  final ReminderListItem item;
  final VoidCallback? onTap;
  final VoidCallback? onPrimaryAction;
  final String? primaryLabel;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final mutedStyle = TextStyle(
      fontSize: AppTextSizes.small,
      color: scheme.onSurfaceVariant,
    );
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.sm,
            vertical: AppSpacing.sm,
          ),
          decoration: BoxDecoration(
            border: Border(
              bottom: BorderSide(
                color: scheme.outlineVariant.withValues(alpha: 0.35),
              ),
            ),
          ),
          child: Row(
            children: [
              Tooltip(
                message: item.stale
                    ? '${_statusLabel(item.state)} · 观察中断'
                    : _statusLabel(item.state),
                child: Icon(
                  item.stale && item.state == ReminderItemState.persistent
                      ? Icons.visibility_off_outlined
                      : _statusIcon(item.state),
                  size: 18,
                  color: item.stale
                      ? scheme.tertiary
                      : _statusColor(item.state, scheme),
                ),
              ),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                flex: 4,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      item.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: AppTextSizes.small,
                        fontWeight: FontWeight.w600,
                        color: scheme.onSurface,
                      ),
                    ),
                    if (item.detail.isNotEmpty)
                      Text(
                        item.detail,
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
              SizedBox(
                width: 88,
                child: Text(
                  item.sourceLabel,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: mutedStyle,
                ),
              ),
              SizedBox(
                width: 68,
                child: Text(
                  item.scopeLabel,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: mutedStyle,
                ),
              ),
              Expanded(
                flex: 2,
                child: Text(
                  item.triggerLabel,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: mutedStyle,
                ),
              ),
              SizedBox(
                width: 84,
                child: Text(
                  item.deliveryLabel,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: mutedStyle,
                ),
              ),
              SizedBox(
                width: 96,
                child: Text(
                  item.momentLabel,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: mutedStyle,
                ),
              ),
              SizedBox(
                width: 64,
                child: primaryLabel != null && onPrimaryAction != null
                    ? TextButton(
                        onPressed: onPrimaryAction,
                        style: TextButton.styleFrom(
                          padding: const EdgeInsets.symmetric(horizontal: 4),
                          minimumSize: const Size(0, 30),
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        ),
                        child: Text(primaryLabel!),
                      )
                    : Icon(
                        Icons.chevron_right_rounded,
                        size: 18,
                        color: scheme.onSurfaceVariant,
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  static String _statusLabel(ReminderItemState state) => switch (state) {
    ReminderItemState.awaiting => '待确认',
    ReminderItemState.upcoming => '未来提醒',
    ReminderItemState.persistent => '持续生效',
    ReminderItemState.done => '已完成',
  };

  static IconData _statusIcon(ReminderItemState state) => switch (state) {
    ReminderItemState.awaiting => Icons.notifications_active_rounded,
    ReminderItemState.upcoming => Icons.schedule_rounded,
    ReminderItemState.persistent => Icons.visibility_outlined,
    ReminderItemState.done => Icons.check_circle_outline_rounded,
  };

  static Color _statusColor(ReminderItemState state, ColorScheme scheme) {
    return switch (state) {
      ReminderItemState.awaiting => scheme.tertiary,
      ReminderItemState.upcoming => scheme.primary,
      ReminderItemState.persistent => scheme.primary,
      ReminderItemState.done => scheme.onSurfaceVariant,
    };
  }
}

/// 分区标题：可折叠，带计数。
class ReminderSectionHeader extends StatelessWidget {
  const ReminderSectionHeader({
    super.key,
    required this.title,
    required this.count,
    required this.expanded,
    this.onTap,
  });

  final String title;
  final int count;
  final bool expanded;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(AppRadii.sm),
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.sm,
          vertical: AppSpacing.sm,
        ),
        child: Row(
          children: [
            if (onTap != null)
              Icon(
                expanded
                    ? Icons.expand_less_rounded
                    : Icons.chevron_right_rounded,
                size: 18,
                color: scheme.onSurfaceVariant,
              )
            else
              const SizedBox(width: 18),
            const SizedBox(width: AppSpacing.xs),
            Text(
              title,
              style: TextStyle(
                fontSize: AppTextSizes.body,
                fontWeight: FontWeight.w700,
                color: scheme.onSurface,
              ),
            ),
            const SizedBox(width: AppSpacing.sm),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 1),
              decoration: BoxDecoration(
                color: scheme.surfaceContainerHigh,
                borderRadius: BorderRadius.circular(9),
              ),
              child: Text(
                '$count',
                style: TextStyle(
                  fontSize: AppTextSizes.caption,
                  fontWeight: FontWeight.w600,
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
