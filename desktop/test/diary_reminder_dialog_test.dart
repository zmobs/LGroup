import 'dart:io';

import 'package:lgroup_reminder_core/lgroup_reminder_core.dart'
    show ReminderKind;
import 'package:lgroup_app_kit/models/diary_reminder.dart';
import 'package:lgroup_app_kit/modules/dashboard/application/reminder_service.dart';
import 'package:lgroup_app_kit/modules/dashboard/presentation/reminders/info_editor_dialog.dart';
import 'package:lgroup_app_kit/modules/task/records/task_center_service.dart';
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

  Future<(Directory, DiaryReminderService)> createService() async {
    late Directory directory;
    late DiaryReminderService service;
    await TestWidgetsFlutterBinding.ensureInitialized().runAsync(() async {
      directory = await Directory.systemTemp.createTemp(
        'do_builder_info_editor_',
      );
      service = DiaryReminderService(
        directory: directory,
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
    return (directory, service);
  }

  void useDesktopView(WidgetTester tester) {
    tester.view.physicalSize = const Size(1200, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
  }

  testWidgets('新建信息：默认是普通信息，不开启定时提醒', (tester) async {
    useDesktopView(tester);
    final (_, service) = await createService();

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: InfoEditorDialog(service: service, date: DateTime.now()),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('新建信息'), findsOneWidget);
    expect(find.text('定时提醒'), findsOneWidget);
    expect(find.text('添加信息'), findsOneWidget);
    // 默认关闭定时提醒，不显示日期/时间选择。
    expect(find.text('相对时间'), findsNothing);

    await tester.enterText(find.widgetWithText(TextField, '信息内容'), '买牛奶');
    await tester.enterText(find.widgetWithText(TextField, '正文（可选）'), '顺便看看价格');
    await tester.tap(find.text('添加信息'));
    await _settleAsync(
      tester,
      done: () => service.reminders.any((item) => item.message == '买牛奶'),
    );

    final created = service.reminders.single;
    expect(created.kind, ReminderKind.notice);
    expect(created.isNotice, isTrue);
    expect(created.body, '顺便看看价格');
    expect(created.isAwaitingAck, isTrue);
  });

  testWidgets('新建信息：打开定时提醒并选择相对时间后保存为定时信息', (tester) async {
    useDesktopView(tester);
    final (_, service) = await createService();

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: InfoEditorDialog(
            service: service,
            date: DateTime.now(),
            initialReminderEnabled: true,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.enterText(find.widgetWithText(TextField, '信息内容'), '取快递');
    await tester.tap(find.text('10 分钟后'));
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

    await tester.tap(find.text('添加信息'));
    await _settleAsync(
      tester,
      done: () => service.reminders.any((item) => item.message == '取快递'),
    );

    final created = service.reminders.single;
    expect(created.kind, ReminderKind.timer);
    expect(created.remindDaily, isTrue);
    expect(
      created.scheduledAt.isAfter(
        DateTime.now().add(const Duration(minutes: 9)),
      ),
      isTrue,
    );
  });

  testWidgets('编辑已有定时信息：表单预填内容且可保存修改', (tester) async {
    useDesktopView(tester);
    final (_, service) = await createService();
    final date = DateTime.now().add(const Duration(days: 3));
    late DiaryReminder created;
    await tester.runAsync(() async {
      created = await service.addReminder(
        scheduledAt: DateTime(date.year, date.month, date.day, 9),
        message: '写周报',
        body: '整理本周进度',
      );
    });

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => Center(
              child: TextButton(
                onPressed: () => showInfoEditor(
                  context,
                  service: service,
                  reminder: created,
                ),
                child: const Text('编辑'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('编辑'));
    await tester.pumpAndSettle();

    expect(find.text('编辑信息'), findsOneWidget);
    expect(
      tester
          .widget<TextField>(find.widgetWithText(TextField, '信息内容'))
          .controller!
          .text,
      '写周报',
    );
    expect(
      tester
          .widget<TextField>(find.widgetWithText(TextField, '正文（可选）'))
          .controller!
          .text,
      '整理本周进度',
    );

    await tester.enterText(find.widgetWithText(TextField, '信息内容'), '改为写月报');
    await tester.tap(find.text('保存修改'));
    await _settleAsync(
      tester,
      done: () => service.reminders.any((item) => item.message == '改为写月报'),
    );

    final updated = service.reminders.single;
    expect(updated.message, '改为写月报');
    expect(updated.body, '整理本周进度');
    expect(updated.kind, ReminderKind.timer);
  });
}
