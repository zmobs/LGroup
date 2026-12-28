import 'dart:io';

import 'package:lgroup_app_kit/core/internal_reminder_api.dart';
import 'package:lgroup_app_kit/data/core_reminder_repository.dart';
import 'package:lgroup_app_kit/data/reminder_repository.dart';
import 'package:lgroup_app_kit/modules/dashboard/application/reminder_service.dart';
import 'package:lgroup_app_kit/modules/task/records/task_center_service.dart';
import 'package:lgroup_reminder_core/lgroup_reminder_core.dart' as core;
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// 提醒中心内核（JSON 存储）作为 UI 服务的存储后端：
/// 定时提醒照旧到点触发，事件通知只待确认、不自动完成。
void main() {
  late Directory dataDirectory;
  late core.ReminderCenter center;
  late DiaryReminderService reminders;
  final now = DateTime(2026, 12, 13, 10);

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfiNoIsolate;
  });

  setUp(() async {
    dataDirectory = await Directory.systemTemp.createTemp('do_builder_core_');
    center = core.ReminderCenter(
      store: core.ReminderStore(
        core.ReminderStore.defaultFile(dataDirectory.path),
      ),
      clock: () => now,
    );
    reminders = DiaryReminderService(
      directory: dataDirectory,
      clock: () => now,
      checkInterval: const Duration(hours: 1),
      repository: CoreReminderRepository(center),
      onNotify: (_) async {},
      taskCenter: TaskCenterService(storageDirectory: dataDirectory),
    );
    await reminders.initialize();
  });

  tearDown(() async {
    await reminders.close();
    reminders.dispose();
    for (var attempt = 0; attempt < 20; attempt++) {
      try {
        if (await dataDirectory.exists()) {
          await dataDirectory.delete(recursive: true);
        }
        return;
      } on FileSystemException {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
    }
  });

  test('内核里的提醒能被界面服务读出，字段双向映射', () async {
    await center.add(
      id: 't1',
      title: '写日记',
      kind: core.ReminderKind.timer,
      source: 'diary',
      scheduledAt: now.add(const Duration(hours: 2)),
      remindDaily: true,
      delivery: core.ReminderDelivery.sound,
    );
    await center.add(
      id: 'n1',
      title: '构建失败 #57',
      body: 'quality、agent',
      url: 'https://github.com/o/r/actions/runs/57',
      kind: core.ReminderKind.notice,
      severity: core.ReminderSeverity.error,
      source: 'build-watch',
    );
    await reminders.refresh();

    expect(reminders.reminders, hasLength(2));
    final notice = reminders.reminders.firstWhere((item) => item.id == 'n1');
    expect(notice.isNotice, isTrue);
    expect(notice.body, 'quality、agent');
    expect(notice.url, contains('actions/runs/57'));
    expect(notice.source, 'build-watch');
    expect(notice.severity, core.ReminderSeverity.error);

    final timer = reminders.reminders.firstWhere((item) => item.id == 't1');
    expect(timer.isNotice, isFalse);
    expect(timer.remindDaily, isTrue);
    expect(timer.message, '写日记');
    expect(timer.delivery, core.ReminderDelivery.sound);

    // 新到的通知会进横幅队列（同一进程只弹一次）。
    expect(
      reminders.notices.map((notice) => notice.reminder.id),
      contains('n1'),
    );
    expect(reminders.pendingNoticeCount, 1);
  });

  test('编辑提醒能把单条方式改回跟随默认', () async {
    final scheduledAt = now.add(const Duration(hours: 2));
    await center.add(
      id: 't1',
      title: '写日记',
      kind: core.ReminderKind.timer,
      source: 'diary',
      scheduledAt: scheduledAt,
      delivery: core.ReminderDelivery.silent,
    );
    await reminders.refresh();
    expect(reminders.reminders.single.delivery, core.ReminderDelivery.silent);

    final updated = await reminders.updateReminder(
      't1',
      scheduledAt: scheduledAt,
      message: '写日记',
      clearDelivery: true,
    );
    expect(updated?.delivery, isNull);

    await reminders.refresh();
    expect(reminders.reminders.single.delivery, isNull);
  });

  test('到点只触发定时提醒；通知保持待确认且不进日记视图', () async {
    await center.add(
      id: 't1',
      title: '写日记',
      kind: core.ReminderKind.timer,
      source: 'diary',
      scheduledAt: now.add(const Duration(minutes: 5)),
    );
    await center.add(
      id: 'n1',
      title: '构建失败 #57',
      kind: core.ReminderKind.notice,
      source: 'build-watch',
    );
    await reminders.refresh();

    expect(
      await reminders.checkDue(at: now.add(const Duration(minutes: 10))),
      1,
    );
    // 到点只写「已提醒」，等用户确认后才算完成。
    final fired = reminders.reminders.firstWhere((item) => item.id == 't1');
    expect(fired.isDone, isFalse);
    expect(fired.notifiedAt, isNotNull);
    expect((await center.get('t1'))!.isDone, isFalse);
    expect((await center.get('n1'))!.isDone, isFalse);

    // 通知不占日记的「当天提醒」与日历圆点；到点未确认的定时提醒仍占圆点。
    expect(reminders.remindersFor(now).map((item) => item.id), ['t1']);
    expect(reminders.reminderDates, {'2026-12-13'});

    // 到点未确认的提醒与待确认通知都算「需要看一眼」。
    expect(reminders.unconfirmedCount, 2);
    expect(reminders.reminders.where((item) => !item.isNotified), hasLength(1));

    // 用户确认后不再等待，圆点也随之消失。
    await reminders.markDone('t1');
    expect(reminders.reminderDates, isEmpty);
    expect(reminders.unconfirmedCount, 1);
  });

  test('界面上标记完成会写回内核存储', () async {
    await center.add(
      id: 'n1',
      title: '构建失败 #57',
      kind: core.ReminderKind.notice,
      source: 'build-watch',
    );
    await reminders.refresh();

    final updated = await reminders.markDone('n1');
    expect(updated?.isDone, isTrue);
    final stored = await center.get('n1');
    expect(stored!.isDone, isTrue);
    expect(stored.completedAt, isNotNull);
    // 处理完的通知不再占侧栏角标。
    expect(reminders.pendingNoticeCount, 0);
  });

  test('内部模块通过 postNotice 投递待确认通知且同 id 幂等', () async {
    final posted = await reminders.postNotice(
      const InternalReminderNotice(
        id: 'build:demo:pack:1',
        title: '「demo · 打包」构建完成',
        body: '产物已生成，可以继续运行或发布。',
        source: 'projects',
      ),
    );
    expect(posted, isTrue);

    final repeated = await reminders.postNotice(
      const InternalReminderNotice(
        id: 'build:demo:pack:1',
        title: '「demo · 打包」构建完成',
        body: '产物已生成，可以继续运行或发布。',
        source: 'projects',
      ),
    );
    expect(repeated, isFalse);

    final notice = reminders.reminders.where((item) => item.isNotice).single;
    expect(notice.id, 'build:demo:pack:1');
    expect(notice.source, 'projects');
    expect(notice.message, '「demo · 打包」构建完成');
    expect(notice.body, '产物已生成，可以继续运行或发布。');
    expect(notice.isAwaitingAck, isTrue);
    expect(notice.severity, core.ReminderSeverity.info);
    expect(
      reminders.notices.map((item) => item.reminder.id),
      contains('build:demo:pack:1'),
    );
    expect((await center.get('build:demo:pack:1'))!.title, '「demo · 打包」构建完成');
  });

  test('syncNotices 静默写入活跃待确认通知，消失后自动完成', () async {
    await reminders.syncNotices(
      source: 'approval',
      active: <String, InternalReminderNotice>{
        'chat-confirm:cf_1': const InternalReminderNotice(
          title: '待确认权限：桌面主 请求重启服务',
          body: '对象：设备一',
          source: 'approval',
        ),
      },
    );
    expect(reminders.notices, isEmpty);
    final active = reminders.reminders.singleWhere(
      (item) => item.id == 'chat-confirm:cf_1',
    );
    expect(active.isAwaitingAck, isTrue);
    expect(active.source, 'approval');
    expect(reminders.unconfirmedCount, 1);

    // 同一活跃集合重复同步不重复写入。
    await reminders.syncNotices(
      source: 'approval',
      active: <String, InternalReminderNotice>{
        'chat-confirm:cf_1': const InternalReminderNotice(
          title: '待确认权限：桌面主 请求重启服务',
          body: '对象：设备一',
          source: 'approval',
        ),
      },
    );
    expect(
      reminders.reminders.where((item) => item.isNotice).length,
      1,
    );

    // 确认卡已被处理：不在活跃集合里的来源通知自动标记完成。
    await reminders.syncNotices(
      source: 'approval',
      active: const <String, InternalReminderNotice>{},
    );
    final done = reminders.reminders.singleWhere(
      (item) => item.id == 'chat-confirm:cf_1',
    );
    expect(done.isDone, isTrue);
    expect(reminders.unconfirmedCount, 0);
  });

  test('切换数据目录后仓储跟着切到新目录的内核存储', () async {
    final secondData = await Directory.systemTemp.createTemp(
      'do_builder_core2_',
    );
    addTearDown(() async {
      if (await secondData.exists()) {
        await secondData.delete(recursive: true);
      }
    });
    final secondDiary = Directory(p.join(secondData.path, 'diary'));
    await secondDiary.create(recursive: true);

    late core.ReminderCenter switched;
    Future<ReminderRepository?> factory(Directory diaryDirectory) async {
      switched = core.ReminderCenter(
        store: core.ReminderStore(
          core.ReminderStore.defaultFile(diaryDirectory.parent.path),
        ),
      );
      return CoreReminderRepository(switched);
    }

    final service = DiaryReminderService(
      directory: dataDirectory,
      clock: () => now,
      checkInterval: const Duration(hours: 1),
      repositoryFactory: factory,
      onNotify: (_) async {},
      taskCenter: TaskCenterService(storageDirectory: dataDirectory),
    );
    addTearDown(() async {
      await service.close();
      service.dispose();
    });
    await service.initialize();

    await service.updateDirectory(secondDiary);
    await service.addReminder(
      scheduledAt: now.add(const Duration(hours: 1)),
      message: '新目录里的提醒',
    );

    final switchedItems = await switched.list();
    expect(switchedItems.map((item) => item.title), contains('新目录里的提醒'));
    // 旧目录的内核存储没有被写入。
    expect(await center.list(), isEmpty);
  });
}
