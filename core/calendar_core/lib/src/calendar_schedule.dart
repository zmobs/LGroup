/// 观测周期与日历重复规则。
///
/// v1 支持固定间隔、每天时刻、日历规则与手动四种；日历规则精确到分钟，
/// 统一按北京时间计算，不跟随设备时区。
library;

import 'holiday_calendar.dart';

/// 千里眼当前唯一支持的时区。
const String beijingTimeZone = 'Asia/Shanghai';

enum ScheduleKind { interval, daily, calendar, manual }

/// 插件声明的周期可改性。
enum ScheduleEditableMode { none, range, free }

class ScheduleEditable {
  const ScheduleEditable._({
    required this.mode,
    this.minInterval,
    this.maxInterval,
  });

  const ScheduleEditable.none() : this._(mode: ScheduleEditableMode.none);

  const ScheduleEditable.free() : this._(mode: ScheduleEditableMode.free);

  factory ScheduleEditable.range({
    required Duration minInterval,
    required Duration maxInterval,
  }) {
    if (minInterval <= Duration.zero || maxInterval < minInterval) {
      throw ArgumentError('周期范围不合法：$minInterval – $maxInterval');
    }
    return ScheduleEditable._(
      mode: ScheduleEditableMode.range,
      minInterval: minInterval,
      maxInterval: maxInterval,
    );
  }

  static ScheduleEditable? fromJson(Object? raw) {
    if (raw is! Map) {
      return null;
    }
    final mode = raw['mode'];
    if (mode == 'none') {
      return const ScheduleEditable.none();
    }
    if (mode == 'free') {
      return const ScheduleEditable.free();
    }
    final min = raw['minSeconds'];
    final max = raw['maxSeconds'];
    if (mode == 'range' && min is num && max is num) {
      return ScheduleEditable.range(
        minInterval: Duration(seconds: min.toInt()),
        maxInterval: Duration(seconds: max.toInt()),
      );
    }
    return null;
  }

  final ScheduleEditableMode mode;

  /// `range` 模式下的最短间隔。
  final Duration? minInterval;

  /// `range` 模式下的最长间隔。
  final Duration? maxInterval;

  bool allows(Duration duration) {
    switch (mode) {
      case ScheduleEditableMode.none:
      case ScheduleEditableMode.free:
        return true;
      case ScheduleEditableMode.range:
        return duration >= (minInterval ?? Duration.zero) &&
            duration <= (maxInterval ?? duration);
    }
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'mode': mode.name,
    if (minInterval != null) 'minSeconds': minInterval!.inSeconds,
    if (maxInterval != null) 'maxSeconds': maxInterval!.inSeconds,
  };
}

class CalendarTime implements Comparable<CalendarTime> {
  const CalendarTime(this.hour, this.minute)
    : assert(hour >= 0 && hour <= 23),
      assert(minute >= 0 && minute <= 59);

  static CalendarTime parse(String value) {
    final match = RegExp(r'^(\d{1,2}):(\d{2})$').firstMatch(value.trim());
    if (match == null) {
      throw FormatException('时间必须是 HH:mm：$value');
    }
    final hour = int.parse(match.group(1)!);
    final minute = int.parse(match.group(2)!);
    if (hour > 23 || minute > 59) {
      throw FormatException('时间超出范围：$value');
    }
    return CalendarTime(hour, minute);
  }

  final int hour;
  final int minute;

  String get label =>
      '${hour.toString().padLeft(2, '0')}:'
      '${minute.toString().padLeft(2, '0')}';

  @override
  int compareTo(CalendarTime other) {
    final byHour = hour.compareTo(other.hour);
    return byHour != 0 ? byHour : minute.compareTo(other.minute);
  }

  @override
  bool operator ==(Object other) =>
      other is CalendarTime && other.hour == hour && other.minute == minute;

  @override
  int get hashCode => Object.hash(hour, minute);

  @override
  String toString() => label;
}

/// 一条观测周期。
class RecurrenceSchedule {
  RecurrenceSchedule._({
    required this.kind,
    this.interval,
    List<CalendarTime> times = const <CalendarTime>[],
    Set<int> weekdays = const <int>{},
    Set<int> daysOfMonth = const <int>{},
    Set<int> months = const <int>{},
    this.timezone = beijingTimeZone,
    this.calendarId,
    Set<String> skipDates = const <String>{},
    Set<String> extraDates = const <String>{},
  }) : times = List<CalendarTime>.unmodifiable(
         <CalendarTime>[...times]..sort((a, b) => a.compareTo(b)),
       ),
       weekdays = Set<int>.unmodifiable(weekdays),
       daysOfMonth = Set<int>.unmodifiable(daysOfMonth),
       months = Set<int>.unmodifiable(months),
       skipDates = Set<String>.unmodifiable(skipDates),
       extraDates = Set<String>.unmodifiable(extraDates);

  factory RecurrenceSchedule.interval(Duration interval) {
    if (interval <= Duration.zero) {
      throw ArgumentError.value(interval, 'interval', '周期必须大于 0');
    }
    return RecurrenceSchedule._(
      kind: ScheduleKind.interval,
      interval: interval,
    );
  }

  factory RecurrenceSchedule.daily(List<String> times) {
    final parsed = <CalendarTime>[
      for (final value in times) CalendarTime.parse(value),
    ];
    if (parsed.isEmpty) {
      throw ArgumentError('每天时刻至少需要一个时间');
    }
    return RecurrenceSchedule._(kind: ScheduleKind.daily, times: parsed);
  }

  factory RecurrenceSchedule.calendar({
    required List<String> times,
    Set<int> weekdays = const <int>{1, 2, 3, 4, 5},
    Set<int> daysOfMonth = const <int>{},
    Set<int> months = const <int>{},
    String calendarId = 'cn-workday',
    Set<String> skipDates = const <String>{},
    Set<String> extraDates = const <String>{},
    String timezone = beijingTimeZone,
  }) {
    final parsed = <CalendarTime>[
      for (final value in times) CalendarTime.parse(value),
    ];
    if (parsed.isEmpty) {
      throw ArgumentError('日历规则至少需要一个时间');
    }
    if (timezone != beijingTimeZone) {
      throw ArgumentError('千里眼 v1 只支持 $beijingTimeZone，收到 $timezone');
    }
    return RecurrenceSchedule._(
      kind: ScheduleKind.calendar,
      times: parsed,
      weekdays: weekdays,
      daysOfMonth: daysOfMonth,
      months: months,
      timezone: timezone,
      calendarId: calendarId,
      skipDates: skipDates,
      extraDates: extraDates,
    );
  }

  factory RecurrenceSchedule.manual() =>
      RecurrenceSchedule._(kind: ScheduleKind.manual);

  static RecurrenceSchedule? fromJson(Object? raw) {
    if (raw is! Map) {
      return null;
    }
    final kind = raw['kind'];
    if (kind == 'manual') {
      return RecurrenceSchedule.manual();
    }
    if (kind == 'interval') {
      final seconds = raw['seconds'];
      if (seconds is num && seconds > 0) {
        return RecurrenceSchedule.interval(Duration(seconds: seconds.toInt()));
      }
      return null;
    }
    final rawTimes = raw['times'] ?? raw['time'];
    final times = <String>[
      if (rawTimes is String) rawTimes,
      if (rawTimes is List)
        for (final item in rawTimes)
          if (item is String) item,
    ];
    if (times.isEmpty) {
      return null;
    }
    if (kind == 'daily') {
      return RecurrenceSchedule.daily(times);
    }
    if (kind == 'calendar') {
      Set<int> ints(Object? value, {required int min, required int max}) {
        if (value is! List) {
          return const <int>{};
        }
        return <int>{
          for (final item in value)
            if (item is num && item.toInt() >= min && item.toInt() <= max)
              item.toInt(),
        };
      }

      final weekdays = ints(raw['weekdays'], min: 1, max: 7);
      final daysOfMonth = ints(raw['daysOfMonth'], min: 1, max: 31);
      final months = ints(raw['months'], min: 1, max: 12);
      Set<String> dates(Object? value) {
        if (value is! List) {
          return const <String>{};
        }
        return <String>{
          for (final item in value)
            if (item is String && RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(item))
              item,
        };
      }

      final timezone = raw['timezone'];
      return RecurrenceSchedule.calendar(
        times: times,
        weekdays: weekdays.isEmpty ? const <int>{1, 2, 3, 4, 5} : weekdays,
        daysOfMonth: daysOfMonth,
        months: months,
        calendarId: raw['calendar'] is String
            ? raw['calendar'] as String
            : 'cn-workday',
        skipDates: dates(raw['skipDates'] ?? raw['skip']),
        extraDates: dates(raw['extraDates'] ?? raw['extra']),
        timezone: timezone is String && timezone.isNotEmpty
            ? timezone
            : beijingTimeZone,
      );
    }
    return null;
  }

  final ScheduleKind kind;

  /// 固定间隔；仅 [ScheduleKind.interval] 使用。
  final Duration? interval;

  final List<CalendarTime> times;
  final Set<int> weekdays;
  final Set<int> daysOfMonth;
  final Set<int> months;
  final String timezone;
  final String? calendarId;
  final Set<String> skipDates;
  final Set<String> extraDates;

  bool get isManual => kind == ScheduleKind.manual;

  bool get isPull => kind != ScheduleKind.manual;

  /// 计算严格晚于 [after] 的下一次触发。
  ///
  /// 返回 UTC 时刻；`interval` 直接返回 `after + interval`，由调度服务结合
  /// 上次执行时间使用。日历规则统一按北京时间构造，再换算成时刻。
  DateTime? nextOccurrence(DateTime after, {WorkdayCalendar? workdays}) {
    if (kind == ScheduleKind.manual) {
      return null;
    }
    if (kind == ScheduleKind.interval) {
      return after.add(interval!);
    }
    final afterWall = after.toUtc().add(beijingOffset);
    final start = DateTime.utc(afterWall.year, afterWall.month, afterWall.day);
    // 三年足以覆盖按月份/日期定义的规则；找不到就视为没有下一次。
    const maxDays = 366 * 3;
    for (var offset = 0; offset <= maxDays; offset++) {
      final day = start.add(Duration(days: offset));
      if (!isDateEligible(day, workdays: workdays)) {
        continue;
      }
      for (final time in times) {
        final candidate = DateTime.utc(
          day.year,
          day.month,
          day.day,
          time.hour,
          time.minute,
        );
        if (candidate.isAfter(afterWall)) {
          return candidate.subtract(beijingOffset);
        }
      }
    }
    return null;
  }

  /// 某一天（按北京时间墙钟）是否满足规则。
  bool isDateEligible(DateTime day, {WorkdayCalendar? workdays}) {
    final year = day.year;
    final month = day.month;
    final dayOfMonth = day.day;
    final key =
        '${year.toString().padLeft(4, '0')}-${month.toString().padLeft(2, '0')}-${dayOfMonth.toString().padLeft(2, '0')}';
    if (skipDates.contains(key)) {
      return false;
    }
    if (months.isNotEmpty && !months.contains(month)) {
      return false;
    }
    if (daysOfMonth.isNotEmpty && !daysOfMonth.contains(dayOfMonth)) {
      return false;
    }
    if (kind == ScheduleKind.daily) {
      return true;
    }
    if (kind != ScheduleKind.calendar) {
      return false;
    }
    if (extraDates.contains(key)) {
      return true;
    }
    final holiday = workdays;
    if (calendarId != null && holiday != null) {
      if (!holiday.coversDate(year, month, dayOfMonth)) {
        return false;
      }
      return holiday.isWorkdayDate(year, month, dayOfMonth);
    }
    return weekdays.contains(DateTime.utc(year, month, dayOfMonth).weekday);
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'kind': kind.name,
    if (interval != null) 'seconds': interval!.inSeconds,
    if (times.isNotEmpty)
      'times': <String>[for (final time in times) time.label],
    if (weekdays.isNotEmpty) 'weekdays': weekdays.toList()..sort(),
    if (daysOfMonth.isNotEmpty) 'daysOfMonth': daysOfMonth.toList()..sort(),
    if (months.isNotEmpty) 'months': months.toList()..sort(),
    if (kind == ScheduleKind.calendar) ...<String, Object?>{
      'timezone': timezone,
      if (calendarId != null) 'calendar': calendarId!,
      if (skipDates.isNotEmpty) 'skipDates': skipDates.toList()..sort(),
      if (extraDates.isNotEmpty) 'extraDates': extraDates.toList()..sort(),
    },
  };
}
