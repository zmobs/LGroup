import 'package:lgroup_reminder_core/lgroup_reminder_core.dart';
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

  test('message 上限 64 字', () {
    final ok = parseReminderRequest(<String, dynamic>{
      'message': 'x' * ReminderLimits.titleMaxLength,
      'in': '5 分钟后',
    }, now: now);
    expect(ok.message.length, 64);
    expect(
      () => parseReminderRequest(<String, dynamic>{
        'message': 'x' * (ReminderLimits.titleMaxLength + 1),
        'in': '5 分钟后',
      }, now: now),
      throwsA(isA<ReminderArgumentException>()),
    );
  });

  test('delivery 与 runOn 可选，非法值拒绝', () {
    final request = parseReminderRequest(<String, dynamic>{
      'message': '喝水',
      'in': '5 分钟后',
      'delivery': 'sound',
      'runOn': <String, dynamic>{'scope': 'all'},
    }, now: now);
    expect(request.delivery, ReminderDelivery.sound);
    expect(request.runOn?.isAll, isTrue);

    final bound = parseReminderRequest(
      <String, dynamic>{'message': '喝水', 'in': '5 分钟后'},
      now: now,
      defaultDeviceId: 'dev_abc',
    );
    expect(bound.runOn?.deviceId, 'dev_abc');
    expect(bound.delivery, isNull);

    expect(
      () => parseReminderRequest(<String, dynamic>{
        'message': '喝水',
        'in': '5 分钟后',
        'delivery': 'popup',
      }, now: now),
      throwsA(isA<ReminderArgumentException>()),
    );
  });
}
