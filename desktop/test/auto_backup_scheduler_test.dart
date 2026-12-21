import 'dart:io';

import 'package:dobuilder_app_kit/data/app_config.dart';
import 'package:dobuilder_app_kit/data/auto_backup_state_store.dart';
import 'package:dobuilder_app_kit/models/task_record.dart';
import 'package:dobuilder_app_kit/services/backup/auto_backup_scheduler.dart';
import 'package:dobuilder_app_kit/modules/task/records/task_center_service.dart';
import 'package:flutter_test/flutter_test.dart';

class _Env {
  _Env({
    required this.scheduler,
    required this.tasks,
    required this.root,
    required this.tasksDirectory,
  });

  final AutoBackupScheduler scheduler;
  final TaskCenterService tasks;
  final Directory root;
  final Directory tasksDirectory;
}

Future<_Env> _create({
  required DateTime Function() clock,
  Future<bool> Function()? syncNow,
  bool enabled = true,
  List<String> times = AutoBackupScheduler.defaultTimes,
  int catchUpDays = 0,
}) async {
  final root = await Directory.systemTemp.createTemp('auto_backup_config_');
  final tasksDirectory = await Directory.systemTemp.createTemp(
    'auto_backup_tasks_',
  );
  final config = AppConfig(rootDirectory: root);
  await config.writeAutoBackupEnabled(enabled);
  await config.writeAutoBackupTimes(times);
  final tasks = TaskCenterService(storageDirectory: tasksDirectory);
  final scheduler = AutoBackupScheduler(
    config: config,
    stateDirectory: root,
    taskCenter: tasks,
    clock: clock,
    syncNow: syncNow,
    catchUpDays: catchUpDays,
  );
  addTearDown(() async {
    await scheduler.dispose();
    await tasks.idle;
    if (await root.exists()) {
      await root.delete(recursive: true);
    }
    if (await tasksDirectory.exists()) {
      await tasksDirectory.delete(recursive: true);
    }
  });
  return _Env(
    scheduler: scheduler,
    tasks: tasks,
    root: root,
    tasksDirectory: tasksDirectory,
  );
}

void main() {
  test('locked slot leaves a skipped record and is not retried', () async {
    final now = DateTime(2026, 12, 1, 8, 1);
    final env = await _create(clock: () => now, times: const ['08:00']);
    await env.scheduler.initialize();
    await env.tasks.idle;

    expect(env.tasks.records, hasLength(1));
    final record = env.tasks.records.single;
    expect(record.source, TaskRecordSource.autoBackup);
    expect(record.status, TaskStatus.skipped);
    expect(record.statusText, '已跳过');
    expect(record.label, contains('08:00'));
    expect(record.detail, contains('未解锁'));
    expect(env.scheduler.firedSlots, contains('2026-12-01T08:00'));

    expect(await env.scheduler.checkDue(at: now), 0);
    await env.tasks.idle;
    expect(env.tasks.records, hasLength(1));
  });

  test('each configured time triggers one sync without duplicates', () async {
    var now = DateTime(2026, 12, 1, 7, 59);
    var calls = 0;
    final env = await _create(
      clock: () => now,
      syncNow: () async {
        calls++;
        return true;
      },
    );

    await AutoBackupStateStore(env.root).save({'2026-12-01T00:00'});
    await env.scheduler.initialize();
    expect(calls, 0);
    expect(env.tasks.records, isEmpty);

    for (final time in [
      DateTime(2026, 12, 1, 8, 1),
      DateTime(2026, 12, 1, 16, 1),
      DateTime(2026, 12, 2, 0, 1),
    ]) {
      now = time;
      expect(await env.scheduler.checkDue(), 1);
    }
    await env.tasks.idle;

    expect(calls, 3);
    expect(env.tasks.records, hasLength(3));
    expect(
      env.tasks.records
          .map((record) => record.label)
          .toList()
          .reversed
          .toList(),
      ['定时备份 08:00', '定时备份 16:00', '定时备份 00:00'],
    );
    expect(
      env.tasks.records.every(
        (record) => record.status == TaskStatus.succeeded,
      ),
      isTrue,
    );

    expect(await env.scheduler.checkDue(), 0);
    expect(calls, 3);
  });

  test('missed slots are backfilled with a limited count', () async {
    final now = DateTime(2026, 12, 1, 10, 30);
    var calls = 0;
    final env = await _create(
      clock: () => now,
      syncNow: () async {
        calls++;
        return true;
      },
      catchUpDays: 2,
    );

    await env.scheduler.initialize();
    await env.tasks.idle;

    expect(calls, 3);
    expect(env.tasks.records, hasLength(3));
    expect(
      env.tasks.records.every((record) => record.label.contains('补记')),
      isTrue,
    );
    expect(env.scheduler.firedSlots, contains('2026-11-30T08:00'));
  });

  test('failed sync leaves a failed scheduled record', () async {
    final now = DateTime(2026, 12, 1, 8, 1);
    final env = await _create(
      clock: () => now,
      syncNow: () async => false,
      times: const ['08:00'],
    );

    await env.scheduler.initialize();
    await env.tasks.idle;

    expect(env.tasks.records.single.status, TaskStatus.failed);
    expect(env.tasks.records.single.detail, contains('备份同步失败'));
  });

  test('disabled scheduler does nothing', () async {
    final now = DateTime(2026, 12, 1, 8, 1);
    var calls = 0;
    final env = await _create(
      clock: () => now,
      syncNow: () async {
        calls++;
        return true;
      },
      enabled: false,
      catchUpDays: 2,
    );

    await env.scheduler.initialize();
    await env.tasks.idle;

    expect(calls, 0);
    expect(env.tasks.records, isEmpty);
  });

  test('fired slots survive a restart', () async {
    final now = DateTime(2026, 12, 1, 8, 1);
    final env = await _create(
      clock: () => now,
      times: const ['08:00'],
      catchUpDays: 0,
    );
    await env.scheduler.initialize();
    await env.tasks.idle;
    await env.scheduler.dispose();

    final restartedTasks = TaskCenterService(
      storageDirectory: env.tasksDirectory,
    );
    final restarted = AutoBackupScheduler(
      config: AppConfig(rootDirectory: env.root),
      stateDirectory: env.root,
      taskCenter: restartedTasks,
      clock: () => now,
    );
    await restarted.initialize();
    await restarted.dispose();
    // 重启后的任务中心也要等写入队列清空，否则 tearDown 删临时目录会撞上
    // 还开着的 tasks.db 句柄。
    await restartedTasks.idle;

    expect(restarted.firedSlots, contains('2026-12-01T08:00'));
    expect(env.tasks.records, hasLength(1));
  });

  test('state store keeps only recent slot keys', () async {
    final root = await Directory.systemTemp.createTemp('auto_backup_store_');
    addTearDown(() async {
      if (await root.exists()) {
        await root.delete(recursive: true);
      }
    });
    final store = AutoBackupStateStore(root);
    await store.save({'2026-11-01T08:00', '2026-12-01T08:00', 'not-a-slot'});

    final loaded = await store.load();
    expect(loaded, {'2026-12-01T08:00'});
  });

  test('scheduled records are capped without dropping other tasks', () async {
    final directory = await Directory.systemTemp.createTemp('auto_backup_cap_');
    addTearDown(() async {
      if (await directory.exists()) {
        await directory.delete(recursive: true);
      }
    });
    final tasks = TaskCenterService(storageDirectory: directory);
    for (var index = 0; index < 70; index++) {
      tasks.recordFinished(
        source: TaskRecordSource.autoBackup,
        label: '定时备份 $index',
        status: TaskStatus.skipped,
      );
    }
    tasks.recordFinished(
      source: TaskRecordSource.quickTool,
      label: '打包调试',
      status: TaskStatus.succeeded,
    );
    await tasks.idle;

    expect(
      tasks.records.where(
        (record) => record.source == TaskRecordSource.autoBackup,
      ),
      hasLength(60),
    );
    expect(
      tasks.records.any(
        (record) => record.source == TaskRecordSource.quickTool,
      ),
      isTrue,
    );
  });

  test('skipped status round-trips through task record json', () {
    final record = TaskRecord(
      id: 'test',
      source: TaskRecordSource.autoBackup,
      label: '定时备份 08:00',
      status: TaskStatus.skipped,
      detail: '未解锁',
      startedAt: DateTime(2026, 12, 1, 8),
    );
    final decoded = TaskRecord.fromJson(record.toJson());

    expect(decoded.status, TaskStatus.skipped);
    expect(decoded.statusText, '已跳过');
    expect(decoded.source, TaskRecordSource.autoBackup);
  });
}
