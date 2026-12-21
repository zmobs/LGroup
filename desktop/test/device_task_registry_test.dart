import 'dart:convert';
import 'dart:io';

import 'package:dobuilder_app_kit/data/app_config.dart';
import 'package:dobuilder_task_core/dobuilder_task_core.dart';
import 'package:dobuilder_app_kit/models/task_record.dart';
import 'package:dobuilder_app_kit/services/automation/task_scheduler.dart';
import 'package:dobuilder_app_kit/services/backup/auto_backup_scheduler.dart';
import 'package:dobuilder_app_kit/services/device_task_registry.dart';
import 'package:dobuilder_app_kit/modules/dashboard/application/reminder_service.dart';
import 'package:dobuilder_app_kit/modules/task/records/task_center_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfiNoIsolate;
  });

  test('任务快照按 scope 归一化聚合，且裁剪不影响计数', () async {
    final directory = await Directory.systemTemp.createTemp('device_tasks_');
    final now = DateTime(2026, 12, 8, 16, 0);
    final taskCenter = TaskCenterService(storageDirectory: directory);
    final scheduler = AutomationTaskScheduler(
      store: AutomationTaskStore(rootDirectory: directory),
      executor: (_) async => throw StateError('not used'),
      clock: () => now,
    );
    final reminders = DiaryReminderService(
      directory: directory,
      clock: () => now,
    );
    late AutoBackupScheduler autoBackup;

    try {
      await taskCenter.load();
      taskCenter.begin(source: TaskRecordSource.quickTool, label: '打包中');
      taskCenter.recordFinished(
        source: TaskRecordSource.quickTool,
        label: '已完成任务',
        status: TaskStatus.succeeded,
      );
      await taskCenter.idle;

      await scheduler.upsertTask(
        AutomationTask(
          id: 'check_stock',
          name: '检查库存',
          script: 'SECRET_SCRIPT_SHOULD_NOT_LEAK',
          trigger: IntervalTrigger(const Duration(minutes: 5)),
        ),
      );
      await reminders.initialize();
      await reminders.addReminder(
        scheduledAt: now.add(const Duration(hours: 1)),
        message: '写日记',
      );

      final config = AppConfig(rootDirectory: directory);
      await config.writeAutoBackupEnabled(true);
      await config.writeAutoBackupTimes(['09:00']);
      autoBackup = AutoBackupScheduler(
        config: config,
        stateDirectory: directory,
        taskCenter: taskCenter,
        clock: () => now,
      );
      await autoBackup.reloadConfig();

      final registry = DeviceTaskRegistry(
        taskCenter: taskCenter,
        scheduler: scheduler,
        reminders: reminders,
        autoBackup: autoBackup,
        clock: () => now,
      );

      final all = await registry.snapshot();
      expect(all.counts['all'], 2);
      expect(all.counts['running'], 1);
      expect(all.counts['finished'], 1);
      expect(all.counts['planned'], 3);
      expect(all.entries, hasLength(2));

      final planned = await registry.snapshot(scope: TaskScope.planned);
      expect(
        planned.entries.map((entry) => entry.sourceId).toSet(),
        containsAll(<String>['automation', 'reminder', 'autoBackup']),
      );
      // 计划定义的 kind/state 走契约：不靠 owner 魔法字符串判断。
      expect(
        planned.entries.every(
          (entry) =>
              entry.kind == TaskKind.schedule &&
              entry.state == TaskState.pending,
        ),
        isTrue,
      );
      expect(planned.entries.every((entry) => entry.triggerAt != null), isTrue);
      // 对外形状：稳定 id 的 state / kind，不再有 status / owner 魔法字段。
      final encoded = jsonEncode(planned.toJson());
      expect(encoded, contains('"state":"pending"'));
      expect(encoded, isNot(contains('"status"')));
      expect(encoded, isNot(contains('"owner"')));
      expect(
        jsonEncode(planned.toJson()),
        isNot(contains('SECRET_SCRIPT_SHOULD_NOT_LEAK')),
      );
      expect(
        planned.entries
            .singleWhere((entry) => entry.sourceId == 'automation')
            .detail,
        '已启用',
      );

      final running = await registry.snapshot(scope: TaskScope.running);
      expect(running.entries, hasLength(1));
      expect(running.entries.single.runId, isNull);

      final limited = await registry.snapshot(
        scope: TaskScope.planned,
        limit: 1,
      );
      expect(limited.entries, hasLength(1));
      expect(limited.counts['planned'], 3);

      final status = registry.runtimeStatus();
      expect(status.processRunning, isTrue);
      expect(status.automation['initialized'], isFalse);
      expect(status.reminders['pendingCount'], 1);
      expect(status.autoBackup['nextRunAt'], isNotNull);
      expect(status.toJson()['note'], contains('应用进程存活'));
    } finally {
      reminders.dispose();
      scheduler.dispose();
      await taskCenter.idle;
      await directory.delete(recursive: true);
    }
  });
}
