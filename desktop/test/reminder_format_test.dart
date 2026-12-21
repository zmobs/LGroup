import 'package:dobuilder_app_kit/models/diary_reminder.dart';
import 'package:dobuilder_app_kit/modules/dashboard/presentation/reminders/reminder_format.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final now = DateTime(2026, 11, 12, 8);

  DiaryReminder reminder(
    String id,
    Duration delay,
    String message, {
    bool done = false,
  }) {
    return DiaryReminder(
      id: id,
      scheduledAt: now.add(delay),
      message: message,
      status: done ? DiaryReminder.statusDone : DiaryReminder.statusPending,
    );
  }

  test('formats countdowns to hour precision', () {
    expect(
      formatReminderCountdown(const Duration(hours: 2, minutes: 30)),
      '2 小时',
    );
    expect(
      formatReminderCountdown(const Duration(days: 2, hours: 3)),
      '2 天 3 小时',
    );
    expect(formatReminderCountdown(const Duration(days: 4)), '4 天');
    expect(
      formatReminderCountdown(const Duration(minutes: 59, seconds: 59)),
      '不到 1 小时',
    );
    expect(formatReminderCountdown(Duration.zero), '已到时间');
    expect(formatReminderCountdown(const Duration(seconds: -20)), '已到时间');
  });

  test('formats relative reminder moments', () {
    expect(
      formatReminderMoment(DateTime(2026, 11, 12, 20, 5), now),
      '今天 20:05',
    );
    expect(formatReminderMoment(DateTime(2026, 11, 13, 9), now), '明天 09:00');
    expect(
      formatReminderMoment(DateTime(2026, 11, 15, 18, 30), now),
      '11-15 18:30',
    );
  });

  test('sorts pending reminders by scheduled time and drops done ones', () {
    final items = upcomingReminders([
      reminder('late', const Duration(days: 2), '交房租'),
      reminder('done', const Duration(hours: 1), '已完成', done: true),
      reminder('soon', const Duration(minutes: 10), '写周报'),
    ]);
    expect(items.map((item) => item.id).toList(), ['soon', 'late']);
  });

  test('history keeps only notified reminders, newest fired first', () {
    DiaryReminder fired(String id, DateTime scheduled, DateTime notified) {
      return DiaryReminder(
        id: id,
        scheduledAt: scheduled,
        message: id,
        status: DiaryReminder.statusDone,
        notifiedAt: notified,
      );
    }

    final items = historyReminders([
      reminder('pending', const Duration(days: 1), '待提醒'),
      fired(
        'a',
        now.subtract(const Duration(days: 5)),
        now.subtract(const Duration(days: 5)),
      ),
      fired(
        'b',
        now.subtract(const Duration(days: 2)),
        now.subtract(const Duration(hours: 3)),
      ),
      fired(
        'c',
        now.subtract(const Duration(days: 9)),
        now.subtract(const Duration(days: 1)),
      ),
    ]);
    // 按实际触发时间从近到远：b(3小时前) → c(1天前) → a(5天前)；pending 被过滤。
    expect(items.map((item) => item.id).toList(), ['b', 'c', 'a']);
  });
}
