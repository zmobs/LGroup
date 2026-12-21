import 'dart:convert';
import 'dart:io';

import 'package:dobuilder_reminder_core/dobuilder_reminder_core.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  late Directory directory;
  late File file;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('reminder_store_');
    file = File(p.join(directory.path, 'reminders', 'reminders.json'));
  });

  tearDown(() async {
    if (await directory.exists()) {
      await directory.delete(recursive: true);
    }
  });

  Reminder buildReminder(String id, {String title = '写日记'}) => Reminder(
    id: id,
    title: title,
    kind: ReminderKind.timer,
    source: 'test',
    severity: ReminderSeverity.info,
    scheduledAt: DateTime(2026, 12, 13, 20),
    createdAt: DateTime(2026, 12, 13, 10),
  );

  test('没有文件时读成空列表', () async {
    final store = ReminderStore(file);
    expect(await store.load(), isEmpty);
  });

  test('mutate 落盘后能读回，中文与换行不丢', () async {
    final store = ReminderStore(file);
    await store.mutate((items) {
      items.add(buildReminder('r1'));
      items.add(
        Reminder(
          id: 'r2',
          title: '构建失败 #57',
          body: 'quality、agent\nhttps://github.com/x/y/actions/runs/1',
          kind: ReminderKind.notice,
          source: 'build-watch',
          severity: ReminderSeverity.error,
          scheduledAt: DateTime(2026, 12, 13, 10, 52),
          createdAt: DateTime(2026, 12, 13, 10, 52),
        ),
      );
    });

    final loaded = await ReminderStore(file).load();
    expect(loaded, hasLength(2));
    final notice = loaded.firstWhere((item) => item.id == 'r2');
    expect(notice.title, '构建失败 #57');
    expect(notice.body, contains('quality、agent'));
    expect(notice.body, contains('\n'));
    expect(notice.severity, ReminderSeverity.error);
    expect(notice.kind, ReminderKind.notice);

    final raw = jsonDecode(await file.readAsString()) as Map<String, Object?>;
    expect(raw['schemaVersion'], 1);
    expect(raw['reminders'], isA<List<Object?>>());
  });

  test('写入是临时文件 + rename，不留 .tmp 残渣', () async {
    final store = ReminderStore(file);
    await store.mutate((items) => items.add(buildReminder('r1')));
    final leftovers = file.parent
        .listSync()
        .whereType<File>()
        .where((item) => item.path.endsWith('.tmp'))
        .toList();
    expect(leftovers, isEmpty);
  });

  test('JSON 损坏时抛 ReminderStoreException，不静默清空', () async {
    await file.parent.create(recursive: true);
    await file.writeAsString('{ 坏掉的');
    final store = ReminderStore(file);
    expect(() => store.load(), throwsA(isA<ReminderStoreException>()));
    // 原文件还在，便于人工修复。
    expect(await file.exists(), isTrue);
  });

  test('同一进程并发 mutate 不会丢写', () async {
    final store = ReminderStore(file);
    await Future.wait(<Future<void>>[
      for (var index = 0; index < 20; index++)
        store.mutate((items) => items.add(buildReminder('r$index'))),
    ]);
    final loaded = await store.load();
    expect(loaded, hasLength(20));
    expect(loaded.map((item) => item.id).toSet(), hasLength(20));
  });
}
