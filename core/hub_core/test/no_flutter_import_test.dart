import 'dart:io';

import 'package:test/test.dart';

/// 反向依赖门禁：Hub 内核必须能在无 Flutter 的环境里跑（`dart compile exe` / daemon）。
void main() {
  test('lib/ 不引用 Flutter 或主力端代码', () {
    final offenders = <String>[];
    final patterns = <RegExp>[
      RegExp(r'''import\s+['"]package:flutter'''),
      RegExp(r'''import\s+['"]dart:ui'''),
      RegExp(r'''import\s+['"][^'"]*\.\./\.\./lib/'''),
      RegExp(r'''import\s+['"]package:lgroup/'''),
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
    expect(offenders, isEmpty, reason: 'Hub 内核不得依赖 Flutter 或主力端代码');
  });

  test('pubspec 不依赖主工程与 Flutter', () {
    final pubspec = File('pubspec.yaml').readAsStringSync();
    expect(pubspec, isNot(contains('lgroup:')));
    expect(pubspec, isNot(contains('flutter:')));
    expect(pubspec, isNot(contains('sqflite')));
    expect(pubspec, contains('lgroup_chat_core'));
  });
}
