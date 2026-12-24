import 'dart:convert';
import 'dart:io';

import 'package:lgroup_app_kit/modules/dashboard/application/workday_calendar_source.dart';
import 'package:lgroup_app_kit/services/calendar/workday_calendar_service.dart';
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
    // 日期相对「今天」生成：nextHoliday 只往前找，写死过去日期会在到期后失败。
    String key(DateTime value) =>
        '${value.year}-${value.month.toString().padLeft(2, '0')}-'
        '${value.day.toString().padLeft(2, '0')}';
    final today = DateTime.now();
    final holiday = key(today.add(const Duration(days: 9)));
    final workday = key(today.add(const Duration(days: 4)));
    final coverageStart = key(today.subtract(const Duration(days: 30)));
    final coverageEnd = key(today.add(const Duration(days: 60)));

    final calendar = Directory('${tempDirectory.path}/calendar');
    await calendar.create(recursive: true);
    await File('${calendar.path}/cn_workdays.json').writeAsString(
      jsonEncode(<String, Object?>{
        'id': 'cn-workday',
        'version': '2026.1',
        'coverageStart': coverageStart,
        'coverageEnd': coverageEnd,
        'holidays': <String>[holiday],
        'workdays': <String>[workday],
      }),
    );
    await service.configure(tempDirectory);

    expect(service.usingFallback, isFalse);
    expect(service.version, '2026.1');
    expect(service.nextHoliday, holiday);
    expect(service.coverageEnd, coverageEnd);
    expect(service.kindOnDate(DateTime.parse(holiday)), WorkdayDayKind.holiday);
    expect(
      service.kindOnDate(DateTime.parse(workday)),
      WorkdayDayKind.makeupWorkday,
    );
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
    // 展示型指标不能同时带数值：否则通用卡片/千里眼会把它渲染成一个裸「1」。
    expect(
      result.metrics[WorkdayCalendarDataSource.todayMetricId]?.value,
      isNull,
    );
    // 面板主指标是「最近的下一个工作日」，不是今天的布尔状态。
    final next = result.metrics[WorkdayCalendarDataSource.nextWorkdayMetricId];
    expect(next, isNotNull);
    expect(next!.value, isNull);
    expect(
      next.text,
      anyOf(contains('今天 · 周'), contains('天后'), contains('明天')),
    );
    expect(service.nextWorkdayOnOrAfter(service.todayBeijing), isNotNull);
    expect(
      result.metrics[WorkdayCalendarDataSource.versionMetricId]?.status.name,
      'warning',
    );
  });
}
