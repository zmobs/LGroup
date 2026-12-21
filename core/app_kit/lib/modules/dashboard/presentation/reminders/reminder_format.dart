import '../../../../core/formatters.dart';
import '../../../../models/diary_reminder.dart';

/// 待提醒列表：去掉已完成的条目，按计划时间从近到远排序。
///
/// 已经到点、但用户还没确认的提醒仍然留在这里（横幅关掉不等于处理完），
/// 行内会用「待确认」标记；只有 [DiaryReminder.isDone] 才移入历史。
List<DiaryReminder> upcomingReminders(Iterable<DiaryReminder> reminders) {
  final pending = [
    for (final reminder in reminders)
      if (!reminder.isDone && !reminder.isCondition) reminder,
  ];
  pending.sort((a, b) => a.scheduledAt.compareTo(b.scheduledAt));
  return pending;
}

/// 一条提醒实际触发（或被完成）的时刻，用于历史排序与展示。
///
/// 到点通知和手动标记完成都会写 `notifiedAt`；旧数据可能只有 `completedAt`，
/// 再兜底到计划时间，保证历史行总能显示一个时刻。
DateTime reminderFiredAt(DiaryReminder reminder) {
  return reminder.notifiedAt ?? reminder.completedAt ?? reminder.scheduledAt;
}

/// 历史提醒列表：只保留已完成的条目，按触发时间从近到远排序。
///
/// 与 [upcomingReminders] 互补——数据同源，仅过滤条件相反。到点弹过但
/// 没确认的提醒仍在待提醒里，确认完成或手动标记后才进历史。
List<DiaryReminder> historyReminders(Iterable<DiaryReminder> reminders) {
  final done = [
    for (final reminder in reminders)
      if (reminder.isDone && !reminder.isCondition) reminder,
  ];
  done.sort((a, b) => reminderFiredAt(b).compareTo(reminderFiredAt(a)));
  return done;
}

/// 倒计时文案，只精确到小时。
///
/// 面板不需要秒级精度：不足 1 小时统一显示「不到 1 小时」，避免倒计时在
/// 卡片里每秒跳动。
String formatReminderCountdown(Duration remaining) {
  if (remaining <= Duration.zero) {
    return '已到时间';
  }
  final days = remaining.inDays;
  final hours = remaining.inHours % 24;
  if (days > 0) {
    return hours > 0 ? '$days 天 $hours 小时' : '$days 天';
  }
  if (hours > 0) {
    return '$hours 小时';
  }
  return '不到 1 小时';
}

/// 提醒日期标签：今天/明天显示相对日期，其余显示月-日。
String formatReminderMoment(DateTime scheduledAt, DateTime now) {
  final dayDiff = dateOnly(scheduledAt).difference(dateOnly(now)).inDays;
  final time =
      '${twoDigits(scheduledAt.hour)}:${twoDigits(scheduledAt.minute)}';
  if (dayDiff == 0) {
    return '今天 $time';
  }
  if (dayDiff == 1) {
    return '明天 $time';
  }
  if (dayDiff == -1) {
    return '昨天 $time';
  }
  if (scheduledAt.year == now.year) {
    return '${twoDigits(scheduledAt.month)}-${twoDigits(scheduledAt.day)} '
        '$time';
  }
  return '${scheduledAt.year}-${twoDigits(scheduledAt.month)}-'
      '${twoDigits(scheduledAt.day)}';
}
