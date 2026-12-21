import 'dart:convert';
import 'dart:io';

import 'package:dobuilder_reminder_core/dobuilder_reminder_core.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  final now = DateTime(2026, 12, 13, 10, 52);

  test('旧格式：message 首行进标题，其余行进正文', () {
    final entry = parseLegacyInbox(
      <String, Object?>{
        'id': 'build:o/r:57',
        'message':
            '构建失败 #57 CI（quality、agent）\n'
            'https://github.com/o/r/actions/runs/57',
        'scheduledAt': now.toIso8601String(),
        'source': 'build-watch',
        'url': 'https://github.com/o/r/actions/runs/57',
      },
      fallbackId: '57',
      now: now,
    );
    expect(entry.id, 'build:o/r:57');
    expect(entry.title, '构建失败 #57 CI（quality、agent）');
    expect(entry.body, contains('actions/runs/57'));
    expect(entry.source, 'build-watch');
    expect(entry.url, isNotNull);
  });

  test('缺少 message 抛 FormatException；缺 id 用文件名兜底', () {
    expect(
      () => parseLegacyInbox(
        <String, Object?>{'id': 'x'},
        fallbackId: 'f',
        now: now,
      ),
      throwsA(isA<FormatException>()),
    );
    final entry = parseLegacyInbox(
      <String, Object?>{'message': '构建失败'},
      fallbackId: 'run-57',
      now: now,
    );
    expect(entry.id, 'run-57');
    expect(entry.scheduledAt, now);
  });

  test('导入目录：成功即删文件，坏文件改名 .bad，重复的跳过', () async {
    final directory = await Directory.systemTemp.createTemp('reminder_inbox_');
    addTearDown(() => directory.delete(recursive: true));
    final store = ReminderStore(
      File(p.join(directory.path, 'reminders', 'reminders.json')),
    );
    final center = ReminderCenter(store: store, clock: () => now);
    final inbox = Directory(p.join(directory.path, 'reminder_inbox'));
    await inbox.create(recursive: true);

    File(p.join(inbox.path, 'a.json')).writeAsStringSync(
      jsonEncode(<String, Object?>{
        'id': 'build:o/r:57',
        'message': '构建失败 #57',
        'source': 'build-watch',
      }),
    );
    File(p.join(inbox.path, 'b.json')).writeAsStringSync('{ 坏的');
    File(p.join(inbox.path, 'c.json')).writeAsStringSync(
      jsonEncode(<String, Object?>{'id': 'build:o/r:57', 'message': '重复'}),
    );

    final result = await center.importInbox(inbox);
    expect(result.imported, 1);
    expect(result.skipped, 1);
    expect(result.quarantined, 1);

    final reminders = await center.list();
    expect(reminders, hasLength(1));
    expect(reminders.single.kind, ReminderKind.notice);
    expect(reminders.single.source, 'build-watch');

    final leftovers = inbox.listSync().whereType<File>().toList();
    expect(leftovers, hasLength(1));
    expect(leftovers.single.path, endsWith('.bad'));
  });

  test('目录不存在时返回全零，不建目录', () async {
    final directory = await Directory.systemTemp.createTemp('reminder_inbox_');
    addTearDown(() => directory.delete(recursive: true));
    final center = ReminderCenter(
      store: ReminderStore(File(p.join(directory.path, 'store.json'))),
    );
    final missing = Directory(p.join(directory.path, 'nope'));
    final result = await center.importInbox(missing);
    expect(result.imported, 0);
    expect(result.skipped, 0);
    expect(result.quarantined, 0);
    expect(await missing.exists(), isFalse);
  });
}
