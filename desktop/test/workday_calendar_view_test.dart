import 'dart:convert';
import 'dart:io';

import 'package:lgroup_app_kit/modules/dashboard/presentation/workday_calendar_view.dart';
import 'package:lgroup_app_kit/services/calendar/workday_calendar_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory tempDirectory;
  late WorkdayCalendarService service;
  final now = DateTime.utc(2026, 12, 24, 2); // 北京时间 2026-12-24 10:00

  setUp(() async {
    tempDirectory = await Directory.systemTemp.createTemp('workday_view_');
    final calendar = Directory('${tempDirectory.path}/calendar');
    await calendar.create(recursive: true);
    await File('${calendar.path}/cn_workdays.json').writeAsString(
      jsonEncode(<String, Object?>{
        'id': 'cn-workday',
        'version': '2026.1',
        'coverageStart': '2026-01-01',
        'coverageEnd': '2026-12-31',
        'holidays': <String>['2026-12-25'],
        'workdays': <String>['2026-12-27'],
      }),
    );
    service = WorkdayCalendarService(clock: () => now);
    await service.configure(tempDirectory);
  });

  tearDown(() async {
    if (await tempDirectory.exists()) {
      await tempDirectory.delete(recursive: true);
    }
  });

  testWidgets('月历标注节假日、调休与今天', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 400,
              child: WorkdayCalendarView(service: service, clock: () => now),
            ),
          ),
        ),
      ),
    );

    expect(find.text('2026 年 12 月'), findsOneWidget);
    expect(find.text('休'), findsOneWidget);
    expect(find.text('班'), findsOneWidget);
    // 默认选中今天，底部说明给出性质和星期。
    expect(find.textContaining('12-24 周四 · 工作日（今天）'), findsOneWidget);
    expect(find.textContaining('数据版本 2026.1'), findsOneWidget);

    // 点 12-25 查看节假日说明。
    await tester.tap(find.text('25'));
    await tester.pumpAndSettle();
    expect(find.textContaining('12-25 周五 · 法定节假日'), findsOneWidget);

    // 切到下一月再切回来，标题跟着变化。
    await tester.tap(find.byTooltip('下个月'));
    await tester.pumpAndSettle();
    expect(find.text('2027 年 1 月'), findsOneWidget);
    await tester.tap(find.text('今天'));
    await tester.pumpAndSettle();
    expect(find.text('2026 年 12 月'), findsOneWidget);
  });
}
