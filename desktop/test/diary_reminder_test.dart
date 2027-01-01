import 'dart:convert';
import 'dart:io';

import 'package:lgroup_app_kit/core/app_feedback.dart';
import 'package:lgroup_app_kit/data/diary_meta_database.dart';
import 'package:lgroup_app_kit/data/diary_reminder_markdown.dart';
import 'package:lgroup_app_kit/data/diary_reminder_migration.dart';
import 'package:lgroup_app_kit/data/diary_reminder_repository.dart';
import 'package:lgroup_app_kit/data/diary_reminder_state_store.dart';
import 'package:lgroup_app_kit/data/diary_repository.dart';
import 'package:lgroup_app_kit/models/diary_reminder.dart';
import 'package:lgroup_app_kit/modules/dashboard/application/reminder_service.dart';
import 'package:lgroup_app_kit/modules/task/records/task_center_service.dart';
import 'package:lgroup_app_kit/modules/dashboard/presentation/reminders/reminder_banner.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  late Directory directory;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfiNoIsolate;
  });

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('do_builder_reminder_');
  });

  tearDown(() async {
    for (var attempt = 0; attempt < 20; attempt++) {
      try {
        if (await directory.exists()) {
          await directory.delete(recursive: true);
        }
        return;
      } on FileSystemException {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
    }
  });

  Future<void> shutdown(DiaryReminderService service) async {
    await service.close();
    service.dispose();
  }

  DiaryReminderService buildService({
    required DateTime Function() clock,
    DiaryReminderNotifier? onNotify,
  }) {
    return DiaryReminderService(
      directory: directory,
      clock: clock,
      checkInterval: const Duration(hours: 1),
      onNotify: onNotify ?? (_) async {},
      // 任务记录也写进临时目录，避免污染真实的 task_records.json。
      taskCenter: TaskCenterService(storageDirectory: directory),
    );
  }

  test('parses legacy reminder lines and reports their status', () {
    const content = '''
# 今天

- [ ] 普通待办
- [ ] 09:00 写周报 <!-- r:abc -->
- [x] 18:30 健身 <!-- r:def daily -->
''';

    final result = DiaryReminderMarkdown.parse('2026-05-02', content);

    expect(result.issues, isEmpty);
    expect(result.reminders, hasLength(2));
    expect(result.reminders.first.id, 'abc');
    expect(result.reminders.first.message, '写周报');
    expect(result.reminders.first.scheduledAt, DateTime(2026, 5, 2, 9));
    expect(result.reminders.first.isDone, isFalse);
    expect(result.reminders.last.isDone, isTrue);
    expect(result.reminders.last.remindDaily, isTrue);
  });

  test('strips reminder lines from the diary text', () {
    const content =
        '# 今天\n\n'
        '- [ ] 09:00 写周报 <!-- r:abc -->\n'
        '\n'
        '正文\n';

    expect(DiaryReminderMarkdown.stripReminderLines(content), '# 今天\n\n正文');
    // 无法识别的行只去掉编号，保留用户写下的文字。
    expect(
      DiaryReminderMarkdown.stripReminderLines('- [ ] 写周报 <!-- r:bad -->'),
      '- [ ] 写周报',
    );
    expect(DiaryReminderMarkdown.stripReminderLines('普通正文'), '普通正文');
  });

  test('imports reminder lines from diary files and strips them', () async {
    final diary = DiaryRepository(directory);
    await diary.save(
      '2026-05-02',
      '# 今天\n\n'
          '- [ ] 09:00 写周报 <!-- r:abc -->\n'
          '- [x] 18:30 健身 <!-- r:def daily -->\n'
          '\n'
          '正文\n',
    );
    await diary.save('2026-05-03', '- [ ] 写周报 <!-- r:bad -->\n');

    final service = buildService(clock: () => DateTime(2026, 5, 2, 8));
    addTearDown(() => shutdown(service));
    await service.initialize();

    expect(service.reminders, hasLength(2));
    final weekly = service.reminders.firstWhere((item) => item.id == 'abc');
    expect(weekly.message, '写周报');
    expect(weekly.isDone, isFalse);
    final fitness = service.reminders.firstWhere((item) => item.id == 'def');
    expect(fitness.isDone, isTrue);
    expect(fitness.remindDaily, isTrue);

    final cleaned = await diary.contentFor('2026-05-02');
    expect(cleaned, contains('# 今天'));
    expect(cleaned, contains('正文'));
    expect(cleaned, isNot(contains('写周报')));
    expect(cleaned, isNot(contains('健身')));

    final kept = await diary.contentFor('2026-05-03');
    expect(kept, contains('- [ ] 写周报'));
    expect(kept, isNot(contains('<!-- r:bad -->')));

    // 再次启动不会重复导入。
    final reopened = buildService(clock: () => DateTime(2026, 5, 2, 8));
    addTearDown(() => shutdown(reopened));
    await reopened.initialize();
    expect(reopened.reminders, hasLength(2));
    expect(await diary.contentFor('2026-05-02'), cleaned);
  });

  test('migrates the legacy reminder file into the database', () async {
    final legacyPath = p.join(
      directory.path,
      DiaryReminderMigration.legacyFileName,
    );
    await File(legacyPath).writeAsString(
      jsonEncode([
        DiaryReminder(
          id: 'old',
          scheduledAt: DateTime(2026, 5, 2, 8),
          message: '旧提醒',
          notifiedAt: DateTime(2026, 5, 2, 8),
        ).toJson(),
      ]),
    );

    final service = buildService(clock: () => DateTime(2026, 5, 2, 9));
    addTearDown(() => shutdown(service));
    await service.initialize();

    final reminder = service.reminders.single;
    expect(reminder.id, 'old');
    expect(reminder.message, '旧提醒');
    expect(reminder.isDone, isTrue);
    expect(await File(legacyPath).exists(), isFalse);
    expect(await File('$legacyPath.migrated').exists(), isTrue);
    expect(await DiaryRepository(directory).contentFor('2026-05-02'), isEmpty);
  });

  test('upgrades an existing v3 meta database to the latest version', () async {
    final path = p.join(directory.path, 'diary_annotations.db');
    final v3 = await databaseFactory.openDatabase(
      path,
      options: OpenDatabaseOptions(
        version: 3,
        onCreate: (db, version) async {
          await db.execute('CREATE TABLE annotations (id TEXT PRIMARY KEY)');
        },
      ),
    );
    await v3.close();

    final metaDb = DiaryMetaDatabase(directory);
    addTearDown(metaDb.close);
    final db = await metaDb.database;

    final versions = await db.query(
      'workspace_meta',
      where: 'key = ?',
      whereArgs: <Object?>['diary_schema_version'],
    );
    expect(
      int.parse(versions.single['value']! as String),
      DiaryMetaDatabase.schemaVersion,
    );
    final tables = await db.rawQuery(
      "SELECT name FROM sqlite_master WHERE type = 'table'",
    );
    final names = {for (final row in tables) row['name']};
    expect(names, containsAll(['reminders', 'app_meta']));
    // 文本范围标注已下线，旧表在 v7 迁移里被删掉。
    expect(names, isNot(contains('annotations')));
    expect(await DiaryReminderRepository(metaDb).loadAll(), isEmpty);
  });

  test('adds, edits and removes reminders in the database', () async {
    final service = buildService(clock: () => DateTime(2026, 5, 2, 8));
    addTearDown(() => shutdown(service));
    await service.initialize();
    final repository = DiaryReminderRepository(service.metaDatabase);

    final created = await service.addReminder(
      scheduledAt: DateTime(2026, 5, 3, 8),
      message: '  出去散步  ',
    );

    expect(created.message, '出去散步');
    expect(service.reminderDates, {'2026-05-03'});
    expect((await repository.byId(created.id))!.message, '出去散步');

    final edited = await service.updateReminder(
      created.id,
      scheduledAt: DateTime(2026, 5, 3, 10, 30),
      message: '  写总结  ',
      remindDaily: true,
    );

    expect(edited!.id, created.id);
    expect(edited.message, '写总结');
    expect(edited.remindDaily, isTrue);
    expect((await repository.byId(created.id))!.remindDaily, isTrue);

    final moved = await service.updateReminder(
      created.id,
      scheduledAt: DateTime(2026, 5, 6, 8),
      message: '交房租',
    );
    expect(moved!.dateKey, '2026-05-06');
    expect(service.reminders.single.dateKey, '2026-05-06');
    expect(service.reminders.single.remindDaily, isFalse);

    expect(
      await service.updateReminder(
        'missing',
        scheduledAt: DateTime(2026, 5, 7),
        message: 'x',
      ),
      isNull,
    );

    await service.removeReminder(created.id);
    expect(service.reminders, isEmpty);
    expect(service.reminderDates, isEmpty);
    expect(await repository.loadAll(), isEmpty);
  });

  test('创建提醒后统计按状态汇总，删除只影响目标', () async {
    var now = DateTime(2026, 5, 2, 8);
    final service = buildService(clock: () => now);
    addTearDown(() => shutdown(service));
    await service.initialize();

    final created = await service.addReminder(
      scheduledAt: DateTime(2026, 5, 3, 8),
      message: '交水电费',
    );

    var stats = await service.stats();
    expect(stats.pending, 1);
    expect(stats.done, 0);

    final other = await service.addReminder(
      scheduledAt: DateTime(2026, 5, 2, 8),
      message: '写周报',
    );
    now = DateTime(2026, 5, 2, 9);
    expect(await service.checkDue(), 1);
    // 到点只标记「已提醒」，等用户确认后才进历史。
    stats = await service.stats();
    expect(stats.pending, 2);
    expect(stats.done, 0);
    await service.markDone(other.id);
    stats = await service.stats();
    expect(stats.pending, 1);
    expect(stats.done, 1);

    await service.removeReminder(created.id);
    stats = await service.stats();
    expect(stats.pending, 0);
    expect(stats.done, 1);
    expect(
      await DiaryReminderRepository(service.metaDatabase).byId(other.id),
      isNotNull,
    );
  });

  test('按日记页返回提醒，与触发日期无关且一页可多条', () async {
    final service = buildService(clock: () => DateTime(2026, 11, 14, 10));
    addTearDown(() => shutdown(service));
    await service.initialize();

    final later = await service.addReminder(
      scheduledAt: DateTime(2026, 11, 21, 8),
      message: '交房租',
      pageId: 'pg_page_a',
    );
    final samePage = await service.addReminder(
      scheduledAt: DateTime(2026, 11, 14, 18),
      message: '写周报',
      pageId: 'pg_page_a',
    );
    final otherPage = await service.addReminder(
      scheduledAt: DateTime(2026, 11, 14, 19),
      message: '别的页',
      pageId: 'pg_page_b',
    );
    final unbound = await service.addReminder(
      scheduledAt: DateTime(2026, 11, 14, 20),
      message: '未绑定',
    );

    expect(service.remindersFor(DateTime(2026, 11, 21)).single.id, later.id);
    final pageA = service.remindersForPage('pg_page_a');
    expect(pageA.map((item) => item.id), containsAll([later.id, samePage.id]));
    expect(pageA.map((item) => item.id), isNot(contains(otherPage.id)));
    expect(pageA.map((item) => item.id), isNot(contains(unbound.id)));
    expect(service.remindersForPage(''), isEmpty);
    expect(service.remindersForPage('pg_page_b').map((item) => item.id), [
      otherPage.id,
    ]);

    // 完成后仍然挂在原页上。
    await service.markDone(later.id);
    expect(
      service.remindersForPage('pg_page_a').map((item) => item.id),
      contains(later.id),
    );

    // 删除后不再展示。
    await service.removeReminder(later.id);
    expect(
      service.remindersForPage('pg_page_a').map((item) => item.id),
      isNot(contains(later.id)),
    );
  });

  test('notifies each due reminder once and keeps it awaiting ack', () async {
    var now = DateTime(2026, 5, 2, 8);
    final notified = <String>[];
    final service = buildService(
      clock: () => now,
      onNotify: (reminder) async => notified.add(reminder.message),
    );
    addTearDown(() => shutdown(service));
    await service.initialize();
    await service.addReminder(
      scheduledAt: DateTime(2026, 5, 2, 8, 30),
      message: '该写日记了',
    );
    await service.addReminder(
      scheduledAt: DateTime(2026, 5, 2, 10),
      message: '出去散步',
    );
    expect(notified, isEmpty);

    now = DateTime(2026, 5, 2, 9);
    expect(await service.checkDue(), 1);
    expect(notified, ['该写日记了']);
    // 到点只算「已提醒」：用户没确认前一直留在待确认里，不会无声消失。
    final fired = service.reminders.first;
    expect(fired.isDone, isFalse);
    expect(fired.isNotified, isTrue);
    expect(fired.isAwaitingAck, isTrue);
    expect(service.unconfirmedCount, 1);
    expect(await service.checkDue(), 0);

    final reopened = buildService(
      clock: () => now,
      onNotify: (reminder) async => notified.add(reminder.message),
    );
    addTearDown(() => shutdown(reopened));
    await reopened.initialize();

    // 重启后不会重复通知，但那条提醒仍然待确认。
    expect(await reopened.checkDue(), 0);
    expect(notified, hasLength(1));
    expect(reopened.unconfirmedCount, 1);

    now = DateTime(2026, 5, 2, 10, 1);
    expect(await reopened.checkDue(), 1);
    expect(notified, ['该写日记了', '出去散步']);
  });

  test(
    'reactivates a fired reminder when its time moves to the future',
    () async {
      var now = DateTime(2026, 5, 2, 9);
      final notified = <String>[];
      final service = buildService(
        clock: () => now,
        onNotify: (reminder) async => notified.add(reminder.message),
      );
      addTearDown(() => shutdown(service));
      await service.initialize();
      final created = await service.addReminder(
        scheduledAt: DateTime(2026, 5, 2, 8, 30),
        message: '写周报',
      );

      expect(await service.checkDue(), 1);
      expect(notified, ['写周报']);

      now = DateTime(2026, 5, 2, 9, 30);
      await service.updateReminder(
        created.id,
        scheduledAt: DateTime(2026, 5, 2, 11),
        message: '写周报',
      );

      expect(service.reminders.single.isNotified, isFalse);
      final stored = await DiaryReminderRepository(service.metaDatabase)
          .byId(created.id);
      expect(stored!.status, DiaryReminder.statusPending);

      now = DateTime(2026, 5, 2, 11, 1);
      expect(await service.checkDue(), 1);
      expect(notified, ['写周报', '写周报']);
    },
  );

  test('daily reminders fire once a day before the due date', () async {
    var now = DateTime(2026, 5, 2, 19);
    final notified = <DiaryReminder>[];
    final service = buildService(
      clock: () => now,
      onNotify: (reminder) async => notified.add(reminder),
    );
    addTearDown(() => shutdown(service));
    await service.initialize();
    final created = await service.addReminder(
      scheduledAt: DateTime(2026, 5, 5, 20),
      message: '交房租',
      remindDaily: true,
    );

    expect(notified, isEmpty); // 还没到当天的设定时刻

    now = DateTime(2026, 5, 2, 20, 30);
    expect(await service.checkDue(), 1);
    expect(notified.single.message, contains('提前提醒'));
    expect(notified.single.message, contains('还有 3 天'));
    expect(notified.single.message, contains('交房租'));
    expect(await service.checkDue(), 0);
    expect(service.reminders.single.isDone, isFalse);
    final repository = DiaryReminderRepository(service.metaDatabase);
    expect(
      (await repository.byId(created.id))!.status,
      DiaryReminder.statusPending,
    );

    now = DateTime(2026, 5, 3, 20, 1);
    expect(await service.checkDue(), 1);
    expect(notified, hasLength(2));

    // 到达提醒日期当天不再提前提醒，改由正式的到点通知接管。
    now = DateTime(2026, 5, 5, 19);
    expect(await service.checkDue(), 0);
    now = DateTime(2026, 5, 5, 20);
    expect(await service.checkDue(), 1);
    expect(notified.last.message, '交房租');
    // 到点后保持待确认，用户确认前不算完成。
    final due = (await repository.byId(created.id))!;
    expect(due.isDone, isFalse);
    expect(due.notifiedAt, isNotNull);
    expect(await service.checkDue(), 0);
  });

  test('queues an in-app notice for daily advance reminders', () async {
    var now = DateTime(2026, 5, 2, 19);
    final service = buildService(clock: () => now);
    addTearDown(() => shutdown(service));
    await service.initialize();
    final created = await service.addReminder(
      scheduledAt: DateTime(2026, 5, 5, 20),
      message: '交房租',
      remindDaily: true,
    );

    expect(service.notices, isEmpty);

    now = DateTime(2026, 5, 2, 20, 30);
    expect(await service.checkDue(), 1);
    final notice = service.notices.single;
    expect(notice.isAdvance, isTrue);
    expect(notice.daysAhead, 3);
    expect(notice.reminder.id, created.id);
    expect(notice.reminder.message, '交房租');

    // 同一天不会重复排队。
    expect(await service.checkDue(), 0);
    expect(service.notices, hasLength(1));

    service.dismissNotice(notice.id);
    expect(service.notices, isEmpty);

    // 处理掉提醒后，对应的横幅也不会残留。
    expect(await service.checkDue(at: DateTime(2026, 5, 3, 20, 1)), 1);
    expect(service.notices, hasLength(1));
    await service.markDone(created.id);
    expect(service.notices, isEmpty);
  });

  test('queues an in-app notice when the reminder is due', () async {
    var now = DateTime(2026, 5, 2, 8);
    final service = buildService(clock: () => now);
    addTearDown(() => shutdown(service));
    await service.initialize();
    final created = await service.addReminder(
      scheduledAt: DateTime(2026, 5, 2, 9),
      message: '写周报',
    );

    now = DateTime(2026, 5, 2, 9, 1);
    expect(await service.checkDue(), 1);
    final notice = service.notices.single;
    expect(notice.isAdvance, isFalse);
    expect(notice.daysAhead, isNull);
    expect(notice.reminder.id, created.id);
  });

  test('启动补偿把多条到点提醒合并成一条汇总', () async {
    var now = DateTime(2026, 5, 2, 8);
    final notified = <DiaryReminder>[];
    final service = buildService(
      clock: () => now,
      onNotify: (reminder) async => notified.add(reminder),
    );
    addTearDown(() => shutdown(service));
    await service.initialize();
    for (final minute in [10, 20, 30]) {
      await service.addReminder(
        scheduledAt: DateTime(2026, 5, 2, 8, minute),
        message: '提醒 $minute',
      );
    }

    // 应用关了一小时再打开：一次补跑三条，但只弹一条汇总横幅。
    now = DateTime(2026, 5, 2, 9);
    expect(await service.checkDue(aggregate: true), 3);
    final notice = service.notices.single;
    expect(notice.isSummary, isTrue);
    expect(notice.summaryCount, 3);
    // 后台兜底也只发一条，避免连续三条系统通知。
    expect(notified, hasLength(1));
    expect(notified.single.message, contains('3 条提醒'));

    // 三条都只算「已提醒」，等用户逐条确认。
    expect(service.reminders.every((item) => item.isNotified), isTrue);
    expect(service.reminders.every((item) => !item.isDone), isTrue);
    expect(service.unconfirmedCount, 3);

    // 再检查一次不会重复补跑。
    expect(await service.checkDue(aggregate: true), 0);
    expect(notified, hasLength(1));
  });

  test('单条到点提醒不合并，横幅带「完成」动作', () async {
    var now = DateTime(2026, 5, 2, 8);
    final service = buildService(clock: () => now);
    addTearDown(() => shutdown(service));
    await service.initialize();
    final created = await service.addReminder(
      scheduledAt: DateTime(2026, 5, 2, 8, 30),
      message: '写周报',
    );

    now = DateTime(2026, 5, 2, 9);
    expect(await service.checkDue(aggregate: true), 1);
    final notice = service.notices.single;
    expect(notice.isSummary, isFalse);
    expect(notice.reminder.id, created.id);

    await service.markDone(created.id);
    expect(service.notices, isEmpty);
    expect(service.unconfirmedCount, 0);
  });

  testWidgets('应用内横幅展示提前提醒并支持关闭', (tester) async {
    late Directory directory;
    late DiaryReminderService service;
    var now = DateTime(2026, 5, 2, 19);

    await tester.runAsync(() async {
      directory = await Directory.systemTemp.createTemp('do_builder_banner_');
      service = DiaryReminderService(
        directory: directory,
        clock: () => now,
        checkInterval: const Duration(hours: 1),
        onNotify: (_) async {},
        taskCenter: TaskCenterService(storageDirectory: directory),
      );
      await service.initialize();
      await service.addReminder(
        scheduledAt: DateTime(2026, 5, 5, 20),
        message: '交房租',
        remindDaily: true,
      );
    });
    addTearDown(() async {
      await service.close();
      service.dispose();
      for (var attempt = 0; attempt < 20; attempt++) {
        try {
          if (await directory.exists()) {
            await directory.delete(recursive: true);
          }
          return;
        } on FileSystemException {
          await Future<void>.delayed(const Duration(milliseconds: 50));
        }
      }
    });

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: ReminderBanner(service: service)),
      ),
    );
    expect(find.text('交房租'), findsNothing);

    now = DateTime(2026, 5, 2, 20, 30);
    await tester.runAsync(() => service.checkDue());
    await tester.pumpAndSettle();

    expect(find.textContaining('还有 3 天'), findsOneWidget);
    expect(find.text('交房租'), findsOneWidget);

    await tester.tap(find.byTooltip('关闭信息横幅'));
    await tester.pumpAndSettle();
    expect(find.text('交房租'), findsNothing);
  });

  testWidgets('普通提示占用底部消息槽时提醒横幅让位，提示结束后恢复', (tester) async {
    appSnackBarVisible.value = false;
    late Directory directory;
    late DiaryReminderService service;
    var now = DateTime(2026, 5, 2, 19);

    await tester.runAsync(() async {
      directory = await Directory.systemTemp.createTemp(
        'do_builder_banner_prio_',
      );
      service = DiaryReminderService(
        directory: directory,
        clock: () => now,
        checkInterval: const Duration(hours: 1),
        onNotify: (_) async {},
        taskCenter: TaskCenterService(storageDirectory: directory),
      );
      await service.initialize();
      await service.addReminder(
        scheduledAt: DateTime(2026, 5, 5, 20),
        message: '交房租',
        remindDaily: true,
      );
    });
    addTearDown(() async {
      appSnackBarVisible.value = false;
      await service.close();
      service.dispose();
      for (var attempt = 0; attempt < 20; attempt++) {
        try {
          if (await directory.exists()) {
            await directory.delete(recursive: true);
          }
          return;
        } on FileSystemException {
          await Future<void>.delayed(const Duration(milliseconds: 50));
        }
      }
    });

    await tester.pumpWidget(
      MaterialApp(
        scaffoldMessengerKey: appScaffoldMessengerKey,
        home: Scaffold(body: ReminderBanner(service: service)),
      ),
    );

    now = DateTime(2026, 5, 2, 20, 30);
    await tester.runAsync(() => service.checkDue());
    await tester.pumpAndSettle();
    expect(find.text('交房租'), findsOneWidget);

    // 操作结果提示优先：普通提示出现时提醒横幅立即让位但通知不丢。
    expect(showGlobalAppMessage('已保存'), isTrue);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('已保存'), findsOneWidget);
    expect(appSnackBarVisible.value, isTrue);
    expect(find.text('交房租'), findsNothing);
    expect(service.notices, hasLength(1));

    // 普通提示自动消失后，提醒横幅恢复展示并可正常关闭。
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    expect(find.text('已保存'), findsNothing);
    expect(appSnackBarVisible.value, isFalse);
    expect(find.text('交房租'), findsOneWidget);

    await tester.tap(find.byTooltip('关闭信息横幅'));
    await tester.pumpAndSettle();
    expect(find.text('交房租'), findsNothing);
    expect(service.notices, isEmpty);
  });

  testWidgets('横幅倒计时结束后自动收起', (tester) async {
    late Directory directory;
    late DiaryReminderService service;
    var now = DateTime(2026, 5, 2, 19);

    await tester.runAsync(() async {
      directory = await Directory.systemTemp.createTemp(
        'do_builder_banner_auto_',
      );
      service = DiaryReminderService(
        directory: directory,
        clock: () => now,
        checkInterval: const Duration(hours: 1),
        onNotify: (_) async {},
        taskCenter: TaskCenterService(storageDirectory: directory),
      );
      await service.initialize();
      await service.addReminder(
        scheduledAt: DateTime(2026, 5, 5, 20),
        message: '交房租',
        remindDaily: true,
      );
    });
    addTearDown(() async {
      await service.close();
      service.dispose();
      for (var attempt = 0; attempt < 20; attempt++) {
        try {
          if (await directory.exists()) {
            await directory.delete(recursive: true);
          }
          return;
        } on FileSystemException {
          await Future<void>.delayed(const Duration(milliseconds: 50));
        }
      }
    });

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: ReminderBanner(service: service)),
      ),
    );

    now = DateTime(2026, 5, 2, 20, 30);
    await tester.runAsync(() => service.checkDue());
    await tester.pump();

    expect(find.text('交房租'), findsOneWidget);
    // 提前提醒给 20 秒，到点后自己收起。
    expect(find.text('20 秒后自动关闭'), findsOneWidget);

    await tester.pump(const Duration(seconds: 21));
    await tester.pumpAndSettle();

    expect(find.text('交房租'), findsNothing);
    expect(service.notices, isEmpty);
  });

  testWidgets('到点横幅常驻「完成」动作，提前提醒没有', (tester) async {
    late Directory directory;
    late DiaryReminderService service;
    var now = DateTime(2026, 5, 2, 8);

    await tester.runAsync(() async {
      directory = await Directory.systemTemp.createTemp(
        'do_builder_banner_due_',
      );
      service = DiaryReminderService(
        directory: directory,
        clock: () => now,
        checkInterval: const Duration(hours: 1),
        onNotify: (_) async {},
        taskCenter: TaskCenterService(storageDirectory: directory),
      );
      await service.initialize();
      await service.addReminder(
        scheduledAt: DateTime(2026, 5, 2, 8, 30),
        message: '写周报',
      );
    });
    addTearDown(() async {
      await service.close();
      service.dispose();
      for (var attempt = 0; attempt < 20; attempt++) {
        try {
          if (await directory.exists()) {
            await directory.delete(recursive: true);
          }
          return;
        } on FileSystemException {
          await Future<void>.delayed(const Duration(milliseconds: 50));
        }
      }
    });

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: ReminderBanner(service: service)),
      ),
    );

    now = DateTime(2026, 5, 2, 9);
    await tester.runAsync(() => service.checkDue());
    await tester.pump();

    expect(find.text('定时信息 · 已到时间'), findsOneWidget);
    // 到点后不自动完成：横幅上提供「完成」，否则收起后只能去列表里翻。
    expect(find.text('完成'), findsOneWidget);
    expect(service.reminders.single.isAwaitingAck, isTrue);
  });

  test('daily reminders without the flag never fire early', () async {
    final now = DateTime(2026, 5, 2, 21);
    final notified = <DiaryReminder>[];
    final service = buildService(
      clock: () => now,
      onNotify: (reminder) async => notified.add(reminder),
    );
    addTearDown(() => shutdown(service));
    await service.initialize();
    await service.addReminder(
      scheduledAt: DateTime(2026, 5, 5, 20),
      message: '交房租',
    );

    expect(notified, isEmpty);
    expect(await service.checkDue(at: DateTime(2026, 5, 3, 21)), 0);
  });

  test('daily reminder state survives a restart', () async {
    final now = DateTime(2026, 5, 2, 21);
    final notified = <String>[];
    final service = buildService(
      clock: () => now,
      onNotify: (reminder) async => notified.add(reminder.message),
    );
    addTearDown(() => shutdown(service));
    await service.initialize();
    final created = await service.addReminder(
      scheduledAt: DateTime(2026, 5, 5, 20),
      message: '交房租',
      remindDaily: true,
    );

    expect(await service.checkDue(), 1);
    expect(notified, hasLength(1));
    expect(
      await DiaryReminderStateStore(directory).load(),
      contains('daily:${created.id}@2026-05-02'),
    );

    final reopened = buildService(
      clock: () => now,
      onNotify: (reminder) async => notified.add(reminder.message),
    );
    addTearDown(() => shutdown(reopened));
    await reopened.initialize();

    expect(notified, hasLength(1));
    expect(await reopened.checkDue(), 0);
    expect(await reopened.checkDue(at: DateTime(2026, 5, 3, 21)), 1);
  });

  test('turning off the daily option prunes its cached state', () async {
    final now = DateTime(2026, 5, 2, 21);
    final notified = <String>[];
    final service = buildService(
      clock: () => now,
      onNotify: (reminder) async => notified.add(reminder.message),
    );
    addTearDown(() => shutdown(service));
    await service.initialize();
    final created = await service.addReminder(
      scheduledAt: DateTime(2026, 5, 5, 20),
      message: '交房租',
      remindDaily: true,
    );
    expect(await service.checkDue(), 1);
    expect(notified, hasLength(1));

    await service.updateReminder(
      created.id,
      scheduledAt: DateTime(2026, 5, 5, 20),
      message: '交房租',
      remindDaily: false,
    );

    expect(
      await DiaryReminderStateStore(directory).load(),
      isNot(contains('daily:${created.id}@2026-05-02')),
    );
    expect(await service.checkDue(at: DateTime(2026, 5, 3, 21)), 0);
    expect(notified, hasLength(1));
  });

  test('可以手动完成提醒，也可以稍后十分钟', () async {
    final now = DateTime(2026, 5, 2, 8);
    final notified = <String>[];
    final service = buildService(
      clock: () => now,
      onNotify: (reminder) async => notified.add(reminder.message),
    );
    addTearDown(() => shutdown(service));
    await service.initialize();
    final created = await service.addReminder(
      scheduledAt: DateTime(2026, 5, 2, 9),
      message: '交房租',
    );
    expect(service.reminderDates, {'2026-05-02'});

    final done = await service.markDone(created.id);
    expect(done!.isDone, isTrue);
    expect(service.reminderDates, isEmpty);
    // 到点后不会再次通知已经手动完成的提醒。
    expect(await service.checkDue(at: DateTime(2026, 5, 2, 9, 30)), 0);
    expect(notified, isEmpty);

    final snoozed = await service.snooze(created.id);
    expect(snoozed!.isDone, isFalse);
    expect(snoozed.scheduledAt, DateTime(2026, 5, 2, 8, 10));
    expect(service.reminderDates, {'2026-05-02'});
  });

  test('顺延保留原时刻、可选天数并保持每日提醒选项', () async {
    final now = DateTime(2026, 5, 2, 8);
    final service = buildService(clock: () => now);
    addTearDown(() => shutdown(service));
    await service.initialize();
    final created = await service.addReminder(
      scheduledAt: DateTime(2026, 5, 2, 20, 30),
      message: '交房租',
      remindDaily: true,
    );
    await service.markDone(created.id);

    final next = await service.postpone(created.id);
    expect(next!.scheduledAt, DateTime(2026, 5, 3, 20, 30));
    expect(next.remindDaily, isTrue);
    expect(next.isDone, isFalse);
    expect(next.notifiedAt, isNull);
    expect(next.completedAt, isNull);

    final later = await service.postpone(created.id, days: 3);
    expect(later!.scheduledAt, DateTime(2026, 5, 6, 20, 30));
    expect(service.reminderDates, {'2026-05-06'});
  });

  test('按相对时间创建提醒时只落库绝对时间', () async {
    final now = DateTime(2026, 5, 2, 8);
    final service = buildService(clock: () => now);
    addTearDown(() => shutdown(service));
    await service.initialize();

    final created = await service.addReminderIn(
      relative: '十分钟后',
      message: '休息一下',
    );

    expect(created.scheduledAt, DateTime(2026, 5, 2, 8, 10));
    expect(created.createdAt, now);
    expect(service.reminders.single.scheduledAt, DateTime(2026, 5, 2, 8, 10));

    expect(
      () => service.addReminderIn(relative: '5 分钟', message: '无效'),
      throwsA(isA<Exception>()),
    );
  });

  test('挂起后重新打开仍能读到原有提醒', () async {
    final now = DateTime(2026, 5, 2, 8);
    final service = buildService(clock: () => now);
    addTearDown(() => shutdown(service));
    await service.initialize();
    await service.addReminder(
      scheduledAt: DateTime(2026, 5, 2, 9),
      message: '写周报',
    );

    await service.suspend();
    await service.resume();

    expect(service.reminders, hasLength(1));
    expect(service.reminders.single.message, '写周报');
  });
}
