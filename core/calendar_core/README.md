# dobuilder_calendar_core

DoBuilder 日历内核（纯 Dart）：重复规则、北京时间计算、法定工作日数据与月网格。

- `RecurrenceSchedule`：固定间隔 / 每天时刻 / 日历规则 / 手动；
- `HolidayDataSet`：放假日、调休上班日、覆盖范围与版本；
- `buildCalendarMonth`：周一开始的月网格。

不 import Flutter、不读主仓数据层；千里眼、日记与 CLI 共用。
