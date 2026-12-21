import 'dart:io';

import 'package:dobuilder_reminder_core/dobuilder_reminder_core.dart';
import 'package:test/test.dart';

void main() {
  test('RunOn 只匹配绑定设备，all 匹配任意设备', () {
    const one = RunOn.one('dev_a');
    expect(one.matches('dev_a'), isTrue);
    expect(one.matches('dev_b'), isFalse);
    expect(one.matches(null), isFalse);
    expect(one.matches(''), isFalse);

    const all = RunOn.all();
    expect(all.matches('dev_a'), isTrue);
    expect(all.matches(null), isTrue);
  });

  test('RunOn JSON 形状固定并支持往返', () {
    expect(const RunOn.one('dev_a').toJson(), <String, Object?>{
      'scope': 'one',
      'deviceId': 'dev_a',
    });
    expect(const RunOn.all().toJson(), <String, Object?>{'scope': 'all'});
    expect(
      RunOn.tryParse(<String, dynamic>{'scope': 'all'}),
      const RunOn.all(),
    );
    expect(
      RunOn.tryParse(<String, dynamic>{'scope': 'one', 'deviceId': 'dev_a'}),
      const RunOn.one('dev_a'),
    );
    expect(RunOn.tryParse(null), isNull);
    expect(RunOn.tryParse(<String, dynamic>{'scope': 'one'}), isNull);
    expect(RunOn.tryParse(<String, dynamic>{'scope': 'weird'}), isNull);
  });

  test('parseReminderRequest 支持 runOn 且缺省绑定本机 deviceId', () {
    final now = DateTime(2026, 12, 18, 10);
    final bound = parseReminderRequest(
      <String, dynamic>{'message': '喝水', 'in': '5 分钟后'},
      now: now,
      defaultDeviceId: 'dev_local',
    );
    expect(bound.runOn, const RunOn.one('dev_local'));

    final all = parseReminderRequest(
      <String, dynamic>{
        'message': '喝水',
        'in': '5 分钟后',
        'runOn': <String, dynamic>{'scope': 'all'},
      },
      now: now,
      defaultDeviceId: 'dev_local',
    );
    expect(all.runOn, const RunOn.all());

    final other = parseReminderRequest(
      <String, dynamic>{
        'message': '喝水',
        'in': '5 分钟后',
        'runOn': <String, dynamic>{'scope': 'one', 'deviceId': 'dev_other'},
      },
      now: now,
      defaultDeviceId: 'dev_local',
    );
    expect(other.runOn, const RunOn.one('dev_other'));

    // 本机没有 deviceId 且未传 runOn：保持旧语义（不限制）。
    final legacy = parseReminderRequest(<String, dynamic>{
      'message': '喝水',
      'in': '5 分钟后',
    }, now: now);
    expect(legacy.runOn, isNull);

    expect(
      () => parseReminderRequest(<String, dynamic>{
        'message': '喝水',
        'in': '5 分钟后',
        'runOn': <String, dynamic>{'scope': 'one'},
      }, now: now),
      throwsA(isA<ReminderArgumentException>()),
    );
  });

  test('提醒落盘保留 runOn，旧数据缺少字段按不限制读取', () async {
    final directory = await Directory.systemTemp.createTemp('reminder-runon-');
    addTearDown(() => directory.delete(recursive: true));
    final store = ReminderStore(File('${directory.path}/reminders.json'));
    final center = ReminderCenter(
      store: store,
      clock: () => DateTime(2026, 12, 18, 10),
    );
    final created = await center.add(
      title: 'mac mini 上提醒我',
      kind: ReminderKind.timer,
      scheduledAt: DateTime(2026, 12, 18, 11),
      runOn: const RunOn.one('dev_mac'),
    );
    expect(created.runOn, const RunOn.one('dev_mac'));

    final loaded = await center.get(created.id);
    expect(loaded?.runOn, const RunOn.one('dev_mac'));

    // 直接写入一条没有 runOn 的旧格式提醒。
    final raw = await File('${directory.path}/reminders.json').readAsString();
    final legacy = raw.replaceFirst(RegExp(r',\s*"runOn":\s*\{[^}]*\}'), '');
    await File('${directory.path}/reminders.json').writeAsString(legacy);
    final old = await center.get(created.id);
    expect(old?.runOn, isNull);
  });
}
