/// 工作日能力契约（`calendar.workday`）。
///
/// 观测点是定时投影/展示单位，能力是业务真相源：插件作为能力提供者返回
/// 「哪一天是工作日 / 放假日 / 休息日」的快照，宿主缓存后供规则、调度、
/// 其它插件统一查询，避免出现两套判定口径。
library;

/// 一天的分类 wire 值。
const String kWorkdayDayWorkday = 'workday';
const String kWorkdayDayRest = 'rest';
const String kWorkdayDayHoliday = 'holiday';

const Set<String> _workdayDayKinds = <String>{
  kWorkdayDayWorkday,
  kWorkdayDayRest,
  kWorkdayDayHoliday,
};

const int _maxSnapshotDays = 4000;

bool _isDateKey(String value) => RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(value);

DateTime? _parseDateKey(String value) {
  if (!_isDateKey(value)) {
    return null;
  }
  final year = int.parse(value.substring(0, 4));
  final month = int.parse(value.substring(5, 7));
  final day = int.parse(value.substring(8, 10));
  final date = DateTime.utc(year, month, day);
  if (date.year != year || date.month != month || date.day != day) {
    return null;
  }
  return date;
}

String _toDateKey(DateTime date) {
  String two(int v) => v.toString().padLeft(2, '0');
  return '${date.year.toString().padLeft(4, '0')}-${two(date.month)}-${two(date.day)}';
}

/// 一份由插件提供的工作日快照。
///
/// `days` 覆盖 `[coverageStart, coverageEnd]` 的每一天；宿主据此同步查询，
/// 不再逐日进 QuickJS，也不在宿主侧重复实现判定规则。
final class WorkdayCalendarSnapshot {
  WorkdayCalendarSnapshot({
    required this.calendarId,
    required this.title,
    required this.timezone,
    required this.version,
    required this.coverageStart,
    required this.coverageEnd,
    Map<String, String> days = const <String, String>{},
    List<String> holidays = const <String>[],
    List<String> workdays = const <String>[],
  }) : days = Map<String, String>.unmodifiable(days),
       holidays = List<String>.unmodifiable(holidays),
       workdays = List<String>.unmodifiable(workdays);

  final String calendarId;
  final String title;
  final String timezone;
  final String version;
  final String coverageStart;
  final String coverageEnd;

  /// `yyyy-MM-dd` -> `workday` / `rest` / `holiday`。
  final Map<String, String> days;
  final List<String> holidays;
  final List<String> workdays;

  static WorkdayCalendarSnapshot? fromJson(
    Object? raw, {
    String? expectedCalendarId,
  }) {
    if (raw is! Map) {
      return null;
    }
    final calendarId = raw['calendarId'];
    final version = raw['version'];
    final coverageStart = raw['coverageStart'];
    final coverageEnd = raw['coverageEnd'];
    if (calendarId is! String ||
        calendarId.trim().isEmpty ||
        version is! String ||
        version.trim().isEmpty ||
        coverageStart is! String ||
        coverageEnd is! String ||
        _parseDateKey(coverageStart) == null ||
        _parseDateKey(coverageEnd) == null ||
        coverageStart.compareTo(coverageEnd) > 0) {
      return null;
    }
    if (expectedCalendarId != null && calendarId != expectedCalendarId) {
      return null;
    }
    final start = _parseDateKey(coverageStart)!;
    final end = _parseDateKey(coverageEnd)!;
    if (end.difference(start).inDays > _maxSnapshotDays) {
      return null;
    }
    final rawDays = raw['days'];
    if (rawDays is! Map) {
      return null;
    }
    final days = <String, String>{};
    for (final entry in rawDays.entries) {
      final key = entry.key;
      final value = entry.value;
      if (key is! String || value is! String) {
        return null;
      }
      if (_parseDateKey(key) == null) {
        return null;
      }
      if (!_workdayDayKinds.contains(value)) {
        return null;
      }
      days[key] = value;
    }
    final rawHolidays = raw['holidays'];
    final rawWorkdays = raw['workdays'];
    final holidays = <String>[
      if (rawHolidays is List)
        for (final item in rawHolidays)
          if (item is String && _parseDateKey(item) != null) item,
    ];
    final workdays = <String>[
      if (rawWorkdays is List)
        for (final item in rawWorkdays)
          if (item is String && _parseDateKey(item) != null) item,
    ];
    final title = raw['title'];
    final timezone = raw['timezone'];
    return WorkdayCalendarSnapshot(
      calendarId: calendarId,
      title: title is String && title.trim().isNotEmpty ? title : calendarId,
      timezone: timezone is String && timezone.trim().isNotEmpty
          ? timezone
          : 'Asia/Shanghai',
      version: version,
      coverageStart: coverageStart,
      coverageEnd: coverageEnd,
      days: days,
      holidays: holidays,
      workdays: workdays,
    );
  }

  /// 覆盖区间内每一天都必须在 [days] 里给出分类；否则视为提供者快照不完整。
  List<String> validateCoverage() {
    final issues = <String>[];
    final start = _parseDateKey(coverageStart);
    final end = _parseDateKey(coverageEnd);
    if (start == null || end == null || start.isAfter(end)) {
      return const <String>['coverageStart / coverageEnd 不合法'];
    }
    var cursor = start;
    while (!cursor.isAfter(end)) {
      if (!days.containsKey(_toDateKey(cursor))) {
        issues.add('快照缺少日期 ${_toDateKey(cursor)}');
        if (issues.length >= 8) {
          break;
        }
      }
      cursor = cursor.add(const Duration(days: 1));
    }
    return issues;
  }

  bool coversDate(int year, int month, int day) {
    final key =
        '${year.toString().padLeft(4, '0')}-${month.toString().padLeft(2, '0')}-${day.toString().padLeft(2, '0')}';
    return key.compareTo(coverageStart) >= 0 && key.compareTo(coverageEnd) <= 0;
  }

  String? dayKindFor(int year, int month, int day) {
    final key =
        '${year.toString().padLeft(4, '0')}-${month.toString().padLeft(2, '0')}-${day.toString().padLeft(2, '0')}';
    return days[key];
  }

  bool isWorkdayDate(int year, int month, int day) {
    return dayKindFor(year, month, day) == kWorkdayDayWorkday;
  }

  /// 子区间分类结果；超出覆盖范围的日期不会出现在结果里。
  Map<String, String> classifyRange(String from, String to) {
    final start = _parseDateKey(from);
    final end = _parseDateKey(to);
    if (start == null || end == null || start.isAfter(end)) {
      return const <String, String>{};
    }
    final result = <String, String>{};
    var cursor = start;
    while (!cursor.isAfter(end)) {
      final key = _toDateKey(cursor);
      final value = days[key];
      if (value != null) {
        result[key] = value;
      }
      cursor = cursor.add(const Duration(days: 1));
    }
    return result;
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'calendarId': calendarId,
    'title': title,
    'timezone': timezone,
    'version': version,
    'coverageStart': coverageStart,
    'coverageEnd': coverageEnd,
    'days': days,
    'holidays': holidays,
    'workdays': workdays,
  };
}
