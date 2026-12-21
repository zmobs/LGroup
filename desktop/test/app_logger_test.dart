import 'dart:io';

import 'package:dobuilder_app_kit/core/app_logger.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory tempDir;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('dobuilder_logger_test_');
  });

  tearDown(() {
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  });

  test('日志超阈值轮转保留多份历史，第一份沿用 previous 命名', () async {
    final logsDir = Directory('${tempDir.path}/logs')
      ..createSync(recursive: true);
    final logFile = File('${logsDir.path}/dobuilder.log');

    // 预置历史文件，验证轮转链：previous→.2→.3，.4 应被删除。
    File('${logsDir.path}/dobuilder.previous.log').writeAsStringSync('prev');
    File('${logsDir.path}/dobuilder.2.log').writeAsStringSync('two');
    File('${logsDir.path}/dobuilder.4.log').writeAsStringSync('stale');
    // 主日志写超 2MB 触发轮转。
    logFile.writeAsStringSync('x' * (2 * 1024 * 1024 + 10));

    await AppLogger.instance.init(tempDir);

    expect(
      File('${logsDir.path}/dobuilder.previous.log').lengthSync(),
      2 * 1024 * 1024 + 10,
      reason: '原主日志应完整轮转为 previous',
    );
    expect(
      File('${logsDir.path}/dobuilder.2.log').readAsStringSync(),
      'prev',
      reason: '原 previous 应顺移为 .2',
    );
    expect(
      File('${logsDir.path}/dobuilder.3.log').readAsStringSync(),
      'two',
      reason: '原 .2 应顺移为 .3',
    );
    expect(
      File('${logsDir.path}/dobuilder.4.log').existsSync(),
      isFalse,
      reason: '超出保留份数的 .4 应被删除',
    );
  });
}
