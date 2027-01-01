/// LGroup 日历内核（纯 Dart）。
///
/// 只负责日期计算、重复规则与工作日判定，不含 Flutter、不读主仓数据层。
/// 千里眼的观测周期、日记的月网格与 CLI 的日历查询共用这一份。
library;

export 'src/calendar_schedule.dart'
    show
        CalendarTime,
        RecurrenceSchedule,
        ScheduleEditable,
        ScheduleEditableMode,
        ScheduleKind,
        beijingTimeZone;
export 'src/holiday_calendar.dart'
    show
        HolidayDataSet,
        WeekdayWorkdayCalendar,
        WorkdayCalendar,
        beijingDateKey,
        beijingOffset,
        calendarOffsetFor,
        calendarTimezoneOffsets;
export 'src/month_grid.dart'
    show CalendarMonth, CalendarMonthCell, buildCalendarMonth;
export 'src/workday_capability.dart'
    show
        WorkdayCalendarSnapshot,
        kWorkdayDayHoliday,
        kWorkdayDayRest,
        kWorkdayDayWorkday;
