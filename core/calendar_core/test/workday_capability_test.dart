import 'package:lgroup_calendar_core/lgroup_calendar_core.dart';
import 'package:test/test.dart';

void main() {
  test('工作日快照解析、覆盖校验与区间分类', () {
    final snapshot = WorkdayCalendarSnapshot.fromJson(<String, Object?>{
      'calendarId': 'cn-workday',
      'title': '中国大陆-法定工作日',
      'timezone': 'Asia/Shanghai',
      'version': '2026.1',
      'coverageStart': '2026-09-30',
      'coverageEnd': '2026-10-03',
      'days': <String, Object?>{
        '2026-09-30': 'workday',
        '2026-10-01': 'holiday',
        '2026-10-02': 'holiday',
        '2026-10-03': 'workday',
      },
      'holidays': <Object?>['2026-10-01', '2026-10-02'],
      'workdays': <Object?>['2026-10-03'],
    });
    expect(snapshot, isNotNull);
    expect(snapshot!.validateCoverage(), isEmpty);
    expect(snapshot.isWorkdayDate(2026, 10, 1), isFalse);
    expect(snapshot.isWorkdayDate(2026, 10, 3), isTrue);
    expect(snapshot.classifyRange('2026-10-01', '2026-10-03'), <String, String>{
      '2026-10-01': kWorkdayDayHoliday,
      '2026-10-02': kWorkdayDayHoliday,
      '2026-10-03': kWorkdayDayWorkday,
    });
  });

  test('工作日快照拒绝缺失日期、非法分类与错误 calendarId', () {
    expect(
      WorkdayCalendarSnapshot.fromJson(<String, Object?>{
        'calendarId': 'cn-workday',
        'version': '2026.1',
        'coverageStart': '2026-10-01',
        'coverageEnd': '2026-10-02',
        'days': <String, Object?>{'2026-10-01': 'workday'},
      })!.validateCoverage(),
      contains('快照缺少日期 2026-10-02'),
    );
    expect(
      WorkdayCalendarSnapshot.fromJson(<String, Object?>{
        'calendarId': 'cn-workday',
        'version': '2026.1',
        'coverageStart': '2026-10-01',
        'coverageEnd': '2026-10-01',
        'days': <String, Object?>{'2026-10-01': 'unknown'},
      }),
      isNull,
    );
    expect(
      WorkdayCalendarSnapshot.fromJson(<String, Object?>{
        'calendarId': 'jp-workday',
        'version': '2026.1',
        'coverageStart': '2026-10-01',
        'coverageEnd': '2026-10-01',
        'days': <String, Object?>{'2026-10-01': 'workday'},
      }, expectedCalendarId: 'cn-workday'),
      isNull,
    );
  });

  test('区域时区偏移表覆盖已规划区域', () {
    expect(calendarOffsetFor('Asia/Shanghai'), const Duration(hours: 8));
    expect(calendarOffsetFor('Asia/Taipei'), const Duration(hours: 8));
    expect(calendarOffsetFor('Asia/Tokyo'), const Duration(hours: 9));
  });
}
