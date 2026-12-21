import 'package:dobuilder_task_core/dobuilder_task_core.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('IntervalTrigger', () {
    test('下一次 = 现在 + 间隔', () {
      final from = DateTime(2026, 1, 1, 9);
      const trigger = IntervalTrigger(Duration(minutes: 10));
      expect(trigger.nextRunAfter(from), from.add(const Duration(minutes: 10)));
    });

    test('非法间隔回退 30 分钟并按回退值比较', () {
      const zero = IntervalTrigger(Duration.zero);
      const fallback = IntervalTrigger(Duration(minutes: 30));
      expect(zero.normalizedInterval, const Duration(minutes: 30));
      expect(zero, fallback);
      expect(
        zero.nextRunAfter(DateTime(2026, 1, 1)),
        DateTime(2026, 1, 1, 0, 30),
      );
    });

    test('JSON 往返', () {
      const trigger = IntervalTrigger(Duration(hours: 2));
      final restored = AutomationTrigger.fromJson(trigger.toJson());
      expect(restored, trigger);
    });
  });

  group('DailyTimesTrigger 规范化', () {
    test('去重升序，兼容一位小时；非法项过滤', () {
      expect(
        DailyTimesTrigger.normalizeTimes([
          '9:05',
          '08:00',
          '9:05',
          'bad',
          '25:00',
        ]),
        <String>['08:00', '09:05'],
      );
    });

    test('全部非法时回退每天 00:00', () {
      expect(DailyTimesTrigger.normalizeTimes(['', '24:00']), <String>[
        '00:00',
      ]);
    });

    test('weekdays 过滤越界值', () {
      expect(DailyTimesTrigger.normalizeWeekdays([0, 1, 7, 8]), <int>{1, 7});
    });
  });

  group('DailyTimesTrigger 触发点计算', () {
    test('今天还有未到的时点时对齐到今天', () {
      final from = DateTime(2026, 1, 1, 9);
      final trigger = DailyTimesTrigger(times: ['08:00', '18:00']);
      expect(trigger.nextRunAfter(from), DateTime(2026, 1, 1, 18));
    });

    test('今天时点全部已过时取明天第一个时点', () {
      final from = DateTime(2026, 1, 1, 23);
      final trigger = DailyTimesTrigger(times: ['08:00', '18:00']);
      expect(trigger.nextRunAfter(from), DateTime(2026, 1, 2, 8));
    });

    test('恰好等于当前时间的时点算已过（严格之后）', () {
      final from = DateTime(2026, 1, 1, 8);
      final trigger = DailyTimesTrigger(times: ['08:00']);
      expect(trigger.nextRunAfter(from), DateTime(2026, 1, 2, 8));
    });

    test('weekdays 只在匹配星期触发', () {
      // 2026-01-01 是周四，只在周五触发。
      final from = DateTime(2026, 1, 1, 9);
      final trigger = DailyTimesTrigger(times: ['08:00'], weekdays: [5]);
      expect(trigger.nextRunAfter(from), DateTime(2026, 1, 2, 8));
    });

    test('跨月对齐', () {
      final from = DateTime(2026, 1, 31, 23, 59);
      final trigger = DailyTimesTrigger(times: ['00:30']);
      expect(trigger.nextRunAfter(from), DateTime(2026, 2, 1, 0, 30));
    });

    test('JSON 往返与相等性', () {
      final trigger = DailyTimesTrigger(
        times: ['08:00', '20:00'],
        weekdays: [1, 5],
      );
      final restored = AutomationTrigger.fromJson(trigger.toJson());
      expect(restored, trigger);
      expect(
        DailyTimesTrigger(times: ['20:00', '08:00', '08:00'], weekdays: {5, 1}),
        trigger,
      );
      expect(
        DailyTimesTrigger(times: ['08:00']) ==
            DailyTimesTrigger(times: ['08:00'], weekdays: [1]),
        isFalse,
      );
    });

    test('kind 未知时按间隔回退解析', () {
      final restored = AutomationTrigger.fromJson(<String, Object?>{
        'kind': 'cron',
      });
      expect(restored, const IntervalTrigger(Duration(minutes: 30)));
    });
  });
}
