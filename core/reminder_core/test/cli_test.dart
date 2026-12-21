import 'dart:convert';
import 'dart:io';

import 'package:dobuilder_reminder_core/dobuilder_reminder_core.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

/// CLI 端到端：只通过命令行参数与 JSON 输出，不碰内部对象。
void main() {
  late Directory directory;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('reminder_cli_');
  });

  tearDown(() async {
    if (await directory.exists()) {
      await directory.delete(recursive: true);
    }
  });

  Future<({int code, String out, String err})> run(List<String> args) async {
    final out = StringBuffer();
    final err = StringBuffer();
    final code = await runReminderCli(
      <String>['--data-dir', directory.path, ...args],
      out: out,
      err: err,
    );
    return (code: code, out: out.toString(), err: err.toString());
  }

  Map<String, Object?> decode(({int code, String out, String err}) result) {
    return jsonDecode(result.out.trim()) as Map<String, Object?>;
  }

  test('add --json 落库并回显 id；list 能查到', () async {
    final added = await run(<String>[
      'add',
      '--title',
      '构建失败 #57',
      '--body',
      'quality、agent',
      '--url',
      'https://github.com/o/r/actions/runs/57',
      '--severity',
      'error',
      '--source',
      'build-watch',
      '--dedupe',
      'build:o/r:57',
      '--json',
    ]);
    expect(added.code, exitOk);
    final payload = decode(added);
    expect(payload['ok'], isTrue);
    final data = payload['data']! as Map<String, Object?>;
    expect(data['id'], 'build:o/r:57');
    expect(data['severity'], 'error');
    expect(
      File(p.join(directory.path, 'reminders', 'reminders.json')).existsSync(),
      isTrue,
    );

    final listed = await run(<String>['list', '--json']);
    final listPayload = decode(listed);
    expect((listPayload['data']! as Map<String, Object?>)['count'], 1);
  });

  test('--delivery 写入单条投递方式，非法值退出 2', () async {
    final added = await run(<String>[
      'add',
      '--title',
      '喝水',
      '--in',
      '10m',
      '--delivery',
      'sound',
      '--json',
    ]);
    expect(added.code, exitOk);
    final data = decode(added)['data']! as Map<String, Object?>;
    expect(data['delivery'], 'sound');

    final bad = await run(<String>[
      'add',
      '--title',
      '喝水',
      '--delivery',
      'bogus',
      '--json',
    ]);
    expect(bad.code, exitUsage);
  });

  test('--kind condition 写入条件触发器，list 可按条件筛选', () async {
    final added = await run(<String>[
      'add',
      '--title',
      '余额不足',
      '--kind',
      'condition',
      '--panel',
      'wallet',
      '--metric',
      'wallet.balance',
      '--op',
      'lt',
      '--threshold',
      '100',
      '--json',
    ]);
    expect(added.code, exitOk);
    final data = decode(added)['data']! as Map<String, Object?>;
    expect(data['kind'], 'condition');
    expect((data['condition']! as Map<String, Object?>)['threshold'], 100);

    final listed = await run(<String>['list', '--kind', 'condition', '--json']);
    final listData = decode(listed)['data']! as Map<String, Object?>;
    expect(listData['count'], 1);

    final bad = await run(<String>[
      'add',
      '--title',
      '缺参数',
      '--kind',
      'condition',
      '--json',
    ]);
    expect(bad.code, exitUsage);
  });

  test('--in 相对时间生成 timer；ack 置为完成', () async {
    final added = await run(<String>[
      'add',
      '--title',
      '写日记',
      '--in',
      '10m',
      '--json',
    ]);
    expect(decode(added)['ok'], isTrue);
    final reminder = decode(added)['data']! as Map<String, Object?>;
    expect(reminder['kind'], 'timer');

    final acked = await run(<String>[
      'ack',
      reminder['id']! as String,
      '--json',
    ]);
    expect(acked.code, exitOk);
    expect((decode(acked)['data']! as Map<String, Object?>)['status'], 'done');

    final pending = await run(<String>[
      'list',
      '--status',
      'pending',
      '--json',
    ]);
    expect((decode(pending)['data']! as Map<String, Object?>)['count'], 0);
  });

  test('找不到 / 参数错误有明确退出码与 code', () async {
    final missing = await run(<String>['show', 'nope', '--json']);
    expect(missing.code, exitNotFound);
    expect(decode(missing)['code'], 'not_found');

    final invalid = await run(<String>['add', '--json']);
    expect(invalid.code, exitUsage);
    expect(decode(invalid)['code'], 'invalid_argument');

    final unknown = await run(<String>['wat', '--json']);
    expect(unknown.code, exitUsage);
  });

  test('import 把旧收件箱导入 CLI 存储', () async {
    final inbox = Directory(p.join(directory.path, 'reminder_inbox'));
    await inbox.create(recursive: true);
    File(p.join(inbox.path, '57.json')).writeAsStringSync(
      jsonEncode(<String, Object?>{
        'id': 'build:o/r:57',
        'message': '构建失败 #57\nhttps://github.com/o/r/actions/runs/57',
        'source': 'build-watch',
      }),
    );

    final result = await run(<String>['import', '--json']);
    expect(result.code, exitOk);
    final data = decode(result)['data']! as Map<String, Object?>;
    expect(data['imported'], 1);
    expect(await Directory(inbox.path).list().isEmpty, isTrue);

    final listed = await run(<String>['list', '--json']);
    final reminders =
        (decode(listed)['data']! as Map<String, Object?>)['reminders']
            as List<Object?>;
    expect(reminders, hasLength(1));
  });

  test('dirs 输出解析结果，便于外部应用排查', () async {
    final result = await run(<String>['dirs', '--json']);
    expect(result.code, exitOk);
    final data = decode(result)['data']! as Map<String, Object?>;
    expect(data['dataDirectory'], directory.path);
    expect('${data['store']}', endsWith('reminders.json'));
  });

  test('无参数打印用法，退出码 2', () async {
    final result = await run(<String>[]);
    expect(result.code, exitUsage);
    expect(result.out, contains('提醒中心 CLI'));
  });

  test('相对时间解析', () {
    expect(parseRelativeDuration('10m'), const Duration(minutes: 10));
    expect(parseRelativeDuration('2h'), const Duration(hours: 2));
    expect(parseRelativeDuration('1d'), const Duration(days: 1));
    expect(parseRelativeDuration('1h30m'), const Duration(minutes: 90));
    expect(() => parseRelativeDuration('明天'), throwsA(isA<FormatException>()));
  });
}
