import 'dart:io';

import 'package:dobuilder_vault_access_core/vault_access_core.dart';

Future<void> main(List<String> argv) async {
  exitCode = await runVaultCli(argv);
}
