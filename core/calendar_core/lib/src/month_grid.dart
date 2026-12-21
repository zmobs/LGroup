/// 月网格计算：只做日期排列，不涉及 Flutter 或业务标记。
library;

class CalendarMonthCell {
  const CalendarMonthCell({required this.date, required this.inMonth});

  final DateTime date;
  final bool inMonth;
}

class CalendarMonth {
  CalendarMonth({required this.year, required this.month, required this.cells});

  final int year;
  final int month;
  final List<CalendarMonthCell> cells;

  int get daysInMonth => DateTime(year, month + 1, 0).day;

  DateTime get firstDay => DateTime(year, month, 1);

  DateTime get lastDay => DateTime(year, month, daysInMonth);
}

/// 构造一个月网格，周一开始，前后补到整周。
///
/// [month] 只取 year / month；返回的日期都是本地零点的 DateTime。
CalendarMonth buildCalendarMonth(DateTime month) {
  final year = month.year;
  final monthNumber = month.month;
  final first = DateTime(year, monthNumber, 1);
  final daysInMonth = DateTime(year, monthNumber + 1, 0).day;
  final leading = first.weekday - DateTime.monday;
  final totalCells = ((leading + daysInMonth + 6) ~/ 7) * 7;
  final start = first.subtract(Duration(days: leading));
  return CalendarMonth(
    year: year,
    month: monthNumber,
    cells: List<CalendarMonthCell>.generate(totalCells, (index) {
      final date = DateTime(start.year, start.month, start.day + index);
      return CalendarMonthCell(date: date, inMonth: date.month == monthNumber);
    }, growable: false),
  );
}
