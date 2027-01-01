/// 法定工作日数据与判定。
///
/// 数据本身来自外部（官方公告整理后的数据包），这里只定义数据形状与判定规则：
/// - `holidays` 为放假日，命中即休息；
/// - `workdays` 为调休上班日，命中即工作，优先于放假日；
/// - 其余按周一至周五判定。
library;

/// 北京时间固定为 UTC+8，不跟随设备时区，也不存在夏令时。
const Duration beijingOffset = Duration(hours: 8);

/// 已支持的日历区域时区偏移；业务区域由插件扩展，宿主只提供基础换算。
const Map<String, Duration> calendarTimezoneOffsets = <String, Duration>{
  'Asia/Shanghai': Duration(hours: 8),
  'Asia/Taipei': Duration(hours: 8),
  'Asia/Tokyo': Duration(hours: 9),
};

Duration calendarOffsetFor(String timezone) =>
    calendarTimezoneOffsets[timezone] ?? beijingOffset;

String _two(int value) => value.toString().padLeft(2, '0');

/// 把任意时刻换算成北京时间的日期键 `yyyy-MM-dd`。
String beijingDateKey(DateTime instant) {
  final wall = instant.toUtc().add(beijingOffset);
  return '${wall.year.toString().padLeft(4, '0')}-${_two(wall.month)}-${_two(wall.day)}';
}

String _dateKey(int year, int month, int day) =>
    '${year.toString().padLeft(4, '0')}-${_two(month)}-${_two(day)}';

Set<int> _parseMonths(Object? raw) {
  if (raw is! List) {
    return const <int>{};
  }
  return <int>{
    for (final item in raw)
      if (item is num && item >= 1 && item <= 12) item.toInt(),
  };
}

Set<String> _parseDateKeys(Object? raw) {
  if (raw is! List) {
    return const <String>{};
  }
  return <String>{
    for (final item in raw)
      if (item is String && RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(item)) item,
  };
}

/// 工作日判定的公共接口。
abstract class WorkdayCalendar {
  String get id;

  String get version;

  bool coversDate(int year, int month, int day);

  bool isWorkdayDate(int year, int month, int day);
}

/// 一份法定工作日数据。
///
/// 覆盖范围用日期键闭区间表示；天气、时区与节假日调整都通过重新下发数据包处理。
class HolidayDataSet implements WorkdayCalendar {
  HolidayDataSet({
    required this.id,
    required this.version,
    required this.coverageStart,
    required this.coverageEnd,
    this.timezone = 'Asia/Shanghai',
    Set<String> holidays = const <String>{},
    Set<String> workdays = const <String>{},
  }) : holidays = Set<String>.unmodifiable(holidays),
       workdays = Set<String>.unmodifiable(workdays);

  /// 只按周一到周五判定的兜底数据，覆盖 2000–2100。
  factory HolidayDataSet.weekdayFallback({
    String id = 'cn-workday',
    String timezone = 'Asia/Shanghai',
  }) {
    return HolidayDataSet(
      id: id,
      version: 'weekday-fallback',
      coverageStart: '2000-01-01',
      coverageEnd: '2100-12-31',
      timezone: timezone,
    );
  }

  static HolidayDataSet? fromJson(Object? raw, {String id = 'cn-workday'}) {
    if (raw is! Map) {
      return null;
    }
    final version = raw['version'];
    final start = raw['coverageStart'];
    final end = raw['coverageEnd'];
    if (version is! String ||
        start is! String ||
        end is! String ||
        !RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(start) ||
        !RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(end) ||
        start.compareTo(end) > 0) {
      return null;
    }
    final rawId = raw['id'];
    final rawTimezone = raw['timezone'];
    return HolidayDataSet(
      id: rawId is String && rawId.trim().isNotEmpty ? rawId : id,
      version: version,
      coverageStart: start,
      coverageEnd: end,
      timezone: rawTimezone is String && rawTimezone.trim().isNotEmpty
          ? rawTimezone.trim()
          : 'Asia/Shanghai',
      holidays: _parseDateKeys(raw['holidays']),
      workdays: _parseDateKeys(raw['workdays']),
    );
  }

  @override
  final String id;

  @override
  final String version;

  /// 覆盖开始日期（含），`yyyy-MM-dd`。
  final String coverageStart;

  /// 覆盖结束日期（含），`yyyy-MM-dd`。
  final String coverageEnd;

  /// 区域时区名称（IANA），业务区域数据包通过它区分。
  final String timezone;

  final Set<String> holidays;
  final Set<String> workdays;

  @override
  bool coversDate(int year, int month, int day) {
    final key = _dateKey(year, month, day);
    return key.compareTo(coverageStart) >= 0 && key.compareTo(coverageEnd) <= 0;
  }

  @override
  bool isWorkdayDate(int year, int month, int day) {
    final key = _dateKey(year, month, day);
    if (workdays.contains(key)) {
      return true;
    }
    if (holidays.contains(key)) {
      return false;
    }
    final weekday = DateTime.utc(year, month, day).weekday;
    return weekday >= DateTime.monday && weekday <= DateTime.friday;
  }

  bool isWorkday(DateTime instant) {
    final wall = instant.toUtc().add(calendarOffsetFor(timezone));
    return isWorkdayDate(wall.year, wall.month, wall.day);
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'version': version,
    'timezone': timezone,
    'coverageStart': coverageStart,
    'coverageEnd': coverageEnd,
    'holidays': holidays.toList()..sort(),
    'workdays': workdays.toList()..sort(),
  };
}

/// 永远按周一到周五判定；用于没有节假日数据时的降级。
class WeekdayWorkdayCalendar implements WorkdayCalendar {
  const WeekdayWorkdayCalendar({this.id = 'weekday'});

  @override
  final String id;

  @override
  String get version => 'weekday-only';

  @override
  bool coversDate(int year, int month, int day) => year >= 2000 && year <= 2100;

  @override
  bool isWorkdayDate(int year, int month, int day) {
    final weekday = DateTime.utc(year, month, day).weekday;
    return weekday >= DateTime.monday && weekday <= DateTime.friday;
  }
}

/// 内部使用：把月份集合解析出来留给日历规则扩展。
Set<int> parseCalendarMonths(Object? raw) => _parseMonths(raw);
