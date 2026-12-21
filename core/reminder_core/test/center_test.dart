import 'dart:io';

import 'package:dobuilder_reminder_core/dobuilder_reminder_core.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  late Directory directory;
  late ReminderStore store;
  late ReminderCenter center;
  late DateTime now;
  var sequence = 0;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('reminder_center_');
    now = DateTime(2026, 12, 13, 10);
    sequence = 0;
    store = ReminderStore(
      File(p.join(directory.path, 'reminders', 'reminders.json')),
    );
    center = ReminderCenter(
      store: store,
      clock: () => now,
      idGenerator: () => 'r${++sequence}',
    );
  });

  tearDown(() async {
    if (await directory.exists()) {
      await directory.delete(recursive: true);
    }
  });

  test('默认是通知：投递即待处理，来源缺省 manual', () async {
    final reminder = await center.add(title: '  构建失败 #57  ');
    expect(reminder.kind, ReminderKind.notice);
    expect(reminder.status, ReminderStatus.pending);
    expect(reminder.title, '构建失败 #57');
    expect(reminder.source, 'manual');
    expect(reminder.id, 'r1');
    expect(reminder.scheduledAt, now);
  });

  test('定时提醒必须给 scheduledAt', () async {
    expect(
      () => center.add(title: '写日记', kind: ReminderKind.timer),
      throwsA(isA<ReminderValidationException>()),
    );
    final reminder = await center.add(
      title: '写日记',
      kind: ReminderKind.timer,
      scheduledAt: now.add(const Duration(hours: 1)),
    );
    expect(reminder.kind, ReminderKind.timer);
    expect(reminder.isDue(now), isFalse);
    expect(reminder.isDue(now.add(const Duration(hours: 2))), isTrue);
  });

  test('投递方式随 JSON 落盘；未知值回退为跟随默认', () async {
    final reminder = await center.add(
      title: '喝水',
      kind: ReminderKind.timer,
      scheduledAt: now.add(const Duration(hours: 1)),
      delivery: ReminderDelivery.sound,
    );
    expect(reminder.toJson()['delivery'], 'sound');

    final reloaded = await store.load();
    expect(reloaded.single.delivery, ReminderDelivery.sound);

    final unknown = Reminder.fromJson(<String, Object?>{
      ...reminder.toJson(),
      'delivery': 'bogus',
    });
    expect(unknown?.delivery, isNull);
    expect(reminder.copyWith(clearDelivery: true).delivery, isNull);
  });

  test('条件提醒带 condition 落盘；缺 condition 拒绝', () async {
    expect(
      () => center.add(title: '余额', kind: ReminderKind.condition),
      throwsA(isA<ReminderValidationException>()),
    );
    final reminder = await center.add(
      title: '余额',
      kind: ReminderKind.condition,
      source: 'condition',
      condition: const ReminderCondition(
        panelId: 'wallet',
        metricId: 'wallet.balance',
        comparator: ReminderComparator.lt,
        threshold: 100,
      ),
    );
    expect(reminder.toJson()['kind'], 'condition');
    expect(
      (reminder.toJson()['condition']! as Map<String, Object?>)['metricId'],
      'wallet.balance',
    );

    final reloaded = await store.load();
    expect(reloaded.single.condition?.panelId, 'wallet');
    expect(reloaded.single.condition?.comparator, ReminderComparator.lt);
    expect(reloaded.single.condition?.enabled, isTrue);
  });

  test('标题与链接校验', () async {
    expect(
      () => center.add(title: '   '),
      throwsA(isA<ReminderValidationException>()),
    );
    expect(
      () => center.add(title: 'x' * (ReminderLimits.titleMaxLength + 1)),
      throwsA(isA<ReminderValidationException>()),
    );
    expect(
      () => center.add(title: '构建失败', url: 'ftp://example.com'),
      throwsA(isA<ReminderValidationException>()),
    );
    final reminder = await center.add(
      title: '构建失败',
      url: 'https://github.com/o/r/actions/runs/1',
    );
    expect(reminder.url, startsWith('https://'));
  });

  test('同 id 幂等：重复投递返回第一条，不覆盖内容', () async {
    final first = await center.add(id: 'build:o/r:57', title: '构建失败 #57');
    final second = await center.add(id: 'build:o/r:57', title: '构建失败 #57（重投）');
    expect(second.id, first.id);
    expect(second.title, '构建失败 #57');
    expect(await center.list(), hasLength(1));
  });

  test('list 支持按状态/来源/类型过滤并按创建时间倒序', () async {
    await center.add(title: '旧通知', source: 'build-watch');
    now = now.add(const Duration(minutes: 1));
    await center.add(title: '新通知', source: 'build-watch');
    now = now.add(const Duration(minutes: 1));
    final timer = await center.add(
      title: '写日记',
      kind: ReminderKind.timer,
      scheduledAt: now.add(const Duration(hours: 1)),
      source: 'manual',
    );
    await center.ack(timer.id);

    final all = await center.list();
    expect(all.map((item) => item.title), ['写日记', '新通知', '旧通知']);

    final pending = await center.list(status: ReminderStatus.pending);
    expect(pending, hasLength(2));

    final fromBuild = await center.list(source: 'build-watch');
    expect(fromBuild, hasLength(2));

    final timers = await center.list(kind: ReminderKind.timer);
    expect(timers, hasLength(1));

    final limited = await center.list(limit: 1);
    expect(limited, hasLength(1));
    expect(limited.single.title, '写日记');
  });

  test('ack 置为完成并幂等；找不到抛异常', () async {
    final reminder = await center.add(title: '构建失败 #57');
    final done = await center.ack(reminder.id);
    expect(done.status, ReminderStatus.done);
    expect(done.completedAt, now);

    final again = await center.ack(reminder.id);
    expect(again.status, ReminderStatus.done);

    expect(
      () => center.ack('missing'),
      throwsA(isA<ReminderNotFoundException>()),
    );
  });

  test('cancel 返回是否命中；markAnnounced 只写一次展示时间', () async {
    final reminder = await center.add(title: '构建失败 #57');
    expect(await center.markAnnounced([reminder.id, reminder.id]), 1);
    final announced = (await center.get(reminder.id))!;
    expect(announced.announcedAt, now);
    expect(announced.status, ReminderStatus.pending);
    expect(await center.markAnnounced([reminder.id]), 0);

    expect(await center.cancel(reminder.id), isTrue);
    expect(await center.cancel(reminder.id), isFalse);
    expect(await center.get(reminder.id), isNull);
  });
}
