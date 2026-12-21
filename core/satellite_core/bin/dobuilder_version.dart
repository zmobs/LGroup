import 'dart:io';

import 'package:dobuilder_satellite_core/dobuilder_satellite_core.dart';

/// `dobuilder-version` 可执行入口：只负责把参数交给 [runVersionCli]，然后按退出码退出。
///
/// 编译成单文件（Windows 示例）：
///   dart compile exe packages/satellite_core/bin/dobuilder_version.dart
///     -o dist/version/dobuilder-version.exe
Future<void> main(List<String> args) async {
  final code = await runVersionCli(args, out: stdout, err: stderr);
  await stdout.flush();
  exit(code);
}
