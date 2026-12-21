import 'package:dobuilder_calendar_core/dobuilder_calendar_core.dart';
import 'package:test/test.dart';

void main() {
  group('日历规则', () {
    test('工作日 09:15 按北京时间计算', () {
      final schedule = RecurrenceSchedule.calendar(
        times: const ['09:15'],
        weekdays: const {1, 2, 3, 4, 5},
      );
      // 北京时间 2026-12-21 08:00（周一）。
      final after = DateTime.utc(2026, 12, 21, 0, 0);
      final next = schedule.nextOccurrence(after);
      expect(next, DateTime.utc(2026, 12, 21, 1, 15));
    });

    test('错过当天时间后顺延到下一个工作日', () {
      final schedule = RecurrenceSchedule.calendar(
        times: const ['09:15'],
        weekdays: const {1, 2, 3, 4, 5},
      );
      final after = DateTime.utc(2026, 12, 21, 1, 16);
      final next = schedule.nextOccurrence(after);
      expect(next, DateTime.utc(2026, 12, 22, 1, 15));
    });

    test('法定节假日跳过，调休周末执行', () {
      final holidays = HolidayDataSet(
        id: 'cn-workday',
        version: 'test',
        coverageStart: '2026-01-01',
        coverageEnd: '2026-12-31',
        holidays: const {'2026-12-21'},
        workdays: const {'2026-12-26'},
      );
      final schedule = RecurrenceSchedule.calendar(
        times: const ['09:15'],
        weekdays: const {1, 2, 3, 4, 5},
      );
      final after = DateTime.utc(2026, 12, 20, 0, 0);
      // 周一放假，顺延到周二。
      expect(
        schedule.nextOccurrence(after, workdays: holidays),
        DateTime.utc(2026, 12, 22, 1, 15),
      );
      // 周六调休上班，从周五之后应该落在周六。
      final fridayAfter = DateTime.utc(2026, 12, 25, 2, 0);
      expect(
        schedule.nextOccurrence(fridayAfter, workdays: holidays),
        DateTime.utc(2026, 12, 26, 1, 15),
      );
    });

    test('节假日数据未覆盖时不给下一次触发', () {
      final holidays = HolidayDataSet(
        id: 'cn-workday',
        version: 'test',
        coverageStart: '2026-01-01',
        coverageEnd: '2026-12-31',
      );
      final schedule = RecurrenceSchedule.calendar(times: const ['09:15']);
      final after = DateTime.utc(2027, 1, 1, 0, 0);
      expect(schedule.nextOccurrence(after, workdays: holidays), isNull);
    });

    test('JSON 往返保留日历字段', () {
      final schedule = RecurrenceSchedule.calendar(
        times: const ['09:15', '18:00'],
        weekdays: const {1, 2, 3},
        skipDates: const {'2026-10-01'},
        extraDates: const {'2026-10-11'},
      );
      final parsed = RecurrenceSchedule.fromJson(schedule.toJson());
      expect(parsed, isNotNull);
      expect(parsed!.kind, ScheduleKind.calendar);
      expect(parsed.times.map((time) => time.label), ['09:15', '18:00']);
      expect(parsed.weekdays, {1, 2, 3});
      expect(parsed.skipDates, {'2026-10-01'});
      expect(parsed.extraDates, {'2026-10-11'});
    });

    test('固定间隔与手动周期', () {
      final interval = RecurrenceSchedule.interval(const Duration(minutes: 15));
      expect(
        interval.nextOccurrence(DateTime.utc(2026, 1, 1)),
        DateTime.utc(2026, 1, 1, 0, 15),
      );
      expect(
        RecurrenceSchedule.manual().nextOccurrence(DateTime.utc(2026, 1, 1)),
        isNull,
      );
    });
  });

  group('月网格', () {
    test('周一开始并补齐整周', () {
      final month = buildCalendarMonth(DateTime(2026, 12));
      expect(month.cells.length % 7, 0);
      expect(month.cells.first.date.weekday, DateTime.monday);
      expect(month.cells.first.inMonth, isFalse);
      expect(month.daysInMonth, 31);
    });
  });
}
