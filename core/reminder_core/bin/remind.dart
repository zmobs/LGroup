import 'dart:io';

import 'package:dobuilder_reminder_core/dobuilder_reminder_core.dart';

/// `remind` 可执行入口：只负责把参数交给 [runReminderCli]，然后按退出码退出。
///
/// 编译成单文件（Windows 示例）：
///   dart compile exe packages/reminder_core/bin/remind.dart -o dist/remind.exe
Future<void> main(List<String> args) async {
  final code = await runReminderCli(args, out: stdout, err: stderr);
  await stdout.flush();
  exit(code);
}
