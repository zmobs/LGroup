String twoDigits(int value) => value.toString().padLeft(2, '0');

DateTime dateOnly(DateTime date) => DateTime(date.year, date.month, date.day);

bool isSameDay(DateTime a, DateTime b) =>
    a.year == b.year && a.month == b.month && a.day == b.day;

String formatDateKey(DateTime date) =>
    '${date.year}-${twoDigits(date.month)}-${twoDigits(date.day)}';

String formatChineseDate(DateTime date) =>
    '${date.year} 年 ${date.month} 月 ${date.day} 日';

const List<String> _weekdayLabels = ['一', '二', '三', '四', '五', '六', '日'];

String weekdayLabel(DateTime date) => '星期${_weekdayLabels[date.weekday - 1]}';

String formatDateTime(DateTime date) =>
    '${date.year}-${twoDigits(date.month)}-${twoDigits(date.day)} '
    '${twoDigits(date.hour)}:${twoDigits(date.minute)}';

String formatBytes(int bytes) {
  if (bytes <= 0) {
    return '0 B';
  }
  const units = ['B', 'KB', 'MB', 'GB', 'TB'];
  var value = bytes.toDouble();
  var unitIndex = 0;
  while (value >= 1024 && unitIndex < units.length - 1) {
    value /= 1024;
    unitIndex++;
  }
  final decimals = unitIndex == 0 || value >= 100 ? 0 : 1;
  return '${value.toStringAsFixed(decimals)} ${units[unitIndex]}';
}
