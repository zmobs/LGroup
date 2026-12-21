import 'dart:io';

import 'package:dobuilder_app_kit/modules/dashboard/application/reminder_service.dart';
import 'package:dobuilder_reminder_core/dobuilder_reminder_core.dart';
import 'package:dobuilder_app_kit/modules/task/records/task_center_service.dart';
import 'package:dobuilder_app_kit/modules/task/scheduler/task_scheduler.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  late Directory directory;
  late DateTime now;
  late TaskCenterService center;
  late TaskScheduler scheduler;
  late ReminderService service;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfiNoIsolate;
  });

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('reminder_scheduler_');
    now = DateTime(2026, 5, 2, 8);
    center = TaskCenterService(storageDirectory: directory);
    scheduler = TaskScheduler(taskCenter: center, clock: () => now);
    service = ReminderService(
      directory: directory,
      clock: () => now,
      scheduler: scheduler,
      deviceId: 'dev_local',
      onNotify: (_) async {},
    );
    await service.initialize();
  });

  tearDown(() async {
    await service.close();
    service.dispose();
    scheduler.dispose();
    await center.idle;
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

  String jobId(String reminderId) => 'reminder:$reminderId';

  test('新增提醒后按提醒时间注册一次性任务', () async {
    final reminder = await service.addReminder(
      scheduledAt: now.add(const Duration(minutes: 5)),
      message: '写周报',
    );

    expect(
      scheduler.nextRunAtOf(jobId(reminder.id)),
      now.add(const Duration(minutes: 5)),
    );
    expect(
      service.nextTriggers[reminder.id],
      now.add(const Duration(minutes: 5)),
    );
  });

  test('编辑提醒时间后重新注册任务', () async {
    final reminder = await service.addReminder(
      scheduledAt: now.add(const Duration(minutes: 5)),
      message: '写周报',
    );

    final updated = await service.updateReminder(
      reminder.id,
      scheduledAt: now.add(const Duration(minutes: 30)),
      message: '写周报',
    );

    expect(updated, isNotNull);
    expect(
      scheduler.nextRunAtOf(jobId(reminder.id)),
      now.add(const Duration(minutes: 30)),
    );
    expect(
      service.nextTriggers[reminder.id],
      now.add(const Duration(minutes: 30)),
    );
  });

  test('编辑提醒可切换为全部设备并切回仅本机，缺省保留原值', () async {
    final reminder = await service.addReminder(
      scheduledAt: now.add(const Duration(minutes: 5)),
      message: '写周报',
      runOn: const RunOn.one('dev_local'),
    );

    final all = await service.updateReminder(
      reminder.id,
      scheduledAt: now.add(const Duration(minutes: 5)),
      message: '写周报',
      runOn: const RunOn.all(),
    );
    expect(all?.runOn, const RunOn.all());

    final local = await service.updateReminder(
      reminder.id,
      scheduledAt: now.add(const Duration(minutes: 5)),
      message: '写周报',
      runOn: const RunOn.one('dev_local'),
    );
    expect(local?.runOn, const RunOn.one('dev_local'));

    final kept = await service.updateReminder(
      reminder.id,
      scheduledAt: now.add(const Duration(minutes: 5)),
      message: '写月报',
    );
    expect(kept?.runOn, const RunOn.one('dev_local'));
    expect(kept?.message, '写月报');
  });

  test('推迟与顺延都会重排任务', () async {
    final reminder = await service.addReminder(
      scheduledAt: now.add(const Duration(minutes: 5)),
      message: '交房租',
    );

    await service.snooze(reminder.id, delay: const Duration(minutes: 10));
    expect(
      scheduler.nextRunAtOf(jobId(reminder.id)),
      now.add(const Duration(minutes: 10)),
    );

    await service.postpone(reminder.id, days: 2);
    expect(
      scheduler.nextRunAtOf(jobId(reminder.id)),
      now.add(const Duration(minutes: 10, days: 2)),
    );
  });

  test('绑定其他设备的提醒不注册也不触发，all 在本机照常触发', () async {
    final other = await service.addReminder(
      scheduledAt: now.add(const Duration(minutes: 5)),
      message: '给 mac mini 的提醒',
      runOn: const RunOn.one('dev_other'),
    );
    expect(scheduler.nextRunAtOf(jobId(other.id)), isNull);
    expect(service.nextTriggers.containsKey(other.id), isFalse);

    final all = await service.addReminder(
      scheduledAt: now.add(const Duration(minutes: 5)),
      message: '所有设备都提醒',
      runOn: const RunOn.all(),
    );
    expect(
      scheduler.nextRunAtOf(jobId(all.id)),
      now.add(const Duration(minutes: 5)),
    );
    // 缺省创建的提醒绑定本机。
    final local = await service.addReminder(
      scheduledAt: now.add(const Duration(minutes: 5)),
      message: '本机提醒',
    );
    expect(local.runOn, const RunOn.one('dev_local'));

    now = now.add(const Duration(minutes: 5));
    expect(await scheduler.checkDue(), 2);

    final reminders = {for (final item in service.reminders) item.id: item};
    expect(reminders[other.id]?.isNotified, isFalse);
    expect(reminders[all.id]?.isNotified, isTrue);
    expect(reminders[local.id]?.isNotified, isTrue);
  });

  test('删除提醒后取消任务', () async {
    final reminder = await service.addReminder(
      scheduledAt: now.add(const Duration(minutes: 5)),
      message: '写周报',
    );
    await service.removeReminder(reminder.id);

    expect(scheduler.nextRunAtOf(jobId(reminder.id)), isNull);
    expect(service.nextTriggers.containsKey(reminder.id), isFalse);
  });

  test('到点由任务调度器触发一次，不在任务中心重复写记录', () async {
    final reminder = await service.addReminder(
      scheduledAt: now.add(const Duration(minutes: 5)),
      message: '写周报',
    );

    expect(await scheduler.checkDue(), 0);
    now = now.add(const Duration(minutes: 5));
    expect(await scheduler.checkDue(), 1);

    final fired = service.reminders.singleWhere(
      (item) => item.id == reminder.id,
    );
    expect(fired.isNotified, isTrue);
    expect(scheduler.nextRunAtOf(jobId(reminder.id)), isNull);
    // 提醒的触发状态记在提醒本身，任务中心不再出现来源为 reminder 的记录。
    expect(center.records, isEmpty);

    // 重复检查不会再次通知。
    expect(await scheduler.checkDue(), 0);
    expect(center.records, isEmpty);
  });

  test('手动 checkDue 补跑不写执行记录', () async {
    await service.addReminder(
      scheduledAt: now.add(const Duration(minutes: 5)),
      message: '写周报',
    );

    expect(await service.checkDue(at: now.add(const Duration(minutes: 5))), 1);
    expect(center.records, isEmpty);
  });

  test('每日提前提醒注册更早的检查点', () async {
    final reminder = await service.addReminder(
      scheduledAt: DateTime(2026, 5, 3, 9),
      message: '交房租',
      remindDaily: true,
    );

    // 提前提醒在每天 09:00 检查，比提醒本身（明天 09:00）更早。
    expect(service.nextTriggers[reminder.id], DateTime(2026, 5, 2, 9));
    expect(scheduler.nextRunAtOf(jobId(reminder.id)), DateTime(2026, 5, 2, 9));
  });

  test('挂起后清空本模块任务，恢复后重新注册', () async {
    final reminder = await service.addReminder(
      scheduledAt: now.add(const Duration(minutes: 5)),
      message: '写周报',
    );

    await service.suspend();
    expect(scheduler.nextRunAtOf(jobId(reminder.id)), isNull);

    await service.resume();
    expect(
      scheduler.nextRunAtOf(jobId(reminder.id)),
      now.add(const Duration(minutes: 5)),
    );
  });
}
