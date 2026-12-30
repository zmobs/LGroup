import 'package:lgroup_reminder_core/lgroup_reminder_core.dart'
    show ReminderDelivery, RunOn;

import '../../../../core/reminder_sources.dart';
import '../../../../models/diary_reminder.dart';
import '../../domain/attention_rule.dart';
import '../../domain/reminder_delivery_mapping.dart';
import '../../domain/reminder_preferences.dart';
import 'reminder_format.dart';
import 'reminder_list.dart';

/// 把一条提醒/通知投影成信息列表行，供信息页与横幅点击复用。
ReminderListItem reminderListItemFromReminder(
  DiaryReminder reminder,
  ReminderPreferences? prefs,
  DateTime now,
) {
  final overdue =
      !reminder.isNotice &&
      !reminder.isDone &&
      !reminder.scheduledAt.isAfter(now);
  final state = reminder.isDone
      ? ReminderItemState.done
      : reminder.isAwaitingAck || overdue
      ? ReminderItemState.awaiting
      : ReminderItemState.upcoming;
  final moment = reminder.createdAt ?? reminder.scheduledAt;
  final sender = ReminderSenderCatalog.resolve(
    reminder.sender,
    reminder.source,
  );
  return ReminderListItem(
    key: 'reminder:${reminder.id}',
    kind: reminder.isNotice ? ReminderItemKind.notice : ReminderItemKind.timer,
    state: state,
    title: reminder.message,
    detail: reminder.isNotice ? reminder.body : '',
    sender: sender,
    sourceRaw: reminder.source,
    sourceLabel: ReminderSourceCatalog.resolve(reminder.source).displayLabel,
    scopeLabel: formatReminderScopeLabel(reminder.runOn),
    triggerLabel: reminder.isNotice
        ? '投递即触发'
        : reminder.scheduledAt.isBefore(now) && !reminder.isDone
        ? '已到点'
        : formatReminderMoment(reminder.scheduledAt, now),
    deliveryLabel: reminder.isNotice
        ? '—'
        : _deliveryLabel(reminder.delivery, prefs),
    momentLabel: formatReminderMoment(moment, now),
    sortAt: reminder.isNotice ? moment : reminder.scheduledAt,
    senderMuted: prefs?.isSenderMuted(sender.id) ?? false,
    reminder: reminder,
  );
}

String formatReminderScopeLabel(RunOn? runOn) {
  if (runOn == null) {
    return '未限制';
  }
  return runOn.isAll ? '所有设备' : '指定设备';
}

String _deliveryLabel(ReminderDelivery? delivery, ReminderPreferences? prefs) {
  final explicit = reminderDeliveryLabel(delivery);
  if (explicit != null) {
    return explicit;
  }
  return prefs == null ? '默认' : '默认·${prefs.defaultDelivery.label}';
}
