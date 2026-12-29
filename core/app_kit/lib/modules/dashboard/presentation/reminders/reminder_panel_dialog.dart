import 'package:flutter/material.dart';

import '../../../../composition/app_scope.dart';
import '../../../../core/design_tokens.dart';
import '../../../../models/diary_reminder.dart';
import 'reminder_dialog.dart';
import '../../application/reminder_service.dart';
import '../../../../widgets/empty_state.dart';
import 'reminder_format.dart';

/// 打开提醒面板的全部待提醒列表。
///
/// 首页卡片点击和插件页的「查看全部提醒」共用这个入口。
Future<void> showReminderPanelDialog(
  BuildContext context, {
  ReminderService? reminders,
}) {
  return showDialog<void>(
    context: context,
    builder: (_) => ReminderPanelDialog(reminders: reminders),
  );
}

/// 列出提醒，分「待提醒」和「历史」两个页签。
///
/// 待提醒按计划时间从近到远；历史为已完成/已通知的提醒，按触发时间从近到远。
class ReminderPanelDialog extends StatefulWidget {
  const ReminderPanelDialog({super.key, this.reminders});

  final ReminderService? reminders;

  @override
  State<ReminderPanelDialog> createState() => _ReminderPanelDialogState();
}

class _ReminderPanelDialogState extends State<ReminderPanelDialog> {
  /// 0 = 待提醒，1 = 历史。
  int _tab = 0;

  ReminderService? _resolve(BuildContext context) {
    return widget.reminders ?? AppScope.maybeOf(context)?.diaryReminders;
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final service = _resolve(context);
    return Dialog(
      insetPadding: const EdgeInsets.all(32),
      backgroundColor: scheme.surface,
      surfaceTintColor: Colors.transparent,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppRadii.lg + 4),
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 600, maxHeight: 560),
        child: SizedBox(
          width: 600,
          child: ListenableBuilder(
            listenable: Listenable.merge([?service]),
            builder: (context, _) {
              final now = DateTime.now();
              final all = service?.reminders ?? const <DiaryReminder>[];
              final pending = upcomingReminders(all);
              final history = historyReminders(all);
              final showingHistory = _tab == 1;
              final items = showingHistory ? history : pending;
              return Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _buildHeader(context, scheme, showingHistory),
                  Divider(
                    height: 1,
                    color: scheme.outlineVariant.withValues(alpha: 0.4),
                  ),
                  _buildTabs(
                    scheme,
                    showingHistory: showingHistory,
                    pendingCount: pending.length,
                    historyCount: history.length,
                  ),
                  Divider(
                    height: 1,
                    color: scheme.outlineVariant.withValues(alpha: 0.4),
                  ),
                  if (service == null)
                    const EmptyState(
                      icon: Icons.alarm_off_rounded,
                      title: '提醒服务未就绪',
                      message: '',
                      compact: true,
                    )
                  else if (items.isEmpty)
                    EmptyState(
                      icon: showingHistory
                          ? Icons.history_rounded
                          : Icons.alarm_off_rounded,
                      title: showingHistory ? '还没有历史信息' : '还没有待处理信息',
                      message: showingHistory
                          ? '完成或触发过的提醒会出现在这里。'
                          : '到日记页的「提醒」里添加一条吧。',
                      compact: true,
                    )
                  else
                    Flexible(
                      child: ListView.separated(
                        shrinkWrap: true,
                        padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
                        itemCount: items.length,
                        separatorBuilder: (_, _) =>
                            const SizedBox(height: AppSpacing.sm),
                        itemBuilder: (context, index) => _ReminderRow(
                          reminder: items[index],
                          now: now,
                          isHistory: showingHistory,
                          onEdit: showingHistory || items[index].isNotice
                              ? null
                              : () =>
                                    _openEditor(context, service, items[index]),
                        ),
                      ),
                    ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }

  /// 点击某条提醒后打开它的编辑表单；编辑弹窗叠在全部提醒之上，
  /// 保存后列表面板会通过服务监听自动刷新。
  Future<void> _openEditor(
    BuildContext context,
    ReminderService service,
    DiaryReminder reminder,
  ) {
    return showDialog<void>(
      context: context,
      builder: (_) => ReminderDialog(
        service: service,
        date: reminder.scheduledAt,
        initialEditReminderId: reminder.id,
      ),
    );
  }

  Widget _buildHeader(
    BuildContext context,
    ColorScheme scheme,
    bool showingHistory,
  ) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 16, 12, 12),
      child: Row(
        children: [
          Container(
            width: 38,
            height: 38,
            decoration: BoxDecoration(
              color: scheme.tertiary.withValues(alpha: 0.14),
              borderRadius: BorderRadius.circular(AppRadii.md),
            ),
            alignment: Alignment.center,
            child: Icon(Icons.alarm_rounded, size: 20, color: scheme.tertiary),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '全部信息',
                  style: TextStyle(
                    fontSize: AppTextSizes.titleLarge,
                    fontWeight: FontWeight.w700,
                    color: scheme.onSurface,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  showingHistory ? '历史信息 · 按触发时间从近到远' : '待处理 · 按计划时间从近到远',
                  style: TextStyle(
                    fontSize: AppTextSizes.small,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
          Tooltip(
            message: '关闭',
            child: IconButton(
              onPressed: () => Navigator.of(context).pop(),
              icon: const Icon(Icons.close_rounded, size: 20),
              visualDensity: VisualDensity.compact,
            ),
          ),
        ],
      ),
    );
  }

  /// 待提醒 / 历史 两个页签，带各自数量。
  Widget _buildTabs(
    ColorScheme scheme, {
    required bool showingHistory,
    required int pendingCount,
    required int historyCount,
  }) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
      child: Row(
        children: [
          Expanded(
            child: _TabChip(
              label: '待处理 $pendingCount',
              selected: !showingHistory,
              onTap: () => setState(() => _tab = 0),
            ),
          ),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: _TabChip(
              label: '历史 $historyCount',
              selected: showingHistory,
              onTap: () => setState(() => _tab = 1),
            ),
          ),
        ],
      ),
    );
  }
}

/// 面板顶部的一个切换页签。
class _TabChip extends StatelessWidget {
  const _TabChip({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(AppRadii.md),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 120),
        padding: const EdgeInsets.symmetric(vertical: 8),
        decoration: BoxDecoration(
          color: selected
              ? scheme.tertiary.withValues(alpha: 0.14)
              : scheme.surfaceContainerLow,
          borderRadius: BorderRadius.circular(AppRadii.md),
          border: Border.all(
            color: selected
                ? scheme.tertiary.withValues(alpha: 0.45)
                : scheme.outlineVariant.withValues(alpha: 0.35),
          ),
        ),
        child: Text(
          label,
          textAlign: TextAlign.center,
          style: TextStyle(
            fontSize: AppTextSizes.small,
            fontWeight: FontWeight.w700,
            color: selected ? scheme.tertiary : scheme.onSurfaceVariant,
          ),
        ),
      ),
    );
  }
}

/// 一条提醒。整行可点击编辑；历史模式只读，显示触发时间。
class _ReminderRow extends StatefulWidget {
  const _ReminderRow({
    required this.reminder,
    required this.now,
    required this.onEdit,
    this.isHistory = false,
  });

  final DiaryReminder reminder;
  final DateTime now;
  final VoidCallback? onEdit;
  final bool isHistory;

  @override
  State<_ReminderRow> createState() => _ReminderRowState();
}

class _ReminderRowState extends State<_ReminderRow> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final reminder = widget.reminder;
    final isHistory = widget.isHistory;
    final remaining = reminder.scheduledAt.difference(widget.now);
    final overdue = !isHistory && remaining <= Duration.zero;
    final awaiting = !isHistory && reminder.isAwaitingAck;
    final accent = isHistory
        ? scheme.tertiary
        : (overdue ? scheme.error : scheme.tertiary);
    final momentLine = isHistory
        ? formatReminderMoment(reminderFiredAt(reminder), widget.now)
        : formatReminderMoment(reminder.scheduledAt, widget.now);
    final badgeText = isHistory
        ? '已完成'
        : awaiting
        ? '待确认'
        : formatReminderCountdown(remaining);
    final canEdit = widget.onEdit != null;
    return MouseRegion(
      onEnter: canEdit ? (_) => setState(() => _hovered = true) : null,
      onExit: canEdit ? (_) => setState(() => _hovered = false) : null,
      cursor: canEdit ? SystemMouseCursors.click : SystemMouseCursors.basic,
      child: GestureDetector(
        onTap: widget.onEdit,
        behavior: HitTestBehavior.opaque,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 120),
          padding: const EdgeInsets.fromLTRB(12, 10, 10, 10),
          decoration: BoxDecoration(
            color: _hovered
                ? scheme.surfaceContainerHigh.withValues(alpha: 0.7)
                : scheme.surfaceContainerLow,
            borderRadius: BorderRadius.circular(AppRadii.lg),
            border: Border.all(
              color: _hovered
                  ? scheme.primary.withValues(alpha: 0.35)
                  : scheme.outlineVariant.withValues(alpha: 0.35),
            ),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Container(
                width: 36,
                height: 36,
                decoration: BoxDecoration(
                  color: accent.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(AppRadii.md),
                ),
                alignment: Alignment.center,
                child: Icon(
                  isHistory
                      ? Icons.check_circle_outline_rounded
                      : (overdue
                            ? Icons.notification_important_rounded
                            : Icons.alarm_rounded),
                  size: 18,
                  color: accent,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            reminder.message,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: AppTextSizes.bodyLarge,
                              fontWeight: FontWeight.w600,
                              color: scheme.onSurface,
                            ),
                          ),
                        ),
                        if (reminder.remindDaily) ...[
                          const SizedBox(width: 5),
                          Tooltip(
                            message: '未到提醒日期前，每天提醒一次',
                            child: Icon(
                              Icons.repeat_rounded,
                              size: 13,
                              color: scheme.tertiary,
                            ),
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: 2),
                    Text(
                      momentLine,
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
              const SizedBox(width: 10),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                decoration: BoxDecoration(
                  color: accent.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(AppRadii.sm),
                ),
                child: Text(
                  badgeText,
                  maxLines: 1,
                  style: TextStyle(
                    fontSize: AppTextSizes.caption,
                    fontWeight: FontWeight.w700,
                    color: accent,
                  ),
                ),
              ),
              AnimatedOpacity(
                duration: const Duration(milliseconds: 120),
                opacity: _hovered && canEdit ? 1 : 0,
                child: Padding(
                  padding: const EdgeInsets.only(left: 6),
                  child: Icon(
                    Icons.edit_outlined,
                    size: 16,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
