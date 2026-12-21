import 'package:dobuilder_reminder_core/dobuilder_reminder_core.dart';
import 'package:test/test.dart';

void main() {
  final now = DateTime(2026, 12, 14, 9);

  test('相对时间与绝对时间二选一', () {
    final request = parseReminderRequest(<String, dynamic>{
      'message': '喝水',
      'in': '5 分钟后',
    }, now: now);
    expect(request.message, '喝水');
    expect(request.scheduledAt, now.add(const Duration(minutes: 5)));

    expect(
      () => parseReminderRequest(<String, dynamic>{'message': '喝水'}, now: now),
      throwsA(isA<ReminderArgumentException>()),
    );
    expect(
      () => parseReminderRequest(<String, dynamic>{
        'message': '喝水',
        'in': '5 分钟后',
        'scheduledAt': '2026-12-14T10:00:00',
      }, now: now),
      throwsA(isA<ReminderArgumentException>()),
    );
  });

  test('兼容 delay 别名并校验上限', () {
    final request = parseReminderRequest(<String, dynamic>{
      'message': '喝水',
      'delay': '十分钟后',
    }, now: now);
    expect(request.scheduledAt, now.add(const Duration(minutes: 10)));

    expect(
      () => parseReminderRequest(<String, dynamic>{
        'message': 'x' * 81,
        'in': '5 分钟后',
      }, now: now),
      throwsA(isA<ReminderArgumentException>()),
    );
    expect(
      () => parseReminderRequest(<String, dynamic>{
        'message': '喝水',
        'in': '5 分钟后',
        'tags': List<String>.generate(9, (index) => 't$index'),
      }, now: now),
      throwsA(isA<ReminderArgumentException>()),
    );
  });

  test('绝对时间必须晚于当前时间', () {
    expect(
      () => parseReminderRequest(<String, dynamic>{
        'message': '喝水',
        'scheduledAt': '2026-12-14T08:00:00',
      }, now: now),
      throwsA(isA<ReminderArgumentException>()),
    );
  });
}
