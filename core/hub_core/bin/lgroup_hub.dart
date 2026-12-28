import 'dart:io';

import 'package:lgroup_hub_core/hub_core.dart';

/// `lgroup-hub` 可执行入口：参数解析在 `runHubCli`，这里只负责退出码与冲刷输出。
Future<void> main(List<String> args) async {
  final code = await runHubCli(args, out: stdout, err: stderr);
  await stdout.flush();
  await stderr.flush();
  exit(code);
}
