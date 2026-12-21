import 'package:dobuilder_app_kit/core/reminder_relative_time.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('parseReminderRelativeDuration', () {
    test('parses common Chinese relative times', () {
      expect(
        parseReminderRelativeDuration('5 分钟后'),
        const Duration(minutes: 5),
      );
      expect(
        parseReminderRelativeDuration('十分钟后'),
        const Duration(minutes: 10),
      );
      expect(parseReminderRelativeDuration('2天后'), const Duration(days: 2));
      expect(parseReminderRelativeDuration('两天后'), const Duration(days: 2));
      expect(
        parseReminderRelativeDuration('一小时三十分后'),
        const Duration(minutes: 90),
      );
    });

    test('parses half, compound and week expressions', () {
      expect(
        parseReminderRelativeDuration('半小时后'),
        const Duration(minutes: 30),
      );
      expect(
        parseReminderRelativeDuration('1 小时 30 分钟后'),
        const Duration(minutes: 90),
      );
      expect(parseReminderRelativeDuration('一周后'), const Duration(days: 7));
      expect(
        parseReminderRelativeDuration('在90秒后'),
        const Duration(seconds: 90),
      );
    });

    test('rejects malformed, zero and overly long expressions', () {
      for (final raw in <String>[
        '',
        '5 分钟',
        '5分钟后多余',
        '很久以后',
        '-5 分钟后',
        '零分钟后',
        '11 年后',
        '一半小时后',
      ]) {
        expect(
          () => parseReminderRelativeDuration(raw),
          throwsA(isA<ReminderRelativeTimeException>()),
          reason: raw,
        );
      }
      expect(
        () => parseReminderRelativeDuration(null),
        throwsA(isA<ReminderRelativeTimeException>()),
      );
    });
  });

  test('resolveReminderRelativeTime anchors to the given clock', () {
    final now = DateTime(2026, 12, 7, 23, 30);
    expect(
      resolveReminderRelativeTime('五分钟后', now),
      DateTime(2026, 12, 7, 23, 35),
    );
    expect(
      resolveReminderRelativeTime('2 天后', now),
      DateTime(2026, 12, 9, 23, 30),
    );
  });

  test('formatReminderRelativeDuration keeps a short Chinese label', () {
    expect(formatReminderRelativeDuration(const Duration(minutes: 5)), '5 分钟后');
    expect(formatReminderRelativeDuration(const Duration(hours: 1)), '1 小时后');
    expect(formatReminderRelativeDuration(const Duration(days: 2)), '2 天后');
    expect(
      formatReminderRelativeDuration(const Duration(minutes: 90)),
      '90 分钟后',
    );
  });
}
