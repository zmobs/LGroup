import 'dart:convert';
import 'dart:io';

import 'package:dobuilder_app_kit/modules/dashboard/application/workday_calendar_source.dart';
import 'package:dobuilder_app_kit/services/calendar/workday_calendar_service.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory tempDirectory;
  late WorkdayCalendarService service;

  setUp(() async {
    tempDirectory = await Directory.systemTemp.createTemp('workday_calendar_');
    service = WorkdayCalendarService();
  });

  tearDown(() async {
    if (await tempDirectory.exists()) {
      await tempDirectory.delete(recursive: true);
    }
  });

  test('没有数据包时退回周一至周五并标记版本', () async {
    await service.configure(tempDirectory);
    expect(service.usingFallback, isTrue);
    expect(service.version, 'weekday-fallback');
    expect(service.loadError, isNotNull);
  });

  test('读取法定节假日与调休数据', () async {
    final calendar = Directory('${tempDirectory.path}/calendar');
    await calendar.create(recursive: true);
    await File('${calendar.path}/cn_workdays.json').writeAsString(
      jsonEncode(<String, Object?>{
        'id': 'cn-workday',
        'version': '2026.1',
        'coverageStart': '2026-01-01',
        'coverageEnd': '2026-12-31',
        'holidays': <String>['2026-12-21'],
        'workdays': <String>['2026-12-26'],
      }),
    );
    await service.configure(tempDirectory);

    expect(service.usingFallback, isFalse);
    expect(service.version, '2026.1');
    expect(service.nextHoliday, '2026-12-21');
    expect(service.coverageEnd, '2026-12-31');
  });

  test('工作日观测点输出结果集', () async {
    await service.configure(tempDirectory);
    final source = WorkdayCalendarDataSource(service);
    final result = await source.refresh();
    expect(result.ok, isTrue);
    expect(
      result.metrics.keys,
      contains(WorkdayCalendarDataSource.todayMetricId),
    );
    expect(
      result.metrics[WorkdayCalendarDataSource.todayMetricId]?.text,
      anyOf('工作日', '休息日'),
    );
    expect(
      result.metrics[WorkdayCalendarDataSource.versionMetricId]?.status.name,
      'warning',
    );
  });
}
