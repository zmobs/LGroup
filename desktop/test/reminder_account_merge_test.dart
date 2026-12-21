import 'dart:io';

import 'package:dobuilder_app_kit/services/reminder_core_migration.dart';
import 'package:dobuilder_reminder_core/dobuilder_reminder_core.dart' as core;
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory dataDirectory;

  setUp(() async {
    dataDirectory = await Directory.systemTemp.createTemp('reminder_merge_');
  });

  tearDown(() async {
    if (await dataDirectory.exists()) {
      await dataDirectory.delete(recursive: true);
    }
  });

  File localFile() =>
      File(p.join(dataDirectory.path, 'reminders', 'reminders.json'));

  File accountFile(String accountId) => File(
    p.join(
      dataDirectory.path,
      'modules',
      accountId,
      'reminders',
      'reminders.json',
    ),
  );

  core.Reminder reminder(
    String id,
    String title, {
    core.RunOn? runOn,
    DateTime? scheduledAt,
  }) => core.Reminder(
    id: id,
    title: title,
    kind: core.ReminderKind.timer,
    source: 'diary',
    severity: core.ReminderSeverity.info,
    scheduledAt: scheduledAt ?? DateTime(2026, 12, 20, 9),
    createdAt: DateTime(2026, 12, 18, 9),
    runOn: runOn,
  );

  test('首次登录并入本机提醒：按 id 合并、无 runOn 绑当前设备', () async {
    final local = core.ReminderStore(localFile());
    await local.mutate((items) {
      items.addAll([
        reminder('r1', '本机提醒'),
        reminder('r2', '已设范围的提醒', runOn: const core.RunOn.all()),
      ]);
    });
    final account = core.ReminderStore(accountFile('user_a'));
    await account.mutate((items) {
      items.add(
        reminder('r1', '账号里已有的同名 id', scheduledAt: DateTime(2026, 12, 21, 9)),
      );
    });

    expect(await localReminderCount(dataDirectory), 2);
    final merged = await mergeLocalRemindersIntoAccount(
      dataDirectory: dataDirectory,
      accountId: 'user_a',
      deviceId: 'dev_local',
    );

    expect(merged, 1);
    final items = await account.load();
    final byId = {for (final item in items) item.id: item};
    expect(byId['r1']?.title, '账号里已有的同名 id');
    expect(byId['r2']?.runOn, const core.RunOn.all());
    // r2 显式 all 不被改写；新增的无范围提醒才会绑设备。
    expect(byId.length, 2);
    // 未登录数据保持原样。
    expect((await local.load()).length, 2);
  });

  test('无 runOn 的本地提醒并入后绑定本机设备', () async {
    final local = core.ReminderStore(localFile());
    await local.mutate((items) {
      items.add(reminder('r3', '写周报'));
    });

    await mergeLocalRemindersIntoAccount(
      dataDirectory: dataDirectory,
      accountId: 'user_a',
      deviceId: 'dev_local',
    );
    final items = await core.ReminderStore(accountFile('user_a')).load();
    expect(items.single.runOn, const core.RunOn.one('dev_local'));
  });

  test('并入决定按账号记录一次', () async {
    expect(await localMergeDecided(dataDirectory, 'user_a'), isFalse);
    await markLocalMergeDecided(dataDirectory, 'user_a');
    expect(await localMergeDecided(dataDirectory, 'user_a'), isTrue);
    expect(await localMergeDecided(dataDirectory, 'user_b'), isFalse);
  });
}
