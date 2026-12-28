import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lgroup_app_kit/core/metrics/metric_descriptor.dart';
import 'package:lgroup_app_kit/core/metrics/metric_ids.dart';
import 'package:lgroup_app_kit/core/metrics/metric_registry.dart';
import 'package:lgroup_app_kit/core/metrics/metric_value.dart';
import 'package:lgroup_app_kit/data/app_config.dart';
import 'package:lgroup_app_kit/data/auto_backup_state_store.dart';
import 'package:lgroup_app_kit/models/task_record.dart';
import 'package:lgroup_app_kit/modules/task/records/task_center_service.dart';
import 'package:lgroup_app_kit/modules/task/scheduler/task_scheduler.dart';
import 'package:lgroup_app_kit/services/backup/auto_backup_scheduler.dart';

class _Env {
  _Env({
    required this.scheduler,
    required this.taskScheduler,
    required this.tasks,
    required this.registry,
    required this.vault,
    required this.root,
    required this.tasksDirectory,
  });

  final AutoBackupScheduler scheduler;
  final TaskScheduler taskScheduler;
  final TaskCenterService tasks;
  final MetricRegistry registry;
  final ValueNotifier<bool> vault;
  final Directory root;
  final Directory tasksDirectory;
}

Future<_Env> _create({
  required DateTime Function() clock,
  Future<bool> Function()? syncNow,
  bool enabled = true,
  bool unlocked = false,
  List<String> times = const ['08:00'],
  int catchUpDays = 0,
}) async {
  final root = await Directory.systemTemp.createTemp('auto_backup_config_');
  final tasksDirectory = await Directory.systemTemp.createTemp(
    'auto_backup_tasks_',
  );
  final config = AppConfig(rootDirectory: root);
  await config.writeAutoBackupEnabled(enabled);
  await config.writeAutoBackupTimes(times);
  final registry = MetricRegistry(clock: clock);
  final vault = ValueNotifier<bool>(unlocked);
  registry.register(
    MetricRegistration(
      descriptor: const MetricDescriptor(
        id: MetricIds.vaultUnlocked,
        owner: 'vault',
        label: '保险箱已解锁',
        kind: MetricKind.boolean,
      ),
      read: () => MetricBool(vault.value),
      listenable: vault,
    ),
  );
  final tasks = TaskCenterService(storageDirectory: tasksDirectory);
  final taskScheduler = TaskScheduler(
    taskCenter: tasks,
    clock: clock,
    metrics: registry,
  );
  final scheduler = AutoBackupScheduler(
    config: config,
    stateDirectory: root,
    taskCenter: tasks,
    clock: clock,
    syncNow: syncNow,
    catchUpDays: catchUpDays,
    scheduler: taskScheduler,
  );
  addTearDown(() async {
    scheduler.dispose();
    taskScheduler.dispose();
    registry.dispose();
    vault.dispose();
    await scheduler.idle;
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
    taskScheduler: taskScheduler,
    tasks: tasks,
    registry: registry,
    vault: vault,
    root: root,
    tasksDirectory: tasksDirectory,
  );
}

Future<void> _settle(_Env env) async {
  for (var index = 0; index < 6; index++) {
    await pumpEventQueue();
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  await env.scheduler.idle;
  await env.tasks.idle;
  await env.scheduler.idle;
  await env.tasks.idle;
}

Future<void> _drive(_Env env) async {
  await env.taskScheduler.checkDue();
  await _settle(env);
  // 同一轮检查里注册的时点任务/指标补跑在下一轮执行。
  await env.taskScheduler.checkDue();
  await _settle(env);
}

void main() {
  test('默认配置每天只备份一次（08:00）', () {
    expect(AppConfig.defaultAutoBackupTimes, ['08:00']);
  });

  test(
    'locked slot defers without skipped record and unlock catches up same day',
    () async {
      final now = DateTime(2026, 12, 1, 8, 1);
      var calls = 0;
      final env = await _create(
        clock: () => now,
        syncNow: () async {
          calls++;
          return true;
        },
        unlocked: false,
      );

      await env.scheduler.initialize();
      await _drive(env);

      expect(calls, 0);
      expect(env.tasks.records, isEmpty);
      expect(env.scheduler.firedSlots, isNot(contains('2026-12-01T08:00')));
      expect(env.scheduler.pendingSlots, contains('2026-12-01T08:00'));
      expect(
        env.taskScheduler.deferredJobIds,
        contains('auto_backup:slot:2026-12-01T08:00'),
      );

      env.vault.value = true;
      await _drive(env);

      expect(calls, 1);
      expect(env.tasks.records, hasLength(1));
      final record = env.tasks.records.single;
      expect(record.source, TaskRecordSource.autoBackup);
      expect(record.status, TaskStatus.succeeded);
      expect(record.label, contains('08:00'));
      expect(env.scheduler.firedSlots, contains('2026-12-01T08:00'));
      expect(env.scheduler.pendingSlots, isEmpty);
      expect(env.taskScheduler.deferredJobIds, isEmpty);

      // 当天再次锁/解锁不重复执行。
      env.vault.value = false;
      env.vault.value = true;
      await _drive(env);
      expect(calls, 1);
      expect(env.tasks.records, hasLength(1));
    },
  );

  test('unlocked slot triggers one sync without duplicates', () async {
    final now = DateTime(2026, 12, 1, 8, 1);
    var calls = 0;
    final env = await _create(
      clock: () => now,
      syncNow: () async {
        calls++;
        return true;
      },
      unlocked: true,
    );

    await env.scheduler.initialize();
    await _drive(env);

    expect(calls, 1);
    expect(env.tasks.records, hasLength(1));
    expect(env.tasks.records.single.status, TaskStatus.succeeded);

    expect(await env.scheduler.checkDue(at: now), 0);
    await _drive(env);
    expect(calls, 1);
  });

  test('next day expiry records skipped and marks slot fired', () async {
    var now = DateTime(2026, 12, 1, 8, 1);
    var calls = 0;
    final env = await _create(
      clock: () => now,
      syncNow: () async {
        calls++;
        return true;
      },
      unlocked: false,
    );
    await env.scheduler.initialize();
    await _drive(env);
    expect(env.scheduler.pendingSlots, contains('2026-12-01T08:00'));

    now = DateTime(2026, 12, 2, 0, 1);
    await _drive(env);

    expect(calls, 0);
    expect(env.tasks.records, hasLength(1));
    final record = env.tasks.records.single;
    expect(record.status, TaskStatus.skipped);
    expect(record.detail, contains('当天未解锁'));
    expect(env.scheduler.firedSlots, contains('2026-12-01T08:00'));
    expect(env.scheduler.pendingSlots, isEmpty);

    // 次日解锁也不会再补跑昨天那次；下一时点才执行。
    env.vault.value = true;
    await _drive(env);
    expect(calls, 0);
    expect(env.tasks.records, hasLength(1));
  });

  test(
    'old slots beyond defer deadline are expired instead of synced',
    () async {
      final now = DateTime(2026, 12, 1, 10, 30);
      var calls = 0;
      final env = await _create(
        clock: () => now,
        syncNow: () async {
          calls++;
          return true;
        },
        unlocked: true,
        catchUpDays: 2,
      );

      await env.scheduler.initialize();
      await _drive(env);

      // 11-29、11-30 的时点已过各自当天窗口，按跳过收口；12-01 08:00 当天补跑。
      expect(calls, 1);
      final autoRecords = env.tasks.records;
      expect(autoRecords, hasLength(3));
      expect(
        autoRecords.where((r) => r.status == TaskStatus.skipped),
        hasLength(2),
      );
      expect(
        autoRecords.where((r) => r.status == TaskStatus.succeeded),
        hasLength(1),
      );
      expect(env.scheduler.firedSlots, contains('2026-11-30T08:00'));
    },
  );

  test('failed sync leaves a failed scheduled record', () async {
    final now = DateTime(2026, 12, 1, 8, 1);
    final env = await _create(
      clock: () => now,
      syncNow: () async => false,
      unlocked: true,
    );

    await env.scheduler.initialize();
    await _drive(env);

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
      unlocked: true,
      catchUpDays: 2,
    );

    await env.scheduler.initialize();
    await _drive(env);

    expect(calls, 0);
    expect(env.tasks.records, isEmpty);
  });

  test('fired slots survive a restart', () async {
    final now = DateTime(2026, 12, 1, 8, 1);
    final env = await _create(
      clock: () => now,
      syncNow: () async => true,
      unlocked: true,
      catchUpDays: 0,
    );
    await env.scheduler.initialize();
    await _drive(env);
    expect(env.tasks.records, hasLength(1));
    env.scheduler.dispose();
    await env.scheduler.idle;
    await env.tasks.idle;

    final restartedTasks = TaskCenterService(
      storageDirectory: env.tasksDirectory,
    );
    final restartedRegistry = MetricRegistry(clock: () => now);
    final restartedVault = ValueNotifier<bool>(true);
    restartedRegistry.register(
      MetricRegistration(
        descriptor: const MetricDescriptor(
          id: MetricIds.vaultUnlocked,
          owner: 'vault',
          label: '保险箱已解锁',
          kind: MetricKind.boolean,
        ),
        read: () => MetricBool(restartedVault.value),
        listenable: restartedVault,
      ),
    );
    final restartedTaskScheduler = TaskScheduler(
      taskCenter: restartedTasks,
      clock: () => now,
      metrics: restartedRegistry,
    );
    final restarted = AutoBackupScheduler(
      config: AppConfig(rootDirectory: env.root),
      stateDirectory: env.root,
      taskCenter: restartedTasks,
      clock: () => now,
      catchUpDays: 0,
      scheduler: restartedTaskScheduler,
    );
    await restarted.initialize();
    await restartedTaskScheduler.checkDue();
    for (var index = 0; index < 6; index++) {
      await pumpEventQueue();
    }
    await restarted.idle;
    await restartedTasks.idle;

    expect(restarted.firedSlots, contains('2026-12-01T08:00'));
    expect(restartedTasks.records, isEmpty);

    restarted.dispose();
    restartedTaskScheduler.dispose();
    restartedRegistry.dispose();
    restartedVault.dispose();
    await restarted.idle;
    await restartedTasks.idle;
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
