import 'dart:io';

import 'package:lgroup_reminder_core/lgroup_reminder_core.dart';
import 'package:test/test.dart';

void main() {
  test('发信人序列化与解析：保留类型、id、名称与认证标记', () {
    const sender = ReminderSender(
      kind: ReminderSenderKind.externalApp,
      id: 'app_3f9a1c2b',
      name: '构建系统',
      verified: true,
    );
    final parsed = ReminderSender.fromJson(sender.toJson())!;
    expect(parsed.kind, ReminderSenderKind.externalApp);
    expect(parsed.id, 'app_3f9a1c2b');
    expect(parsed.name, '构建系统');
    expect(parsed.verified, isTrue);
    expect(parsed.isExternal, isTrue);
  });

  test('发信人解析：结构缺失或全空返回 null，未知类型回退外部应用', () {
    expect(ReminderSender.fromJson(null), isNull);
    expect(ReminderSender.fromJson({'id': ' ', 'name': ''}), isNull);
    final fallback = ReminderSender.fromJson({
      'kind': 'unknown',
      'id': 'cli',
      'name': '命令行',
    })!;
    expect(fallback.kind, ReminderSenderKind.externalApp);
    expect(fallback.verified, isFalse);
  });

  test('按旧来源推导发信人：内置/本机/命令行/未知来源各有类型', () {
    expect(ReminderSender.forSource('manual')!.kind, ReminderSenderKind.self);
    expect(ReminderSender.forSource('diary')!.name, '日记');
    expect(ReminderSender.forSource('cli')!.kind, ReminderSenderKind.cli);
    expect(
      ReminderSender.forSource('build-watch')!.kind,
      ReminderSenderKind.device,
    );
    expect(
      ReminderSender.forSource('approval')!.kind,
      ReminderSenderKind.builtin,
    );
    final external = ReminderSender.forSource('some-app')!;
    expect(external.kind, ReminderSenderKind.externalApp);
    expect(external.verified, isFalse);
    expect(external.name, 'some-app');
    expect(ReminderSender.forSource('  '), isNull);
  });

  test('新建提醒自动补齐发信人，list 可按发信人筛选', () async {
    final dir = Directory.systemTemp.createTempSync('reminder_sender_');
    addTearDown(() => dir.deleteSync(recursive: true));
    final center = ReminderCenter(
      store: ReminderStore(File('${dir.path}/reminders.json')),
    );
    final build = await center.add(
      title: '构建失败',
      kind: ReminderKind.notice,
      source: 'build-watch',
    );
    expect(build.sender?.kind, ReminderSenderKind.device);
    expect(build.sender?.name, '构建守望');
    final manual = await center.add(title: '写日记', source: 'manual');
    expect(manual.sender?.kind, ReminderSenderKind.self);
    final filtered = await center.list(senderId: 'build-watch');
    expect(filtered.map((item) => item.id), <String>[build.id]);
  });

  test('提醒读写：带 sender 的 JSON 往返一致，旧数据没有 sender 为 null', () {
    final now = DateTime(2026, 12, 29, 10);
    final reminder = Reminder(
      id: 'r1',
      title: '构建失败',
      kind: ReminderKind.notice,
      source: 'build-watch',
      sender: const ReminderSender(
        kind: ReminderSenderKind.externalApp,
        id: 'app_1',
        name: '构建系统',
        verified: true,
      ),
      severity: ReminderSeverity.error,
      scheduledAt: now,
      createdAt: now,
    );
    final parsed = Reminder.fromJson(reminder.toJson())!;
    expect(parsed.sender?.id, 'app_1');
    expect(parsed.sender?.name, '构建系统');
    expect(parsed.sender?.verified, isTrue);

    final legacy = reminder.toJson()..remove('sender');
    expect(Reminder.fromJson(legacy)!.sender, isNull);
  });
}
