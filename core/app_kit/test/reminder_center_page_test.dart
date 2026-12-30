import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lgroup_app_kit/models/diary_reminder.dart';
import 'package:lgroup_app_kit/modules/dashboard/application/reminder_service.dart';
import 'package:lgroup_app_kit/modules/dashboard/presentation/reminders/reminder_center_page.dart';

class _FakeReminderService extends DiaryReminderService {
  _FakeReminderService(this._items)
    : super(
        directory: Directory.systemTemp,
        checkInterval: const Duration(hours: 1),
        onNotify: (_) async {},
      );

  final List<DiaryReminder> _items;

  @override
  List<DiaryReminder> get reminders => _items;
}

void main() {
  testWidgets('宽屏为列表 + 阅读区：点行在右侧展开详情，未选中显示占位', (tester) async {
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final now = DateTime.now();
    final service = _FakeReminderService([
      DiaryReminder(
        id: 'r1',
        scheduledAt: now.add(const Duration(hours: 2)),
        message: '写周报',
        source: 'manual',
        createdAt: now,
      ),
    ]);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: ReminderCenterPage(reminders: service)),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('写周报'), findsOneWidget);
    expect(find.text('选择一条信息查看'), findsOneWidget);
    expect(find.text('信息详情'), findsNothing);

    await tester.tap(find.text('写周报'));
    await tester.pumpAndSettle();

    expect(find.text('选择一条信息查看'), findsNothing);
    expect(find.text('信息详情'), findsOneWidget);
    expect(find.text('写周报'), findsWidgets);
  });
}
