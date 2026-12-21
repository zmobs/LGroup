import 'dart:io';

import 'package:test/test.dart';

/// 反向依赖门禁：聊天内核必须能在无 Flutter 的环境里跑。
///
/// 出现下列任何一种就失败（见 doc/chat-core-ipc-plan.md §3.1）：
/// - `import 'package:flutter/...'`
/// - `import 'dart:ui'`
/// - 反向引用主工程 `lib/`（`../../lib/`）
/// - 依赖主工程包 `do_builder`
void main() {
  test('lib/ 不引入 Flutter 或主力端代码', () {
    final offenders = <String>[];
    final patterns = <RegExp>[
      RegExp(r'''import\s+['"]package:flutter'''),
      RegExp(r'''import\s+['"]dart:ui'''),
      RegExp(r'''import\s+['"][^'"]*\.\./\.\./lib/'''),
      RegExp(r'''import\s+['"]package:do_builder'''),
    ];
    final lib = Directory('lib');
    for (final entity in lib.listSync(recursive: true)) {
      if (entity is! File || !entity.path.endsWith('.dart')) {
        continue;
      }
      final source = entity.readAsStringSync();
      for (final pattern in patterns) {
        if (pattern.hasMatch(source)) {
          offenders.add('${entity.path}: ${pattern.pattern}');
        }
      }
    }
    expect(offenders, isEmpty, reason: '聊天内核不得依赖 Flutter 或主力端代码');
  });

  test('pubspec 不依赖主工程或 Flutter', () {
    final pubspec = File('pubspec.yaml').readAsStringSync();
    expect(pubspec, isNot(contains('do_builder:')));
    expect(pubspec, isNot(contains('flutter:')));
    expect(pubspec, isNot(contains('sdk: flutter')));
  });
}
