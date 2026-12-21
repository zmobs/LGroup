import 'dart:io';

import 'package:dobuilder_app_kit/modules/dashboard/presentation/reminders/reminder_dialog.dart';
import 'package:dobuilder_app_kit/modules/dashboard/application/reminder_service.dart';
import 'package:dobuilder_app_kit/modules/task/records/task_center_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

Future<void> _settleAsync(WidgetTester tester, {bool Function()? done}) async {
  for (var i = 0; i < 50; i++) {
    await tester.runAsync(
      () async => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump();
    if (done != null && done()) {
      return;
    }
  }
}

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfiNoIsolate;
  });

  testWidgets('edits a reminder and enables daily advance reminders', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1200, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    late Directory directory;
    late DiaryReminderService service;
    final date = DateTime.now().add(const Duration(days: 3));

    await tester.runAsync(() async {
      directory = await Directory.systemTemp.createTemp(
        'do_builder_reminder_dialog_',
      );
      service = DiaryReminderService(
        directory: directory,
        checkInterval: const Duration(hours: 1),
        onNotify: (_) async {},
        taskCenter: TaskCenterService(storageDirectory: directory),
      );
      await service.initialize();
      await service.addReminder(
        scheduledAt: DateTime(date.year, date.month, date.day, 9),
        message: '写周报',
      );
    });
    addTearDown(() async {
      await service.close();
      service.dispose();
      if (await directory.exists()) {
        await directory.delete(recursive: true);
      }
    });

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: ReminderDialog(service: service, date: date),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await _settleAsync(tester);

    expect(find.text('写周报'), findsOneWidget);
    expect(find.text('待提醒'), findsOneWidget);
    expect(find.text('已完成'), findsOneWidget);
    expect(find.text('当天'), findsOneWidget);

    // 悬停/选中才显示行内操作；直接点击行内容进入编辑。
    await tester.tap(find.text('写周报'));
    await tester.pumpAndSettle();

    expect(find.text('保存修改'), findsOneWidget);
    expect(find.text('取消'), findsOneWidget);
    expect(
      tester
          .widget<TextField>(find.widgetWithText(TextField, '提醒内容'))
          .controller!
          .text,
      '写周报',
    );

    await tester.enterText(find.widgetWithText(TextField, '提醒内容'), '改为写月报');
    // 表单字段区可滚动，矮窗口下「每天提前提醒」在折叠线以下，会被固定的操作
    // 按钮区盖住。先让输入框失焦（否则聚焦的正文框会把滚动位置拉回去），
    // 再滚到底，点击才落得到 checkbox 上。
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pumpAndSettle();
    final scroller = tester.state<ScrollableState>(
      find
          .ancestor(
            of: find.byType(Checkbox),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    scroller.position.jumpTo(scroller.position.maxScrollExtent);
    await tester.pumpAndSettle();
    await tester.tap(find.byType(Checkbox));
    await tester.pumpAndSettle();
    await tester.tap(find.text('保存修改'));
    await _settleAsync(
      tester,
      done: () => service.remindersFor(date).single.message == '改为写月报',
    );

    final reminder = service.remindersFor(date).single;
    expect(reminder.message, '改为写月报');
    expect(reminder.remindDaily, isTrue);
    // 提醒不再写入日记正文。
    final markdownFiles = await tester.runAsync(
      () => directory
          .list()
          .where((entity) => entity.path.endsWith('.md'))
          .toList(),
    );
    expect(markdownFiles, isEmpty);
    // 保存后停留在编辑态：勾选状态保持可见，避免误以为没保存上。
    expect(find.text('已保存修改'), findsOneWidget);
    expect(find.text('保存修改'), findsOneWidget);
    expect(tester.widget<Checkbox>(find.byType(Checkbox)).value, isTrue);
  });

  testWidgets('opens a requested reminder in edit mode and finishes it early', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1200, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    late Directory directory;
    late DiaryReminderService service;
    final date = DateTime.now().add(const Duration(days: 5));

    await tester.runAsync(() async {
      directory = await Directory.systemTemp.createTemp(
        'do_builder_reminder_early_',
      );
      service = DiaryReminderService(
        directory: directory,
        checkInterval: const Duration(hours: 1),
        onNotify: (_) async {},
        taskCenter: TaskCenterService(storageDirectory: directory),
      );
      await service.initialize();
      await service.addReminder(
        scheduledAt: DateTime(date.year, date.month, date.day, 9),
        message: '交房租',
      );
      await service.addReminder(
        scheduledAt: DateTime(date.year, date.month, date.day, 10),
        message: '写周报',
      );
    });
    addTearDown(() async {
      await service.close();
      service.dispose();
      if (await directory.exists()) {
        await directory.delete(recursive: true);
      }
    });

    final target = service
        .remindersFor(date)
        .firstWhere((item) => item.message == '写周报');

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: ReminderDialog(
              service: service,
              date: date,
              initialEditReminderId: target.id,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await _settleAsync(tester);

    // 直接进入指定提醒的编辑态，而不是先停留在列表。
    expect(
      tester
          .widget<TextField>(find.widgetWithText(TextField, '提醒内容'))
          .controller!
          .text,
      '写周报',
    );
    expect(find.text('保存修改'), findsOneWidget);
    expect(find.text('提前结束'), findsOneWidget);

    await tester.tap(find.text('提前结束'));
    await _settleAsync(
      tester,
      done: () => service
          .remindersFor(date)
          .any((item) => item.id == target.id && item.isDone),
    );

    final updated = service
        .remindersFor(date)
        .firstWhere((item) => item.id == target.id);
    expect(updated.isDone, isTrue);
    expect(updated.completedAt, isNotNull);
    // 另一条提醒不受影响。
    expect(
      service
          .remindersFor(date)
          .firstWhere((item) => item.message == '交房租')
          .isDone,
      isFalse,
    );
    expect(find.text('已提前结束提醒'), findsOneWidget);
    // 提前结束后退出编辑态，避免继续编辑一条已完成的提醒。
    expect(find.text('添加提醒'), findsOneWidget);
  });

  testWidgets('creates a reminder from a quick relative time', (tester) async {
    tester.view.physicalSize = const Size(1200, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final now = DateTime(2026, 5, 2, 8);
    late Directory directory;
    late DiaryReminderService service;

    await tester.runAsync(() async {
      directory = await Directory.systemTemp.createTemp(
        'do_builder_reminder_relative_',
      );
      service = DiaryReminderService(
        directory: directory,
        clock: () => now,
        checkInterval: const Duration(hours: 1),
        onNotify: (_) async {},
        taskCenter: TaskCenterService(storageDirectory: directory),
      );
      await service.initialize();
    });
    addTearDown(() async {
      await service.close();
      service.dispose();
      if (await directory.exists()) {
        await directory.delete(recursive: true);
      }
    });

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: ReminderDialog(
              service: service,
              date: DateTime(2026, 5, 2),
              now: () => now,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await _settleAsync(tester);

    await tester.enterText(find.widgetWithText(TextField, '提醒内容'), '喝水');
    await tester.ensureVisible(find.text('5 分钟后'));
    await tester.tap(find.text('5 分钟后'));
    await tester.pumpAndSettle();

    expect(find.textContaining('2026-05-02 08:05'), findsOneWidget);

    await tester.tap(find.text('添加提醒'));
    await _settleAsync(
      tester,
      done: () => service.reminders.any((item) => item.message == '喝水'),
    );

    expect(service.reminders, hasLength(1));
    expect(service.reminders.single.scheduledAt, DateTime(2026, 5, 2, 8, 5));
  });
}
