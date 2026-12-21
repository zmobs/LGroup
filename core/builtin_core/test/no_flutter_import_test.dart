import 'dart:io';

import 'package:test/test.dart';

/// 反向依赖门禁：内置能力实现必须能在无 Flutter 的环境里跑（daemon 直接用）。
void main() {
  test('lib/ 不引用 Flutter、dart:ui 或主力端代码', () {
    final offenders = <String>[];
    final patterns = <RegExp>[
      RegExp(r'''import\s+['"]package:flutter'''),
      RegExp(r'''import\s+['"]dart:ui'''),
      RegExp(r'''import\s+['"][^'"]*\.\./\.\./lib/'''),
      RegExp(r'''import\s+['"]package:do_builder'''),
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
    expect(offenders, isEmpty, reason: '内置能力实现不得依赖 Flutter 或主力端代码');
  });

  test('pubspec 不依赖主工程或 Flutter', () {
    final pubspec = File('pubspec.yaml').readAsStringSync();
    expect(pubspec, isNot(contains('do_builder:')));
    expect(pubspec, isNot(contains('flutter:')));
    expect(pubspec, isNot(contains('sdk: flutter')));
  });
}
