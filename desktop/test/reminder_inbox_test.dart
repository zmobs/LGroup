import 'dart:convert';
import 'dart:io';

import 'package:dobuilder_app_kit/data/core_reminder_repository.dart';
import 'package:dobuilder_app_kit/modules/dashboard/application/reminder_service.dart';
import 'package:dobuilder_app_kit/modules/task/records/task_center_service.dart';
import 'package:dobuilder_app_kit/services/reminder_inbox.dart';
import 'package:dobuilder_reminder_core/dobuilder_reminder_core.dart' as core;
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// 外部提醒收件箱：JSON 文件 → 提醒中心内核 → 界面服务。
void main() {
  late Directory dataDirectory;
  late Directory inboxDirectory;
  late core.ReminderCenter center;
  late DiaryReminderService reminders;
  final now = DateTime(2026, 12, 13, 10, 50);

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfiNoIsolate;
  });

  setUp(() async {
    dataDirectory = await Directory.systemTemp.createTemp('do_builder_inbox_');
    inboxDirectory = Directory(p.join(dataDirectory.path, 'reminder_inbox'));
    await inboxDirectory.create(recursive: true);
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

  File writeEntry(String name, Map<String, Object?> payload) {
    final file = File(p.join(inboxDirectory.path, name));
    file.writeAsStringSync(jsonEncode(payload));
    return file;
  }

  ReminderInbox buildInbox() => ReminderInbox(
    directory: inboxDirectory,
    reminders: reminders,
    center: center,
    scanInterval: const Duration(hours: 1),
  );

  test('把收件箱 JSON 导进提醒中心，文件删除、界面能看到', () async {
    final file = writeEntry('57.json', <String, Object?>{
      'id': 'build:do-builder-copy:57',
      'message':
          '构建失败 #57 CI（quality、agent）\n'
          'https://github.com/o/r/actions/runs/57',
      'scheduledAt': now.toIso8601String(),
      'source': 'build-watch',
      'url': 'https://github.com/o/r/actions/runs/57',
    });
    final inbox = buildInbox();
    addTearDown(inbox.dispose);

    expect(await inbox.importPending(), 1);
    expect(await file.exists(), isFalse);

    final reminder = reminders.reminders.single;
    expect(reminder.id, 'build:do-builder-copy:57');
    expect(reminder.message, '构建失败 #57 CI（quality、agent）');
    expect(reminder.kind, core.ReminderKind.notice);
    expect(reminder.source, 'build-watch');
    expect(reminder.body, contains('actions/runs/57'));
    expect(reminder.isDone, isFalse);
  });

  test('同一个 id 重复投递只留一条', () async {
    final inbox = buildInbox();
    addTearDown(inbox.dispose);

    writeEntry('a.json', <String, Object?>{
      'id': 'build:repo:1',
      'message': '构建失败 #1',
    });
    expect(await inbox.importPending(), 1);
    writeEntry('b.json', <String, Object?>{
      'id': 'build:repo:1',
      'message': '构建失败 #1（重投）',
    });
    expect(await inbox.importPending(), 0);
    expect(reminders.reminders, hasLength(1));
    expect(reminders.reminders.single.message, '构建失败 #1');
    expect(await center.list(), hasLength(1));
  });

  test('坏 JSON 改名 .bad，同一批的好条目照常导入', () async {
    final inbox = buildInbox();
    addTearDown(inbox.dispose);

    File(p.join(inboxDirectory.path, 'broken.json'))
        .writeAsStringSync('{ not json');
    writeEntry('ok.json', <String, Object?>{
      'id': 'build:repo:2',
      'message': '构建通过 #2',
    });

    expect(await inbox.importPending(), 1);
    expect(reminders.reminders.single.id, 'build:repo:2');
    final leftovers = inboxDirectory
        .listSync()
        .whereType<File>()
        .map((file) => p.basename(file.path))
        .toList();
    expect(leftovers, hasLength(1));
    expect(leftovers.single, endsWith('.bad'));
  });

  test('收件箱目录不存在时静默返回 0', () async {
    await inboxDirectory.delete(recursive: true);
    final inbox = buildInbox();
    addTearDown(inbox.dispose);
    expect(await inbox.importPending(), 0);
    expect(reminders.reminders, isEmpty);
  });

  test('外部应用直接调 CLI 写内核存储时，下一轮扫描会刷新界面', () async {
    final inbox = buildInbox();
    addTearDown(inbox.dispose);

    // 模拟另一个进程（remind CLI）直接写 store，不经过收件箱文件。
    await center.add(
      id: 'cli:1',
      title: '外部应用写入的通知',
      kind: core.ReminderKind.notice,
      source: 'cli',
    );
    await inbox.importPending();

    expect(reminders.reminders.map((item) => item.id), contains('cli:1'));
  });
}
