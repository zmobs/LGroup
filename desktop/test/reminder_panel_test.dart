import 'dart:io';

import 'package:do_builder/composition/dashboard_catalog.dart';
import 'package:dobuilder_app_kit/models/diary_reminder.dart';
import 'package:dobuilder_app_kit/modules/dashboard/application/reminder_service.dart';
import 'package:dobuilder_app_kit/modules/dashboard/presentation/reminders/reminder_dialog.dart';
import 'package:dobuilder_app_kit/modules/dashboard/presentation/reminders/reminder_panel_dialog.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// 只提供内存里的提醒列表，不打开数据库、不启动调度。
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

Widget _host(Widget child) {
  return MaterialApp(home: Scaffold(body: child));
}

void main() {
  test('reminder panel is no longer part of the dashboard catalog', () {
    expect(
      DashboardCatalog.panels.any((item) => item.id == 'reminder_panel'),
      isFalse,
    );
  });

  testWidgets('lists every upcoming reminder in the panel dialog', (
    tester,
  ) async {
    final now = DateTime.now();
    final reminders = _FakeReminderService([
      for (var index = 1; index <= 6; index++)
        DiaryReminder(
          id: 'r$index',
          scheduledAt: now.add(Duration(hours: index)),
          message: '提醒 $index',
        ),
    ]);

    await tester.pumpWidget(_host(ReminderPanelDialog(reminders: reminders)));
    await tester.pumpAndSettle();

    expect(find.byType(ReminderPanelDialog), findsOneWidget);
    expect(find.text('全部提醒'), findsOneWidget);
    expect(find.text('待提醒 6'), findsOneWidget);
    expect(find.text('待提醒 · 按计划时间从近到远'), findsOneWidget);
    for (var index = 1; index <= 6; index++) {
      expect(find.text('提醒 $index'), findsOneWidget);
    }
    expect(find.text('显示条数'), findsNothing);
  });

  testWidgets('history tab lists notified reminders as read-only', (
    tester,
  ) async {
    final now = DateTime.now();
    final doneReminder = DiaryReminder(
      id: 'd1',
      scheduledAt: now.subtract(const Duration(days: 2)),
      message: '已完成的旧提醒',
      status: DiaryReminder.statusDone,
      notifiedAt: now.subtract(const Duration(days: 2)),
    );
    final reminders = _FakeReminderService([
      DiaryReminder(
        id: 'soon',
        scheduledAt: now.add(const Duration(hours: 2)),
        message: '写周报',
      ),
      doneReminder,
    ]);

    await tester.pumpWidget(_host(ReminderPanelDialog(reminders: reminders)));
    await tester.pumpAndSettle();

    // 待提醒页看不到已完成的那条。
    expect(find.text('已完成的旧提醒'), findsNothing);

    // 切到历史页签。
    await tester.tap(find.text('历史 1'));
    await tester.pumpAndSettle();
    expect(find.text('历史提醒 · 按触发时间从近到远'), findsOneWidget);
    expect(find.text('已完成的旧提醒'), findsOneWidget);
    expect(find.text('已完成'), findsOneWidget);
  });

  testWidgets('tap a reminder opens its edit form prefilled', (tester) async {
    final now = DateTime.now();
    final reminders = _FakeReminderService([
      DiaryReminder(
        id: 'r1',
        scheduledAt: now.add(const Duration(hours: 2)),
        message: '写周报',
      ),
      DiaryReminder(
        id: 'r2',
        scheduledAt: now.add(const Duration(days: 1)),
        message: '交房租',
      ),
    ]);

    await tester.pumpWidget(_host(ReminderPanelDialog(reminders: reminders)));
    await tester.pumpAndSettle();
    expect(find.byType(ReminderPanelDialog), findsOneWidget);

    await tester.tap(find.text('交房租'));
    await tester.pumpAndSettle();

    expect(find.byType(ReminderDialog), findsOneWidget);
    // 表单里还有「自定义相对时间」输入框，按标签取「提醒内容」，不要按类型取。
    final content = find.widgetWithText(TextField, '提醒内容');
    expect(content, findsOneWidget);
    expect(tester.widget<TextField>(content).controller!.text, '交房租');
    expect(find.text('保存修改'), findsOneWidget);
    expect(find.text('提前结束'), findsOneWidget);
  });
}
