/// 自动化任务「何时执行」的定义。
///
/// 只负责从给定时间推算下一次触发点，不负责落盘与调度；调度器每次触发后都
/// 用 [AutomationTrigger.nextRunAfter] 从「现在」重新计算 `nextRunAt`，因此
/// 错过多个周期时天然只补跑一次。
sealed class AutomationTrigger {
  const AutomationTrigger();

  /// 严格晚于 [from] 的最近一次触发时间（本地时区，按日历对齐）。
  DateTime nextRunAfter(DateTime from);

  Map<String, Object?> toJson();

  /// 从 JSON 还原；未知 kind 按固定间隔处理，保证旧数据可读。
  static AutomationTrigger fromJson(Map<String, Object?> json) {
    if (json['kind'] == 'dailyTimes') {
      return DailyTimesTrigger.fromJson(json);
    }
    final rawMinutes = json['minutes'];
    final minutes = rawMinutes is num && rawMinutes > 0
        ? rawMinutes.round()
        : IntervalTrigger.fallbackMinutes;
    return IntervalTrigger(Duration(minutes: minutes));
  }
}

/// 固定间隔触发：下一次 = 现在 + 间隔。
final class IntervalTrigger extends AutomationTrigger {
  const IntervalTrigger(this.interval);

  /// 间隔非法（0 或负数）时的回退值，与历史行为一致。
  static const int fallbackMinutes = 30;

  final Duration interval;

  Duration get normalizedInterval => interval.inSeconds > 0
      ? interval
      : const Duration(minutes: fallbackMinutes);

  @override
  DateTime nextRunAfter(DateTime from) => from.add(normalizedInterval);

  @override
  Map<String, Object?> toJson() => <String, Object?>{
    'kind': 'interval',
    'minutes': normalizedInterval.inMinutes,
  };

  @override
  bool operator ==(Object other) =>
      other is IntervalTrigger &&
      other.normalizedInterval == normalizedInterval;

  @override
  int get hashCode => normalizedInterval.hashCode;

  @override
  String toString() => 'IntervalTrigger(${normalizedInterval.inMinutes}min)';
}

/// 每天固定时点触发：在 `HH:mm` 列表的每个时点各触发一次。
///
/// [weekdays] 非空时只在对应星期几（ISO，周一 = 1）生效；为空表示每天。
/// 与旧的「大间隔 interval」不同，触发点对齐到墙钟时间，不受上次运行时刻漂移。
final class DailyTimesTrigger extends AutomationTrigger {
  DailyTimesTrigger({
    required Iterable<String> times,
    Iterable<int> weekdays = const <int>[],
  }) : times = normalizeTimes(times),
       weekdays = normalizeWeekdays(weekdays);

  /// 单次任务最多登记的时点数，防止异常数据把检查成本放大。
  static const int maxTimes = 12;

  /// 规范化后的升序 `HH:mm` 列表，保证非空。
  final List<String> times;

  /// ISO 星期几集合（1..7）；空集表示每天。
  final Set<int> weekdays;

  @override
  DateTime nextRunAfter(DateTime from) {
    final minutesOfDay = _minutesOfDay;
    for (var offset = 0; offset <= 7; offset++) {
      final day = DateTime(from.year, from.month, from.day + offset);
      if (weekdays.isNotEmpty && !weekdays.contains(day.weekday)) {
        continue;
      }
      for (final minute in minutesOfDay) {
        final slot = DateTime(
          day.year,
          day.month,
          day.day,
        ).add(Duration(minutes: minute));
        if (slot.isAfter(from)) {
          return slot;
        }
      }
    }
    // 理论不可达（一周内必有匹配日）；兜底给明天第一个时点。
    final tomorrow = DateTime(from.year, from.month, from.day + 1);
    return tomorrow.add(Duration(minutes: minutesOfDay.first));
  }

  List<int> get _minutesOfDay => [
    for (final time in times)
      (int.parse(time.substring(0, 2)) * 60) + int.parse(time.substring(3)),
  ];

  @override
  Map<String, Object?> toJson() => <String, Object?>{
    'kind': 'dailyTimes',
    'times': times,
    'weekdays': weekdays.toList()..sort(),
  };

  factory DailyTimesTrigger.fromJson(Map<String, Object?> json) {
    final rawTimes = json['times'];
    final rawWeekdays = json['weekdays'];
    return DailyTimesTrigger(
      times: rawTimes is List
          ? [
              for (final item in rawTimes)
                if (item is String) item,
            ]
          : const <String>[],
      weekdays: rawWeekdays is List
          ? [
              for (final item in rawWeekdays)
                if (item is num) item.toInt(),
            ]
          : const <int>[],
    );
  }

  /// 解析 `HH:mm`（容忍一位小时），去重升序；全部非法时回退每天 00:00。
  static List<String> normalizeTimes(Iterable<String> raw) {
    final minutesOfDay = <int>{};
    for (final value in raw) {
      final match = RegExp(r'^\s*(\d{1,2})\s*:\s*(\d{1,2})\s*$')
          .firstMatch(value);
      if (match == null) {
        continue;
      }
      final hour = int.parse(match.group(1)!);
      final minute = int.parse(match.group(2)!);
      if (hour > 23 || minute > 59) {
        continue;
      }
      minutesOfDay.add(hour * 60 + minute);
      if (minutesOfDay.length >= maxTimes) {
        break;
      }
    }
    if (minutesOfDay.isEmpty) {
      return const <String>['00:00'];
    }
    final sorted = minutesOfDay.toList()..sort();
    return [
      for (final minute in sorted)
        '${_twoDigits(minute ~/ 60)}:${_twoDigits(minute % 60)}',
    ];
  }

  static Set<int> normalizeWeekdays(Iterable<int> raw) {
    return {
      for (final day in raw)
        if (day >= 1 && day <= 7) day,
    };
  }

  static String _twoDigits(int value) => value.toString().padLeft(2, '0');

  @override
  bool operator ==(Object other) {
    if (other is! DailyTimesTrigger) {
      return false;
    }
    if (times.length != other.times.length ||
        weekdays.length != other.weekdays.length) {
      return false;
    }
    for (var index = 0; index < times.length; index++) {
      if (times[index] != other.times[index]) {
        return false;
      }
    }
    return weekdays.containsAll(other.weekdays);
  }

  @override
  int get hashCode => Object.hash(
    Object.hashAll(times),
    weekdays.fold<int>(0, (a, b) => a ^ b),
  );

  @override
  String toString() =>
      'DailyTimesTrigger(${times.join(',')}@${weekdays.join('/')})';
}
