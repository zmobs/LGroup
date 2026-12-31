import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../attachment/hub_blob_staging.dart'
    show kHubBlobStagingDefaultThresholdBytes;
import '../backup/hub_backup_crypto.dart';
import '../daemon/control_client.dart';
import '../daemon/control_endpoint.dart';
import '../daemon/hub_daemon.dart';
import '../host/hub_host_migration.dart';
import '../hub_paths.dart';
import '../hub_version.dart';
import '../link/hub_lan_link.dart';

const String _usage =
    '''
LGroup Hub daemon $kHubCoreVersion

用法：
  lgroup-hub serve [--data-dir DIR] [--verbose] [--primary-terminal-id ID]
                   [--relay-url URL] [--relay-token TOKEN] [--lan-inbound-port PORT]
                   [--blob-stage-url URL] [--blob-stage-token TOKEN]
                   [--blob-stage-threshold BYTES]
                   [--backup-enabled] [--backup-attachments]
                   [--backup-url URL] [--backup-token TOKEN]
                   [--backup-interval SECONDS]
                   [--backup-key-protection file|dpapi|passphrase]
                   [--backup-key-passphrase PASSPHRASE]
                   [--pair-api-url URL] [--pair-api-token TOKEN] [--hub-name NAME]
  lgroup-hub status [--data-dir DIR]
  lgroup-hub backup <status|run|push|verify|restore|restore-attachments> [--data-dir DIR]
                   [--source outbox|cloud] [--export FILE]
  lgroup-hub backup restore [--source outbox|cloud] [--hub-id ID] [--token TOKEN]
                   [--target FILE] [--dry-run] [--data-dir DIR]
  lgroup-hub backup restore-attachments [--source outbox|cloud] [--hub-id ID]
                   [--token TOKEN] [--dry-run] [--data-dir DIR]
  lgroup-hub host export <file> --passphrase PASS [--include-identity] [--data-dir DIR]
  lgroup-hub host import <file> --passphrase PASS [--data-dir DIR] [--force]
                   [--primary-terminal-id ID] [--reuse-identity]
  lgroup-hub host verify <file> [--passphrase PASS]
  lgroup-hub host handoff [--migrated-to TEXT] [--note TEXT] [--stop] [--data-dir DIR]
  lgroup-hub host handoff-cancel [--data-dir DIR]
  lgroup-hub pair <code|status|cancel> [--data-dir DIR] [--hub-name NAME] [--code CODE]
  lgroup-hub invoke <command> [--data-dir DIR] [--args JSON] [--principal ID] [--req-id ID]
  lgroup-hub shutdown [--data-dir DIR]
  lgroup-hub version

选项：
  --data-dir DIR              数据目录（默认 %APPDATA%/DoBuilder/data 等，见 HubPaths）；
                              也可用环境变量 LGROUP_HUB_DATA_DIR
  --primary-terminal-id ID    首次启动时写入 hub_meta.primary_terminal_id（已有值不覆盖）
  --verbose                   日志同时写控制台（serve）
  --relay-url URL             云端中继 WebSocket 地址（如 wss://host/api/hub/relay；留空不连中继）
  --relay-token TOKEN         中继鉴权令牌（作为 Authorization: Bearer 头发送）
  --lan-inbound-port PORT     面向客户端/手机的 LAN 入站监听端口（默认 48987）
  --blob-stage-url URL        R2 临时加密投递端点（如 https://host；留空禁用，
                              默认关闭；仅跨网大文件使用，不影响 LAN 分块传输）
  --blob-stage-token TOKEN    临时投递鉴权令牌（作为 Authorization: Bearer 头发送）
  --blob-stage-threshold BYTES 达到该字节数的附件才走临时投递（默认 4194304）
  --backup-enabled            开启可选 hub.db 加密备份（默认关闭；关闭时零副作用）
  --backup-attachments        同时增量加密备份 hub/attachments/（默认关闭；需开启备份）
  --backup-url URL            云端备份暂存端点（如 https://host；未配置时密文块只留本机 outbox）
  --backup-token TOKEN        备份端点鉴权令牌（作为 Authorization: Bearer 头发送）
  --backup-interval SECONDS   备份周期（默认 300 秒）
  --backup-key-protection file|dpapi|passphrase
                              备份密钥保护方式（默认 file 兼容旧明文 0600；dpapi 仅 Windows）
  --backup-key-passphrase PASSPHRASE
                              口令保护的备份密钥口令（保护方式为 passphrase 时必填）
  --hub-id ID                 backup restore 从云端拉取时覆盖 hubId（默认当前 Hub）
  --token TOKEN               backup restore 从云端拉取时覆盖 Authorization Bearer 令牌
  --target FILE               backup restore 写入指定 hub.db 路径（默认当前活动库）
  --dry-run                   backup restore 只校验并输出报告，不写回目标库
  --pair-api-url URL          一次性配对码会合端点（lg-server 基址，如 https://host）
  --pair-api-token TOKEN      配对会合端点鉴权令牌（作为 Authorization: Bearer 头发送）
  --hub-name NAME             生成配对码时上报的 Hub 显示名（可选）
  --code CODE                 查询/取消指定配对码（pair status 可选；默认当前活动配对码）
  --passphrase PASS           host 迁移包口令（或环境变量 LGROUP_HUB_MIGRATION_PASSPHRASE）
  --include-identity          host export 时把旧 identity.json 一并加密进包（默认不带旧私钥）
  --reuse-identity            host import 时复用包内旧 identity.json（默认新主机生成新身份密钥）
  --force                     host import 目标已有 hub.db 时先备份旧库再覆盖
  --migrated-to TEXT          host handoff 记录新主机提示（终端 ID / 名称，仅诊断）
  --note TEXT                 host handoff 备注
  --stop                      host handoff 成功后同时请求旧 Hub 停止

退出码：0 成功；1 一般错误；2 主终端服务未运行；3 主终端服务已在运行；64 用法错误。
''';

/// `lgroup-hub` CLI 入口逻辑；返回进程退出码，便于单测直接调用。
Future<int> runHubCli(
  List<String> args, {
  required StringSink out,
  required StringSink err,
  Map<String, String>? environment,
}) async {
  final env = environment ?? Platform.environment;
  final parsed = _ParsedArgs.parse(args);
  if (parsed.error != null) {
    err.writeln('错误：${parsed.error}');
    err.writeln();
    err.write(_usage);
    return 64;
  }
  if (parsed.positional.isEmpty || parsed.help) {
    out.write(_usage);
    return parsed.positional.isEmpty && !parsed.help ? 64 : 0;
  }
  final command = parsed.positional.first;
  final dataDir =
      parsed.dataDir ??
      env['LGROUP_HUB_DATA_DIR'] ??
      HubPaths.defaultDataDirectory();
  if (command == 'version') {
    out.writeln('lgroup-hub $kHubCoreVersion');
    return 0;
  }
  if (command == 'help' || command == '--help' || command == '-h') {
    out.write(_usage);
    return 0;
  }
  final paths = HubPaths(dataDir);
  switch (command) {
    case 'serve':
      return _serve(paths, parsed, out, err);
    case 'status':
      return _status(paths, out, err);
    case 'backup':
      return _backup(paths, parsed, out, err);
    case 'host':
      return _host(paths, parsed, out, err, env);
    case 'pair':
      return _pair(paths, parsed, out, err);
    case 'invoke':
      return _invoke(paths, parsed, out, err);
    case 'shutdown':
      return _shutdown(paths, out, err);
    default:
      err.writeln('错误：未知命令 $command');
      err.writeln();
      err.write(_usage);
      return 64;
  }
}

Future<int> _serve(
  HubPaths paths,
  _ParsedArgs parsed,
  StringSink out,
  StringSink err,
) async {
  final relayRaw = parsed.relayUrl?.trim() ?? '';
  Uri? relayEndpoint;
  if (relayRaw.isNotEmpty) {
    final uri = Uri.tryParse(relayRaw);
    if (uri == null ||
        (uri.scheme != 'ws' && uri.scheme != 'wss') ||
        uri.host.isEmpty) {
      err.writeln('错误：--relay-url 必须是 ws:// 或 wss:// 地址');
      return 64;
    }
    relayEndpoint = uri;
  }
  final blobStageRaw = parsed.blobStageUrl?.trim() ?? '';
  Uri? blobStageEndpoint;
  if (blobStageRaw.isNotEmpty) {
    final uri = Uri.tryParse(blobStageRaw);
    if (uri == null ||
        (uri.scheme != 'http' && uri.scheme != 'https') ||
        uri.host.isEmpty) {
      err.writeln('错误：--blob-stage-url 必须是 http:// 或 https:// 地址');
      return 64;
    }
    blobStageEndpoint = uri;
  }
  final backupRaw = parsed.backupUrl?.trim() ?? '';
  Uri? backupEndpoint;
  if (backupRaw.isNotEmpty) {
    final uri = Uri.tryParse(backupRaw);
    if (uri == null ||
        (uri.scheme != 'http' && uri.scheme != 'https') ||
        uri.host.isEmpty) {
      err.writeln('错误：--backup-url 必须是 http:// 或 https:// 地址');
      return 64;
    }
    backupEndpoint = uri;
  }
  final pairingRaw = parsed.pairApiUrl?.trim() ?? '';
  Uri? pairingEndpoint;
  if (pairingRaw.isNotEmpty) {
    final uri = Uri.tryParse(pairingRaw);
    if (uri == null ||
        (uri.scheme != 'http' && uri.scheme != 'https') ||
        uri.host.isEmpty) {
      err.writeln('错误：--pair-api-url 必须是 http:// 或 https:// 地址');
      return 64;
    }
    pairingEndpoint = uri;
  }
  final backupIntervalSeconds = parsed.backupIntervalSeconds ?? 300;
  if (backupIntervalSeconds <= 0) {
    err.writeln('错误：--backup-interval 必须是正整数');
    return 64;
  }
  final backupKeyProtection = switch ((parsed.backupKeyProtection ?? 'file')
      .trim()) {
    'file' => HubBackupKeyProtection.file,
    'dpapi' => HubBackupKeyProtection.dpapi,
    'passphrase' => HubBackupKeyProtection.passphrase,
    _ => null,
  };
  if (backupKeyProtection == null) {
    err.writeln('错误：--backup-key-protection 只能是 file / dpapi / passphrase');
    return 64;
  }
  if (parsed.backupAttachments &&
      !(parsed.backupEnabled || backupEndpoint != null)) {
    err.writeln(
      '错误：--backup-attachments 需要同时开启 --backup-enabled 或配置 --backup-url',
    );
    return 64;
  }
  if (backupKeyProtection == HubBackupKeyProtection.passphrase &&
      (parsed.backupKeyPassphrase ?? '').isEmpty) {
    err.writeln(
      '错误：--backup-key-protection passphrase 需要 --backup-key-passphrase',
    );
    return 64;
  }
  final daemon = HubDaemon(
    paths: paths,
    enableLanDiscovery: true,
    enableLanInbound: true,
    lanInboundPort: parsed.lanInboundPort ?? kHubLanClientDefaultPort,
    enableRelay: relayEndpoint != null,
    relayEndpoint: relayEndpoint,
    relayHeaders: (parsed.relayToken?.trim() ?? '').isEmpty
        ? const <String, dynamic>{}
        : <String, dynamic>{
            'authorization': 'Bearer ${parsed.relayToken!.trim()}',
          },
    enableBlobStaging: blobStageEndpoint != null,
    blobStagingEndpoint: blobStageEndpoint,
    blobStagingHeaders: (parsed.blobStageToken?.trim() ?? '').isEmpty
        ? const <String, dynamic>{}
        : <String, dynamic>{
            'authorization': 'Bearer ${parsed.blobStageToken!.trim()}',
          },
    blobStagingThresholdBytes:
        parsed.blobStageThresholdBytes ?? kHubBlobStagingDefaultThresholdBytes,
    enableBackup: parsed.backupEnabled || backupEndpoint != null,
    enableBackupAttachments: parsed.backupAttachments,
    backupEndpoint: backupEndpoint,
    backupHeaders: (parsed.backupToken?.trim() ?? '').isEmpty
        ? const <String, dynamic>{}
        : <String, dynamic>{
            'authorization': 'Bearer ${parsed.backupToken!.trim()}',
          },
    backupInterval: Duration(seconds: backupIntervalSeconds),
    backupKeyProtection: backupKeyProtection,
    backupKeyPassphrase: parsed.backupKeyPassphrase,
    pairingEndpoint: pairingEndpoint,
    pairingHeaders: (parsed.pairApiToken?.trim() ?? '').isEmpty
        ? const <String, dynamic>{}
        : <String, dynamic>{
            'authorization': 'Bearer ${parsed.pairApiToken!.trim()}',
          },
    pairingHubName: parsed.hubName?.trim() ?? '',
  );
  final subscriptions = <StreamSubscription<ProcessSignal>>[];
  final HubControlEndpoint endpoint;
  try {
    endpoint = await daemon.start(
      primaryTerminalId: parsed.primaryTerminalId,
      verbose: parsed.verbose,
    );
  } on HubAlreadyRunningException catch (error) {
    err.writeln(error.message);
    return 3;
  } on Object catch (error) {
    err.writeln('启动主终端服务失败：$error');
    return 1;
  }
  out.writeln('LGroup Hub $kHubCoreVersion 已启动');
  out.writeln('  dataDir: ${paths.dataDirectory.path}');
  out.writeln(
    '  control: http://127.0.0.1:${endpoint.port} (pid ${endpoint.pid})',
  );
  void requestStop(ProcessSignal signal) {
    unawaited(daemon.stop());
  }

  try {
    subscriptions.add(ProcessSignal.sigint.watch().listen(requestStop));
  } on Object {
    // 某些宿主不支持信号流时忽略，由控制命令/系统管理服务停止。
  }
  if (!Platform.isWindows) {
    try {
      subscriptions.add(ProcessSignal.sigterm.watch().listen(requestStop));
    } on Object {
      // 同上。
    }
  }
  await daemon.done;
  for (final subscription in subscriptions) {
    await subscription.cancel();
  }
  out.writeln('LGroup Hub 已停止');
  return 0;
}

Future<int> _status(HubPaths paths, StringSink out, StringSink err) async {
  final client = HubControlClient(paths);
  try {
    final status = await client.status();
    out.writeln(const JsonEncoder.withIndent('  ').convert(status));
    return 0;
  } on HubNotRunningException catch (error) {
    err.writeln(error.message);
    return 2;
  } on HubControlException catch (error) {
    err.writeln('查询主终端服务失败：${error.message}');
    return 1;
  } finally {
    client.close();
  }
}

Future<int> _backup(
  HubPaths paths,
  _ParsedArgs parsed,
  StringSink out,
  StringSink err,
) async {
  if (parsed.positional.length < 2) {
    err.writeln(
      '错误：backup 需要 status / run / push / verify / restore / restore-attachments 子命令',
    );
    return 64;
  }
  final action = parsed.positional[1];
  final String command;
  final Map<String, dynamic> args;
  switch (action) {
    case 'status':
      command = 'hub.backup.status';
      args = const <String, dynamic>{};
    case 'run':
      command = 'hub.backup.run';
      args = const <String, dynamic>{};
    case 'push':
      command = 'hub.backup.push';
      args = const <String, dynamic>{};
    case 'verify':
      command = 'hub.backup.verify';
      args = <String, dynamic>{
        if ((parsed.backupSource ?? '').trim().isNotEmpty)
          'source': parsed.backupSource!.trim(),
        if ((parsed.backupExportPath ?? '').trim().isNotEmpty)
          'exportPath': parsed.backupExportPath!.trim(),
      };
    case 'restore':
      command = 'hub.backup.restore';
      args = <String, dynamic>{
        if ((parsed.backupSource ?? '').trim().isNotEmpty)
          'source': parsed.backupSource!.trim(),
        if ((parsed.backupHubId ?? '').trim().isNotEmpty)
          'hubId': parsed.backupHubId!.trim(),
        if ((parsed.backupRestoreToken ?? '').trim().isNotEmpty)
          'token': parsed.backupRestoreToken!.trim(),
        if ((parsed.backupTargetPath ?? '').trim().isNotEmpty)
          'targetPath': parsed.backupTargetPath!.trim(),
        if (parsed.backupDryRun) 'dryRun': true,
      };
    case 'restore-attachments':
      command = 'hub.backup.restore-attachments';
      args = <String, dynamic>{
        if ((parsed.backupSource ?? '').trim().isNotEmpty)
          'source': parsed.backupSource!.trim(),
        if ((parsed.backupHubId ?? '').trim().isNotEmpty)
          'hubId': parsed.backupHubId!.trim(),
        if ((parsed.backupRestoreToken ?? '').trim().isNotEmpty)
          'token': parsed.backupRestoreToken!.trim(),
        if (parsed.backupDryRun) 'dryRun': true,
      };
    default:
      err.writeln('错误：未知 backup 子命令 $action');
      err.writeln();
      err.write(_usage);
      return 64;
  }
  final client = HubControlClient(paths);
  try {
    final result = await client.invoke(
      command,
      args: args,
      principalId: parsed.principalId ?? 'cli',
    );
    out.writeln(const JsonEncoder.withIndent('  ').convert(result));
    return 0;
  } on HubNotRunningException catch (error) {
    err.writeln(error.message);
    return 2;
  } on HubControlException catch (error) {
    err.writeln('备份命令失败：${error.message}');
    return 1;
  } finally {
    client.close();
  }
}

Future<int> _host(
  HubPaths paths,
  _ParsedArgs parsed,
  StringSink out,
  StringSink err,
  Map<String, String> env,
) async {
  if (parsed.positional.length < 2) {
    err.writeln(
      '错误：host 需要 export / import / verify / handoff / handoff-cancel 子命令',
    );
    return 64;
  }
  final action = parsed.positional[1];
  final passphrase =
      (parsed.passphrase ?? env['LGROUP_HUB_MIGRATION_PASSPHRASE'] ?? '')
          .trim();
  final filePath = parsed.positional.length >= 3
      ? parsed.positional[2].trim()
      : '';
  Future<int> invokeControl(String command, Map<String, dynamic> args) async {
    final client = HubControlClient(paths);
    try {
      final result = await client.invoke(
        command,
        args: args,
        principalId: parsed.principalId ?? 'cli',
      );
      out.writeln(const JsonEncoder.withIndent('  ').convert(result));
      return 0;
    } on HubNotRunningException catch (error) {
      err.writeln(error.message);
      return 2;
    } on HubControlException catch (error) {
      err.writeln('Host 迁移命令失败：${error.message}');
      return 1;
    } finally {
      client.close();
    }
  }

  switch (action) {
    case 'export':
      if (filePath.isEmpty) {
        err.writeln('错误：host export 需要 <file> 参数');
        return 64;
      }
      if (passphrase.isEmpty) {
        err.writeln(
          '错误：host export 需要 --passphrase 或环境变量 LGROUP_HUB_MIGRATION_PASSPHRASE',
        );
        return 64;
      }
      return invokeControl('hub.host.export', <String, dynamic>{
        'filePath': filePath,
        'passphrase': passphrase,
        if (parsed.includeIdentity) 'includeIdentity': true,
      });
    case 'import':
      if (filePath.isEmpty) {
        err.writeln('错误：host import 需要 <file> 参数');
        return 64;
      }
      if (passphrase.isEmpty) {
        err.writeln(
          '错误：host import 需要 --passphrase 或环境变量 LGROUP_HUB_MIGRATION_PASSPHRASE',
        );
        return 64;
      }
      final client = HubControlClient(paths);
      var running = false;
      try {
        await client.health();
        running = true;
      } on HubNotRunningException {
        running = false;
      } on HubControlException {
        running = false;
      } finally {
        client.close();
      }
      if (running) {
        return invokeControl('hub.host.import', <String, dynamic>{
          'filePath': filePath,
          'passphrase': passphrase,
          'dataDir': paths.dataDirectory.path,
          if (parsed.force) 'force': true,
          if (parsed.reuseIdentity) 'reuseIdentity': true,
          if ((parsed.primaryTerminalId ?? '').trim().isNotEmpty)
            'primaryTerminalId': parsed.primaryTerminalId!.trim(),
        });
      }
      try {
        final result = await HubHostMigration.importPackage(
          filePath: filePath,
          passphrase: passphrase,
          targetPaths: paths,
          force: parsed.force,
          primaryTerminalId: (parsed.primaryTerminalId ?? '').trim().isEmpty
              ? null
              : parsed.primaryTerminalId!.trim(),
          reuseIdentity: parsed.reuseIdentity,
        );
        out.writeln(const JsonEncoder.withIndent('  ').convert(result));
        return 0;
      } on HubHostMigrationException catch (error) {
        err.writeln('导入失败（${error.code}）：${error.message}');
        return 1;
      } on Object catch (error) {
        err.writeln('导入失败：$error');
        return 1;
      }
    case 'verify':
      if (filePath.isEmpty) {
        err.writeln('错误：host verify 需要 <file> 参数');
        return 64;
      }
      try {
        final result = await HubHostMigration.verifyPackage(
          filePath: filePath,
          passphrase: passphrase.isEmpty ? null : passphrase,
        );
        out.writeln(const JsonEncoder.withIndent('  ').convert(result));
        return 0;
      } on HubHostMigrationException catch (error) {
        err.writeln('校验失败（${error.code}）：${error.message}');
        return 1;
      } on Object catch (error) {
        err.writeln('校验失败：$error');
        return 1;
      }
    case 'handoff':
      final args = <String, dynamic>{
        if ((parsed.migratedTo ?? '').trim().isNotEmpty)
          'migratedTo': parsed.migratedTo!.trim(),
        if ((parsed.note ?? '').trim().isNotEmpty) 'note': parsed.note!.trim(),
      };
      final code = await invokeControl('hub.host.handoff', args);
      if (code != 0 || !parsed.stopAfterHandoff) {
        return code;
      }
      return _shutdown(paths, out, err);
    case 'handoff-cancel':
      return invokeControl(
        'hub.host.handoff.cancel',
        const <String, dynamic>{},
      );
    default:
      err.writeln('错误：未知 host 子命令 $action');
      err.writeln();
      err.write(_usage);
      return 64;
  }
}

Future<int> _pair(
  HubPaths paths,
  _ParsedArgs parsed,
  StringSink out,
  StringSink err,
) async {
  if (parsed.positional.length < 2) {
    err.writeln('错误：pair 需要 code / status / cancel 子命令');
    return 64;
  }
  final action = parsed.positional[1];
  final code = (parsed.pairCode ?? '').trim().isNotEmpty
      ? parsed.pairCode!.trim()
      : (parsed.positional.length >= 3 ? parsed.positional[2].trim() : '');
  final String command;
  final Map<String, dynamic> args;
  switch (action) {
    case 'code':
      command = 'hub.pair.code';
      args = <String, dynamic>{
        if ((parsed.hubName ?? '').trim().isNotEmpty)
          'hubName': parsed.hubName!.trim(),
      };
    case 'status':
      command = 'hub.pair.status';
      args = <String, dynamic>{if (code.isNotEmpty) 'code': code};
    case 'cancel':
      command = 'hub.pair.cancel';
      args = const <String, dynamic>{};
    default:
      err.writeln('错误：未知 pair 子命令 $action');
      err.writeln();
      err.write(_usage);
      return 64;
  }
  final client = HubControlClient(paths);
  try {
    final result = await client.invoke(
      command,
      args: args,
      principalId: parsed.principalId ?? 'cli',
    );
    out.writeln(const JsonEncoder.withIndent('  ').convert(result));
    return 0;
  } on HubNotRunningException catch (error) {
    err.writeln(error.message);
    return 2;
  } on HubControlException catch (error) {
    err.writeln('配对码命令失败：${error.message}');
    return 1;
  } finally {
    client.close();
  }
}

Future<int> _invoke(
  HubPaths paths,
  _ParsedArgs parsed,
  StringSink out,
  StringSink err,
) async {
  if (parsed.positional.length < 2) {
    err.writeln('错误：invoke 需要 command 参数');
    return 64;
  }
  final command = parsed.positional[1];
  Map<String, dynamic> invokeArgs = const <String, dynamic>{};
  if (parsed.argsJson != null) {
    final Object? decoded;
    try {
      decoded = jsonDecode(parsed.argsJson!);
    } on FormatException {
      err.writeln('错误：--args 不是合法 JSON');
      return 64;
    }
    if (decoded is! Map) {
      err.writeln('错误：--args 必须是 JSON 对象');
      return 64;
    }
    invokeArgs = Map<String, dynamic>.from(decoded);
  }
  final client = HubControlClient(paths);
  try {
    final result = await client.invoke(
      command,
      args: invokeArgs,
      principalId: parsed.principalId ?? 'cli',
      reqId: parsed.reqId,
    );
    out.writeln(const JsonEncoder.withIndent('  ').convert(result));
    return 0;
  } on HubNotRunningException catch (error) {
    err.writeln(error.message);
    return 2;
  } on HubControlException catch (error) {
    err.writeln('调用主终端服务失败：${error.message}');
    return 1;
  } finally {
    client.close();
  }
}

Future<int> _shutdown(HubPaths paths, StringSink out, StringSink err) async {
  final client = HubControlClient(paths);
  try {
    await client.shutdown();
    out.writeln('已请求主终端服务停止');
    return 0;
  } on HubNotRunningException catch (error) {
    err.writeln(error.message);
    return 2;
  } on HubControlException catch (error) {
    err.writeln('停止主终端服务失败：${error.message}');
    return 1;
  } finally {
    client.close();
  }
}

class _ParsedArgs {
  _ParsedArgs({
    required this.positional,
    this.dataDir,
    this.primaryTerminalId,
    this.argsJson,
    this.principalId,
    this.reqId,
    this.verbose = false,
    this.help = false,
    this.relayUrl,
    this.relayToken,
    this.lanInboundPort,
    this.blobStageUrl,
    this.blobStageToken,
    this.blobStageThresholdBytes,
    this.backupEnabled = false,
    this.backupAttachments = false,
    this.backupUrl,
    this.backupToken,
    this.backupIntervalSeconds,
    this.backupKeyProtection,
    this.backupKeyPassphrase,
    this.backupSource,
    this.backupExportPath,
    this.backupHubId,
    this.backupRestoreToken,
    this.backupTargetPath,
    this.backupDryRun = false,
    this.pairApiUrl,
    this.pairApiToken,
    this.hubName,
    this.pairCode,
    this.passphrase,
    this.includeIdentity = false,
    this.reuseIdentity = false,
    this.force = false,
    this.migratedTo,
    this.note,
    this.stopAfterHandoff = false,
    this.error,
  });

  final List<String> positional;
  final String? dataDir;
  final String? primaryTerminalId;
  final String? argsJson;
  final String? principalId;
  final String? reqId;
  final bool verbose;
  final bool help;
  final String? relayUrl;
  final String? relayToken;
  final int? lanInboundPort;
  final String? blobStageUrl;
  final String? blobStageToken;
  final int? blobStageThresholdBytes;
  final bool backupEnabled;
  final bool backupAttachments;
  final String? backupUrl;
  final String? backupToken;
  final int? backupIntervalSeconds;
  final String? backupKeyProtection;
  final String? backupKeyPassphrase;
  final String? backupSource;
  final String? backupExportPath;
  final String? backupHubId;
  final String? backupRestoreToken;
  final String? backupTargetPath;
  final bool backupDryRun;
  final String? pairApiUrl;
  final String? pairApiToken;
  final String? hubName;
  final String? pairCode;
  final String? passphrase;
  final bool includeIdentity;
  final bool reuseIdentity;
  final bool force;
  final String? migratedTo;
  final String? note;
  final bool stopAfterHandoff;
  final String? error;

  static _ParsedArgs parse(List<String> args) {
    final positional = <String>[];
    String? dataDir;
    String? primaryTerminalId;
    String? argsJson;
    String? principalId;
    String? reqId;
    var verbose = false;
    var help = false;
    String? relayUrl;
    String? relayToken;
    int? lanInboundPort;
    String? blobStageUrl;
    String? blobStageToken;
    int? blobStageThresholdBytes;
    var backupEnabled = false;
    var backupAttachments = false;
    String? backupUrl;
    String? backupToken;
    int? backupIntervalSeconds;
    String? backupKeyProtection;
    String? backupKeyPassphrase;
    String? backupSource;
    String? backupExportPath;
    String? backupHubId;
    String? backupRestoreToken;
    String? backupTargetPath;
    var backupDryRun = false;
    String? pairApiUrl;
    String? pairApiToken;
    String? hubName;
    String? pairCode;
    String? passphrase;
    var includeIdentity = false;
    var reuseIdentity = false;
    var force = false;
    String? migratedTo;
    String? note;
    var stopAfterHandoff = false;
    String? error;
    String takeValue(int index, String option) {
      if (index + 1 >= args.length) {
        error ??= '$option 缺少参数值';
        return '';
      }
      return args[index + 1];
    }

    for (var i = 0; i < args.length; i++) {
      final arg = args[i];
      if (arg == '--help' || arg == '-h') {
        help = true;
        continue;
      }
      if (arg == '--verbose') {
        verbose = true;
        continue;
      }
      if (arg == '--backup-enabled') {
        backupEnabled = true;
        continue;
      }
      if (arg == '--backup-attachments') {
        backupAttachments = true;
        continue;
      }
      if (arg == '--dry-run') {
        backupDryRun = true;
        continue;
      }
      if (arg == '--include-identity') {
        includeIdentity = true;
        continue;
      }
      if (arg == '--reuse-identity') {
        reuseIdentity = true;
        continue;
      }
      if (arg == '--force') {
        force = true;
        continue;
      }
      if (arg == '--stop') {
        stopAfterHandoff = true;
        continue;
      }
      String? inlineValue(String option) {
        final prefix = '$option=';
        if (arg.startsWith(prefix)) {
          return arg.substring(prefix.length);
        }
        return null;
      }

      final dataDirInline = inlineValue('--data-dir');
      if (arg == '--data-dir' || dataDirInline != null) {
        dataDir = dataDirInline ?? takeValue(i, '--data-dir');
        if (dataDirInline == null) {
          i++;
        }
        continue;
      }
      final primaryInline = inlineValue('--primary-terminal-id');
      if (arg == '--primary-terminal-id' || primaryInline != null) {
        primaryTerminalId =
            primaryInline ?? takeValue(i, '--primary-terminal-id');
        if (primaryInline == null) {
          i++;
        }
        continue;
      }
      final argsInline = inlineValue('--args');
      if (arg == '--args' || argsInline != null) {
        argsJson = argsInline ?? takeValue(i, '--args');
        if (argsInline == null) {
          i++;
        }
        continue;
      }
      final principalInline = inlineValue('--principal');
      if (arg == '--principal' || principalInline != null) {
        principalId = principalInline ?? takeValue(i, '--principal');
        if (principalInline == null) {
          i++;
        }
        continue;
      }
      final reqIdInline = inlineValue('--req-id');
      if (arg == '--req-id' || reqIdInline != null) {
        reqId = reqIdInline ?? takeValue(i, '--req-id');
        if (reqIdInline == null) {
          i++;
        }
        continue;
      }
      final relayUrlInline = inlineValue('--relay-url');
      if (arg == '--relay-url' || relayUrlInline != null) {
        relayUrl = relayUrlInline ?? takeValue(i, '--relay-url');
        if (relayUrlInline == null) {
          i++;
        }
        continue;
      }
      final relayTokenInline = inlineValue('--relay-token');
      if (arg == '--relay-token' || relayTokenInline != null) {
        relayToken = relayTokenInline ?? takeValue(i, '--relay-token');
        if (relayTokenInline == null) {
          i++;
        }
        continue;
      }
      final inboundInline = inlineValue('--lan-inbound-port');
      if (arg == '--lan-inbound-port' || inboundInline != null) {
        final raw = inboundInline ?? takeValue(i, '--lan-inbound-port');
        if (inboundInline == null) {
          i++;
        }
        final port = int.tryParse(raw.trim());
        if (port == null || port < 0 || port > 65535) {
          error ??= '--lan-inbound-port 不是合法端口：$raw';
        } else {
          lanInboundPort = port;
        }
        continue;
      }
      final blobStageUrlInline = inlineValue('--blob-stage-url');
      if (arg == '--blob-stage-url' || blobStageUrlInline != null) {
        blobStageUrl = blobStageUrlInline ?? takeValue(i, '--blob-stage-url');
        if (blobStageUrlInline == null) {
          i++;
        }
        continue;
      }
      final blobStageTokenInline = inlineValue('--blob-stage-token');
      if (arg == '--blob-stage-token' || blobStageTokenInline != null) {
        blobStageToken =
            blobStageTokenInline ?? takeValue(i, '--blob-stage-token');
        if (blobStageTokenInline == null) {
          i++;
        }
        continue;
      }
      final blobStageThresholdInline = inlineValue('--blob-stage-threshold');
      if (arg == '--blob-stage-threshold' || blobStageThresholdInline != null) {
        final raw =
            blobStageThresholdInline ?? takeValue(i, '--blob-stage-threshold');
        if (blobStageThresholdInline == null) {
          i++;
        }
        final threshold = int.tryParse(raw.trim());
        if (threshold == null || threshold <= 0) {
          error ??= '--blob-stage-threshold 不是合法正整数：$raw';
        } else {
          blobStageThresholdBytes = threshold;
        }
        continue;
      }
      final backupUrlInline = inlineValue('--backup-url');
      if (arg == '--backup-url' || backupUrlInline != null) {
        backupUrl = backupUrlInline ?? takeValue(i, '--backup-url');
        if (backupUrlInline == null) {
          i++;
        }
        continue;
      }
      final backupTokenInline = inlineValue('--backup-token');
      if (arg == '--backup-token' || backupTokenInline != null) {
        backupToken = backupTokenInline ?? takeValue(i, '--backup-token');
        if (backupTokenInline == null) {
          i++;
        }
        continue;
      }
      final backupIntervalInline = inlineValue('--backup-interval');
      if (arg == '--backup-interval' || backupIntervalInline != null) {
        final raw = backupIntervalInline ?? takeValue(i, '--backup-interval');
        if (backupIntervalInline == null) {
          i++;
        }
        final seconds = int.tryParse(raw.trim());
        if (seconds == null || seconds <= 0) {
          error ??= '--backup-interval 不是合法正整数：$raw';
        } else {
          backupIntervalSeconds = seconds;
        }
        continue;
      }
      final sourceInline = inlineValue('--source');
      if (arg == '--source' || sourceInline != null) {
        backupSource = sourceInline ?? takeValue(i, '--source');
        if (sourceInline == null) {
          i++;
        }
        continue;
      }
      final exportInline = inlineValue('--export');
      if (arg == '--export' || exportInline != null) {
        backupExportPath = exportInline ?? takeValue(i, '--export');
        if (exportInline == null) {
          i++;
        }
        continue;
      }
      final keyProtectionInline = inlineValue('--backup-key-protection');
      if (arg == '--backup-key-protection' || keyProtectionInline != null) {
        backupKeyProtection =
            keyProtectionInline ?? takeValue(i, '--backup-key-protection');
        if (keyProtectionInline == null) {
          i++;
        }
        continue;
      }
      final keyPassphraseInline = inlineValue('--backup-key-passphrase');
      if (arg == '--backup-key-passphrase' || keyPassphraseInline != null) {
        backupKeyPassphrase =
            keyPassphraseInline ?? takeValue(i, '--backup-key-passphrase');
        if (keyPassphraseInline == null) {
          i++;
        }
        continue;
      }
      final hubIdInline = inlineValue('--hub-id');
      if (arg == '--hub-id' || hubIdInline != null) {
        backupHubId = hubIdInline ?? takeValue(i, '--hub-id');
        if (hubIdInline == null) {
          i++;
        }
        continue;
      }
      final tokenInline = inlineValue('--token');
      if (arg == '--token' || tokenInline != null) {
        backupRestoreToken = tokenInline ?? takeValue(i, '--token');
        if (tokenInline == null) {
          i++;
        }
        continue;
      }
      final targetInline = inlineValue('--target');
      if (arg == '--target' || targetInline != null) {
        backupTargetPath = targetInline ?? takeValue(i, '--target');
        if (targetInline == null) {
          i++;
        }
        continue;
      }
      final pairApiUrlInline = inlineValue('--pair-api-url');
      if (arg == '--pair-api-url' || pairApiUrlInline != null) {
        pairApiUrl = pairApiUrlInline ?? takeValue(i, '--pair-api-url');
        if (pairApiUrlInline == null) {
          i++;
        }
        continue;
      }
      final pairApiTokenInline = inlineValue('--pair-api-token');
      if (arg == '--pair-api-token' || pairApiTokenInline != null) {
        pairApiToken = pairApiTokenInline ?? takeValue(i, '--pair-api-token');
        if (pairApiTokenInline == null) {
          i++;
        }
        continue;
      }
      final hubNameInline = inlineValue('--hub-name');
      if (arg == '--hub-name' || hubNameInline != null) {
        hubName = hubNameInline ?? takeValue(i, '--hub-name');
        if (hubNameInline == null) {
          i++;
        }
        continue;
      }
      final codeInline = inlineValue('--code');
      if (arg == '--code' || codeInline != null) {
        pairCode = codeInline ?? takeValue(i, '--code');
        if (codeInline == null) {
          i++;
        }
        continue;
      }
      final passphraseInline = inlineValue('--passphrase');
      if (arg == '--passphrase' || passphraseInline != null) {
        passphrase = passphraseInline ?? takeValue(i, '--passphrase');
        if (passphraseInline == null) {
          i++;
        }
        continue;
      }
      final migratedToInline = inlineValue('--migrated-to');
      if (arg == '--migrated-to' || migratedToInline != null) {
        migratedTo = migratedToInline ?? takeValue(i, '--migrated-to');
        if (migratedToInline == null) {
          i++;
        }
        continue;
      }
      final noteInline = inlineValue('--note');
      if (arg == '--note' || noteInline != null) {
        note = noteInline ?? takeValue(i, '--note');
        if (noteInline == null) {
          i++;
        }
        continue;
      }
      if (arg.startsWith('-')) {
        error ??= '未知选项 $arg';
        continue;
      }
      positional.add(arg);
    }
    return _ParsedArgs(
      positional: positional,
      dataDir: dataDir,
      primaryTerminalId: primaryTerminalId,
      argsJson: argsJson,
      principalId: principalId,
      reqId: reqId,
      verbose: verbose,
      help: help,
      relayUrl: relayUrl,
      relayToken: relayToken,
      lanInboundPort: lanInboundPort,
      blobStageUrl: blobStageUrl,
      blobStageToken: blobStageToken,
      blobStageThresholdBytes: blobStageThresholdBytes,
      backupEnabled: backupEnabled,
      backupAttachments: backupAttachments,
      backupUrl: backupUrl,
      backupToken: backupToken,
      backupIntervalSeconds: backupIntervalSeconds,
      backupKeyProtection: backupKeyProtection,
      backupKeyPassphrase: backupKeyPassphrase,
      backupSource: backupSource,
      backupExportPath: backupExportPath,
      backupHubId: backupHubId,
      backupRestoreToken: backupRestoreToken,
      backupTargetPath: backupTargetPath,
      backupDryRun: backupDryRun,
      pairApiUrl: pairApiUrl,
      pairApiToken: pairApiToken,
      hubName: hubName,
      pairCode: pairCode,
      passphrase: passphrase,
      includeIdentity: includeIdentity,
      reuseIdentity: reuseIdentity,
      force: force,
      migratedTo: migratedTo,
      note: note,
      stopAfterHandoff: stopAfterHandoff,
      error: error,
    );
  }
}
