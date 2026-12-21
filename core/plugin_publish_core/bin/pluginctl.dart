import 'dart:io';

import 'package:dobuilder_plugin_publish_core/dobuilder_plugin_publish_core.dart';

/// `pluginctl` 可执行入口：只把参数交给 [runPluginPublishCli]，再按退出码退出。
///
/// 编译成单文件（Windows）：
///   dart compile exe packages/plugin_publish_core/bin/pluginctl.dart -o dist/pluginctl/pluginctl.exe
Future<void> main(List<String> args) async {
  final code = await runPluginPublishCli(args, out: stdout, err: stderr);
  await stdout.flush();
  await stderr.flush();
  exit(code);
}
