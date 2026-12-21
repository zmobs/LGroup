import 'package:dobuilder_app_kit/core/formatters.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('formatBytes renders readable sizes', () {
    expect(formatBytes(0), '0 B');
    expect(formatBytes(512), '512 B');
    expect(formatBytes(1024), '1.0 KB');
    expect(formatBytes(1024 * 1024 * 12), '12.0 MB');
  });

  test('date helpers use stable keys', () {
    final date = DateTime(2026, 10, 28);
    expect(formatDateKey(date), '2026-10-28');
    expect(formatChineseDate(date), '2026 年 10 月 28 日');
    expect(weekdayLabel(date), '星期三');
    expect(isSameDay(date, DateTime(2026, 10, 28, 23, 59)), isTrue);
  });
}
