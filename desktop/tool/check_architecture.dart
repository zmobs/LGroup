import 'dart:io';

import 'architecture_guard.dart';

/// 一个扫描根：目录 + 报告前缀（第二个根与 `lib/` 同名时用来区分）。
class _Root {
  const _Root(this.directory, this.reportPrefix);

  final Directory directory;
  final String? reportPrefix;
}

/// 架构边界门禁：把 `doc/architecture.md` 的分层规则跑一遍。
///
/// 用法：`dart run tool/check_architecture.dart [目录]`。
/// 不带参数时扫两处：主应用 `lib/` 与共享层 `../core/app_kit/lib`，
/// 外加「app_kit 不得 import package:do_builder」的单向依赖检查。
/// 有违规就打印清单并以退出码 1 结束；`flutter test` 里也有对应的门禁用例
/// （`test/architecture_gate_test.dart`），所以 `tool/check.ps1` 会自动卡住。
void main(List<String> args) {
  final roots = args.isEmpty
      ? <_Root>[
          _Root(Directory('lib'), null),
          _Root(Directory('../core/app_kit/lib'), '../core/app_kit/lib/'),
        ]
      : <_Root>[_Root(Directory(args.first), null)];

  final violations = <ArchitectureViolation>[];
  final hints = <String>[];
  for (final root in roots) {
    violations.addAll(
      scanArchitecture(root.directory, reportPrefix: root.reportPrefix),
    );
    hints.addAll(
      architectureBurnDown(root.directory, reportPrefix: root.reportPrefix),
    );
  }

  if (args.isEmpty) {
    violations.addAll(
      scanForbiddenImports(
        Directory('../core/app_kit/lib'),
        packages: const <String>{'do_builder'},
        reportPrefix: '../core/app_kit/lib/',
      ),
    );
  }

  if (hints.isNotEmpty) {
    stdout.writeln('基线可以下调（修掉了就顺手改小，防止下次又长回去）：');
    for (final hint in hints) {
      stdout.writeln('  $hint');
    }
    stdout.writeln('');
  }

  if (violations.isEmpty) {
    stdout.writeln(
      '架构边界检查通过：${roots.map((root) => root.directory.path).join('、')}',
    );
    return;
  }
  stderr.writeln('发现 ${violations.length} 处架构违规：');
  for (final violation in violations) {
    stderr.writeln('  $violation');
  }
  stderr.writeln('');
  stderr.writeln('规则说明：');
  for (final entry in architectureRules.entries) {
    stderr.writeln('  ${entry.key}: ${entry.value}');
  }
  exitCode = 1;
}
