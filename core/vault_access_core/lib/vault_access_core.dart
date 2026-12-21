/// 保险箱本机 CLI 访问内核（纯 Dart）。
library;

export 'src/cli.dart'
    show
        runVaultCli,
        vaultExitAuth,
        vaultExitNetwork,
        vaultExitNotFound,
        vaultExitOk,
        vaultExitUnavailable,
        vaultExitUnexpected,
        vaultExitUsage;
export 'src/client.dart';
export 'src/protocol.dart';
