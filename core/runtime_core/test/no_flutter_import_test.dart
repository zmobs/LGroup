import 'dart:io';

import 'package:test/test.dart';

/// 反向依赖门禁：执行内核必须能在无 Flutter 的环境里跑。
///
/// 出现下列任意一种就失败：
/// - `import 'package:flutter/...'`
/// - `import 'dart:ui'`
/// - 反向引用主工程 `lib/`
/// - 依赖主工程包 `do_builder`
/// - 反向引用 worker 包 `dobuilder_agent`
void main() {
  test('lib/ 不引用 Flutter、主力端或 worker', () {
    final offenders = <String>[];
    final patterns = <RegExp>[
      RegExp(r'''import\s+['"]package:flutter'''),
      RegExp(r'''import\s+['"]dart:ui'''),
      RegExp(r'''import\s+['"][^'"]*\.\./\.\./lib/'''),
      RegExp(r'''import\s+['"]package:do_builder'''),
      RegExp(r'''import\s+['"]package:dobuilder_agent'''),
    ];
    for (final entity in Directory('lib').listSync(recursive: true)) {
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
    expect(offenders, isEmpty, reason: '执行内核不得依赖 Flutter、主力端或 worker 本体');
  });

  test('pubspec 不依赖主工程、worker 或 Flutter', () {
    final pubspec = File('pubspec.yaml').readAsStringSync();
    expect(pubspec, isNot(contains('do_builder:')));
    expect(pubspec, isNot(contains('dobuilder_agent:')));
    expect(pubspec, isNot(contains('flutter:')));
    expect(pubspec, isNot(contains('sdk: flutter')));
  });
}
