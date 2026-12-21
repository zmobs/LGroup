import 'dart:convert';
import 'dart:io';

import 'package:dobuilder_reminder_core/dobuilder_reminder_core.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  late Directory dataDirectory;

  setUp(() async {
    dataDirectory = await Directory.systemTemp.createTemp('module_data_root_');
  });

  tearDown(() async {
    if (await dataDirectory.exists()) {
      await dataDirectory.delete(recursive: true);
    }
  });

  Future<void> writeSession(Object? payload) async {
    final file = File(p.join(dataDirectory.path, 'account', 'session.json'));
    await file.parent.create(recursive: true);
    await file.writeAsString(jsonEncode(payload));
  }

  test('未登录沿用数据目录本身，兼容旧数据位置', () {
    expect(moduleDataRoot(dataDirectory).path, dataDirectory.path);
    expect(
      ReminderStore.defaultFile(dataDirectory.path).path,
      p.join(dataDirectory.path, 'reminders', 'reminders.json'),
    );
  });

  test('登录后模块根目录为 modules/<accountId>，提醒存储随之隔离', () async {
    await writeSession({
      'user': {'id': 'user_123', 'email': 'a@example.com'},
      'access': 'x',
      'refresh': 'y',
    });

    expect(readAccountId(dataDirectory), 'user_123');
    expect(
      moduleDataRoot(dataDirectory).path,
      p.join(dataDirectory.path, 'modules', 'user_123'),
    );
    expect(
      ReminderStore.defaultFile(dataDirectory.path).path,
      p.join(
        dataDirectory.path,
        'modules',
        'user_123',
        'reminders',
        'reminders.json',
      ),
    );
  });

  test('账号 id 会收敛成安全目录名，坏数据按未登录处理', () async {
    await writeSession({
      'user': {'id': 'user/../evil id'},
    });
    expect(sanitizeAccountId('user/../evil id'), 'user_.._evil_id');
    expect(
      moduleDataRoot(dataDirectory).path,
      p.join(dataDirectory.path, 'modules', 'user_.._evil_id'),
    );

    await writeSession({
      'user': {'email': 'no-id@example.com'},
    });
    expect(readAccountId(dataDirectory), isNull);
    expect(moduleDataRoot(dataDirectory).path, dataDirectory.path);

    final broken = File(p.join(dataDirectory.path, 'account', 'session.json'));
    await broken.writeAsString('{not json');
    expect(readAccountId(dataDirectory), isNull);
    expect(moduleDataRoot(dataDirectory).path, dataDirectory.path);
  });

  test('显式指定账号优先于会话文件', () {
    expect(
      moduleDataRoot(dataDirectory, accountId: 'dev_other').path,
      p.join(dataDirectory.path, 'modules', 'dev_other'),
    );
  });
}
