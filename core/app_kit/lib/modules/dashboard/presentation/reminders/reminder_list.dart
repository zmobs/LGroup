import 'package:flutter/material.dart';

import '../../../../core/app_text_styles.dart';
import '../../../../core/design_tokens.dart';
import '../../../../core/reminder_sources.dart';
import '../../../../models/diary_reminder.dart';
import '../../domain/attention_event.dart';
import '../../domain/attention_rule.dart';

/// 列表状态筛选；默认落在未来信息。
enum ReminderStatusFilter { awaiting, upcoming, done }

/// 一条信息在收件箱里的生命周期状态。
enum ReminderItemState {
  /// 到点未确认、待确认通知、已触发的条件提醒。
  awaiting,

  /// 有明确到点时间的未来信息。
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
    required this.sender,
    required this.sourceRaw,
    required this.sourceLabel,
    required this.scopeLabel,
    required this.triggerLabel,
    required this.deliveryLabel,
    required this.momentLabel,
    this.detail = '',
    this.sortAt,
    this.stale = false,
    this.senderMuted = false,
    this.reminder,
    this.event,
    this.rule,
  });

  final String key;
  final ReminderItemKind kind;
  final ReminderItemState state;
  final String title;
  final String detail;
  final ReminderSenderInfo sender;
  final String sourceRaw;
  final String sourceLabel;
  final String scopeLabel;
  final String triggerLabel;
  final String deliveryLabel;
  final String momentLabel;
  final DateTime? sortAt;

  /// 条件规则引用的指标已超过新鲜度上限：观察中断，不参与触发。
  final bool stale;

  /// 该发信人已被静音：仍留在列表，但不做托盘/系统通知/提示音。
  final bool senderMuted;

  /// 定时提醒 / 通知的原始数据；条件规则条目为空。
  final DiaryReminder? reminder;

  /// 条件规则当前待确认的触发事件；没有时为 null。
  final AttentionEvent? event;

  /// 条件规则定义；提醒条目为空。
  final AttentionRule? rule;

  bool get isCondition => kind == ReminderItemKind.condition;

  bool get needsAction => state == ReminderItemState.awaiting;
}

/// 邮件列表式单行：发信人 + 时间、主题 + 状态、摘要三段结构。
///
/// 整行只有一个点击区（打开信息详情）；发信人只做展示，不再嵌套点击区，
/// 避免想点行时误触进入发信人详情。待确认项在左侧显示强调色条和加粗主题，
/// 行尾动作只在 hover 时出现。
class ReminderRow extends StatefulWidget {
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
  State<ReminderRow> createState() => _ReminderRowState();
}

class _ReminderRowState extends State<ReminderRow> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final item = widget.item;
    final scheme = Theme.of(context).colorScheme;
    final awaiting = item.state == ReminderItemState.awaiting;
    final accent = item.stale
        ? scheme.tertiary
        : _statusColor(item.state, scheme);
    final snippet = item.detail.isNotEmpty ? item.detail : item.triggerLabel;
    final sender = item.sender;
    final hasAction =
        widget.primaryLabel != null && widget.onPrimaryAction != null;

    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: Material(
        color: _hovered
            ? scheme.surfaceContainerHigh.withValues(alpha: 0.55)
            : Colors.transparent,
        child: InkWell(
          onTap: widget.onTap,
          child: Container(
            padding: const EdgeInsets.fromLTRB(4, 9, 10, 9),
            decoration: BoxDecoration(
              border: Border(
                bottom: BorderSide(
                  color: scheme.outlineVariant.withValues(alpha: 0.35),
                ),
              ),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Container(
                  width: 3,
                  height: 36,
                  decoration: BoxDecoration(
                    color: awaiting ? accent : Colors.transparent,
                    borderRadius: BorderRadius.circular(AppRadii.pill),
                  ),
                ),
                const SizedBox(width: 9),
                Container(
                  width: 34,
                  height: 34,
                  decoration: BoxDecoration(
                    color: accent.withValues(alpha: awaiting ? 0.16 : 0.09),
                    shape: BoxShape.circle,
                  ),
                  alignment: Alignment.center,
                  child: Icon(
                    sender.icon,
                    size: 17,
                    color: awaiting ? accent : scheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(width: AppSpacing.md),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Row(
                        children: [
                          Flexible(
                            child: Text(
                              sender.displayName,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: AppTextStyles.small(scheme).copyWith(
                                fontWeight: awaiting
                                    ? FontWeight.w700
                                    : FontWeight.w600,
                                color: scheme.onSurface,
                              ),
                            ),
                          ),
                          if (sender.verified) ...[
                            const SizedBox(width: 3),
                            Icon(
                              Icons.verified_rounded,
                              size: 13,
                              color: scheme.primary,
                            ),
                          ],
                          if (item.senderMuted) ...[
                            const SizedBox(width: 4),
                            Tooltip(
                              message: '已静音此发信人',
                              child: Icon(
                                Icons.notifications_off_outlined,
                                size: 13,
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                          ],
                          const SizedBox(width: AppSpacing.sm),
                          const Spacer(),
                          Text(
                            item.momentLabel,
                            style: AppTextStyles.caption(scheme).copyWith(
                              fontWeight: awaiting
                                  ? FontWeight.w600
                                  : FontWeight.w400,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 2),
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              item.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: AppTextStyles.body(scheme).copyWith(
                                fontWeight: awaiting
                                    ? FontWeight.w700
                                    : FontWeight.w600,
                                color: awaiting
                                    ? scheme.onSurface
                                    : scheme.onSurface.withValues(alpha: 0.86),
                              ),
                            ),
                          ),
                          const SizedBox(width: AppSpacing.sm),
                          _StatusPill(
                            label: _statusLabel(item.state),
                            color: accent,
                          ),
                        ],
                      ),
                      if (snippet.isNotEmpty) ...[
                        const SizedBox(height: 2),
                        Text(
                          snippet,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: AppTextStyles.caption(scheme).copyWith(
                            color: scheme.onSurfaceVariant.withValues(
                              alpha: 0.9,
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                const SizedBox(width: AppSpacing.xs),
                SizedBox(
                  width: 56,
                  child: Align(
                    alignment: Alignment.centerRight,
                    child: _hovered && hasAction
                        ? Tooltip(
                            message: widget.primaryLabel!,
                            child: IconButton(
                              onPressed: widget.onPrimaryAction,
                              visualDensity: VisualDensity.compact,
                              padding: EdgeInsets.zero,
                              constraints: const BoxConstraints(
                                minWidth: 32,
                                minHeight: 32,
                              ),
                              icon: Icon(
                                item.isCondition
                                    ? Icons.check_circle_outline_rounded
                                    : Icons.task_alt_rounded,
                                size: 20,
                                color: accent,
                              ),
                            ),
                          )
                        : Icon(
                            Icons.chevron_right_rounded,
                            size: 18,
                            color: scheme.onSurfaceVariant.withValues(
                              alpha: _hovered ? 1 : 0.45,
                            ),
                          ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  static String _statusLabel(ReminderItemState state) => switch (state) {
    ReminderItemState.awaiting => '待确认',
    ReminderItemState.upcoming => '未来',
    ReminderItemState.persistent => '持续生效',
    ReminderItemState.done => '已完成',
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

/// 行内状态小标签（待确认 / 未来 / 已完成…）。
class _StatusPill extends StatelessWidget {
  const _StatusPill({required this.label, required this.color});

  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 1),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(AppRadii.pill),
        border: Border.all(color: color.withValues(alpha: 0.3)),
      ),
      child: Text(
        label,
        style: AppTextStyles.caption(scheme)
            .copyWith(fontWeight: FontWeight.w700, color: color),
      ),
    );
  }
}

/// 分区标题：紧凑型日期分组头，带计数。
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
        padding: const EdgeInsets.fromLTRB(6, 8, 8, 5),
        child: Row(
          children: [
            if (onTap != null)
              Icon(
                expanded
                    ? Icons.expand_less_rounded
                    : Icons.chevron_right_rounded,
                size: 16,
                color: scheme.onSurfaceVariant,
              )
            else
              const SizedBox(width: 16),
            const SizedBox(width: AppSpacing.xs),
            Text(
              title,
              style: AppTextStyles.caption(scheme).copyWith(
                fontWeight: FontWeight.w700,
                color: scheme.onSurfaceVariant,
                letterSpacing: 0.4,
              ),
            ),
            const SizedBox(width: AppSpacing.xs),
            Text(
              '$count',
              style: AppTextStyles.caption(scheme).copyWith(
                fontWeight: FontWeight.w600,
                color: scheme.onSurfaceVariant.withValues(alpha: 0.8),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
