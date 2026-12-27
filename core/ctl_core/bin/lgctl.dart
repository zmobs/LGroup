import 'dart:io';

import 'package:lgroup_ctl_core/lgroup_ctl_core.dart';

Future<void> main(List<String> argv) async {
  exitCode = await runLgctlCli(argv);
}
