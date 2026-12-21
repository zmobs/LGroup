import 'dart:io';

import 'ui_conventions_scanner.dart';

/// UI 规范门禁：把 `doc/ui-conventions.md` 里的硬性规则跑一遍。
///
/// 用法：`dart run tool/check_ui_conventions.dart [目录]`。
/// 不带参数时扫两处：主应用 `lib/` 与共享层 `../core/app_kit/lib`。
/// 有违规就打印清单并以退出码 1 结束；`flutter test` 里也有对应的门禁用例。
void main(List<String> args) {
  final targets = args.isEmpty
      ? const <String>['lib', '../core/app_kit/lib']
      : <String>[args.first];

  var failed = false;
  for (final target in targets) {
    final violations = scanUiConventions(Directory(target));
    if (violations.isEmpty) {
      stdout.writeln('UI 规范检查通过：$target');
      continue;
    }
    failed = true;
    stderr.writeln('发现 ${violations.length} 处 UI 规范违规（$target）：');
    for (final violation in violations) {
      stderr.writeln('  $violation');
    }
  }
  if (!failed) {
    return;
  }
  stderr.writeln('');
  stderr.writeln('规则说明：');
  for (final entry in uiConventionRules.entries) {
    stderr.writeln('  ${entry.key}: ${entry.value}');
  }
  exitCode = 1;
}
