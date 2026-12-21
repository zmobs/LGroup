import 'dart:io';

import 'package:test/test.dart';

/// 共享层不得反向依赖主应用。
///
/// `packages/app_kit` 是主终端与分身 UI 的公共依赖；一旦 import
/// `package:do_builder/...` 就形成包级环，也说明界面层的东西被塞回了共享层。
void main() {
  test('app_kit/lib 不 import package:do_builder', () {
    final violations = <String>[];
    final root = Directory('lib');
    for (final entity in root.listSync(recursive: true)) {
      if (entity is! File || !entity.path.endsWith('.dart')) {
        continue;
      }
      final source = entity.readAsStringSync();
      final lines = source.split('\n');
      for (var index = 0; index < lines.length; index++) {
        if (lines[index].contains('package:do_builder/')) {
          violations.add('${entity.path}:${index + 1}  ${lines[index].trim()}');
        }
      }
    }
    expect(violations, isEmpty, reason: violations.join('\n'));
  });
}
