import 'dart:io';

import 'package:lgroup_hub_core/hub_core.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  late Directory temp;

  setUp(() {
    temp = Directory.systemTemp.createTempSync('hub_log_');
  });

  tearDown(() {
    if (temp.existsSync()) {
      temp.deleteSync(recursive: true);
    }
  });

  test('按大小轮转并保留一份历史，格式包含时间/级别/标签', () {
    final file = File(p.join(temp.path, 'logs', 'hub.log'));
    final clock = DateTime(2026, 12, 28, 9, 8, 7, 123);
    final logger = HubLogger(file: file, maxBytes: 160, clock: () => clock);
    final previous = File(p.join(temp.path, 'logs', 'hub.previous.log'));
    for (var i = 0; i < 12; i++) {
      logger.info('Hub', 'line-$i ${'x' * 20}');
    }
    logger.close();

    expect(file.existsSync(), isTrue);
    expect(previous.existsSync(), isTrue);
    expect(file.lengthSync(), lessThanOrEqualTo(160));
    expect(previous.lengthSync(), lessThanOrEqualTo(160));
    final current = file.readAsStringSync();
    expect(current, contains('2026-12-28 09:08:07.123 [INFO] [Hub] line-11'));
    expect(previous.readAsStringSync(), isNot(contains('line-11')));
  });

  test('错误附带 error 与堆栈前 16 行；关闭后不再写', () {
    final file = File(p.join(temp.path, 'hub.log'));
    final logger = HubLogger(file: file);
    StackTrace trace() {
      try {
        throw StateError('trace');
      } on StateError catch (error, stackTrace) {
        return stackTrace;
      }
    }

    logger.error(
      'Hub',
      'broke',
      error: StateError('boom'),
      stackTrace: trace(),
    );
    final text = file.readAsStringSync();
    expect(text, contains('[ERROR] [Hub] broke'));
    expect(text, contains('error: Bad state: boom'));
    final stackLines = text
        .split('\n')
        .where((line) => line.startsWith('    '))
        .length;
    expect(stackLines, lessThanOrEqualTo(17));

    logger.close();
    logger.info('Hub', 'after-close');
    expect(file.readAsStringSync(), isNot(contains('after-close')));
  });

  test('日志目录不可写时不抛异常', () {
    final blocker = File(p.join(temp.path, 'not-a-dir'));
    blocker.writeAsStringSync('x');
    final logger = HubLogger(file: File(p.join(blocker.path, 'hub.log')));
    expect(() => logger.info('Hub', 'ignored'), returnsNormally);
    logger.close();
  });
}
