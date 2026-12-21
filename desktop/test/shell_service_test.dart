import 'dart:io';

import 'package:dobuilder_app_kit/services/shell_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  const service = ShellService();

  test('目录不存在时打开终端会报错而不是启动进程', () async {
    final missing = p.join(
      Directory.systemTemp.path,
      'dobuilder-missing-${DateTime.now().microsecondsSinceEpoch}',
    );

    await expectLater(
      service.openTerminal(missing),
      throwsA(
        isA<ShellException>().having(
          (error) => error.message,
          'message',
          '目录不存在或已被移动',
        ),
      ),
    );
  });

  test('目录不存在时打开资源管理器会报错', () async {
    final missing = p.join(
      Directory.systemTemp.path,
      'dobuilder-missing-${DateTime.now().microsecondsSinceEpoch}',
    );

    await expectLater(
      service.openDirectory(missing),
      throwsA(isA<ShellException>()),
    );
  });
}
