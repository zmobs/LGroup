import 'dart:convert';
import 'dart:io';

import 'client.dart';
import 'protocol.dart';

const int vaultExitOk = 0;
const int vaultExitUnexpected = 1;
const int vaultExitUsage = 2;
const int vaultExitAuth = 3;
const int vaultExitUnavailable = 4;
const int vaultExitNotFound = 5;
const int vaultExitNetwork = 6;

const String _usage = '''
vault — 只读查询保险箱里已开放给本机 CLI 的自定义选项

用法：
  vault status [--json]
  vault list [--json]
  vault get <shareId> [--json]
  vault help

通用参数：
  --data-dir DIR         数据目录（默认按平台解析）
  --endpoint-file FILE   覆盖 cli_endpoint.json 路径
  --keypass-file FILE    从文件读取 keypass（推荐）
  --keypass-stdin        从标准输入读取 keypass
  --json                 输出 {"ok":...,"data":...} / {"ok":false,"error":...}

keypass 来源优先级：
  --keypass-file > 环境变量 DOBUILDER_VAULT_KEYPASS > --keypass-stdin

说明：
  - 每个 keypass 只绑定签发时选中的字段，用 shareId 读取；密码字段永不返回。
  - shareId 与本地 keypass 文件组合后等同读取权限，按密钥对待：
    不要发到聊天或群；keypass 明文只用 --keypass-file 留在本地。
  - 读取到的值一旦进入模型上下文就无法撤回，只开放短时、低敏、可轮换的字段。
  - 应用必须处于解锁状态；锁箱后立即不可用。
''';

/// `vault` CLI 入口；测试可注入输出、环境与 keypass。
Future<int> runVaultCli(
  List<String> argv, {
  StringSink? out,
  StringSink? err,
  Map<String, String>? environment,
  String? keypassOverride,
  File? endpointFileOverride,
  Future<String> Function()? stdinReader,
}) async {
  final stdoutSink = out ?? stdout;
  final stderrSink = err ?? stderr;
  final env = environment ?? Platform.environment;

  String? dataDir;
  String? endpointFilePath;
  String? keypassFilePath;
  var json = false;
  var keypassStdin = false;
  String? parseError;
  final positional = <String>[];

  try {
    for (var index = 0; index < argv.length; index++) {
      final arg = argv[index];
      switch (arg) {
        case '--json':
          json = true;
        case '--help' || '-h':
          stdoutSink.writeln(_usage);
          return vaultExitOk;
        case '--data-dir':
          dataDir = _nextValue(argv, index, '--data-dir');
          index++;
        case '--endpoint-file':
          endpointFilePath = _nextValue(argv, index, '--endpoint-file');
          index++;
        case '--keypass-file':
          keypassFilePath = _nextValue(argv, index, '--keypass-file');
          index++;
        case '--keypass-stdin':
          keypassStdin = true;
        default:
          if (arg.startsWith('-')) {
            parseError ??= '未知参数：$arg';
            continue;
          }
          positional.add(arg);
      }
    }
  } on VaultAccessException catch (error) {
    _writeError(stderrSink, json, error.code, error.message);
    return vaultExitUsage;
  }

  if (parseError != null) {
    _writeError(stderrSink, json, 'usage', parseError);
    return vaultExitUsage;
  }

  if (positional.isEmpty) {
    stdoutSink.writeln(_usage);
    return vaultExitOk;
  }
  final command = positional.first;
  if (command == 'help') {
    stdoutSink.writeln(_usage);
    return vaultExitOk;
  }

  try {
    final keypass = await _resolveKeypass(
      keypassFilePath: keypassFilePath,
      keypassStdin: keypassStdin,
      keypassOverride: keypassOverride,
      environment: env,
      stdinReader: stdinReader,
    );
    final dataDirectory = dataDir == null || dataDir.trim().isEmpty
        ? defaultVaultDataDirectory(environment: env)
        : Directory(dataDir);
    final endpointFile =
        endpointFileOverride ??
        (endpointFilePath == null || endpointFilePath.trim().isEmpty
            ? vaultCliEndpointFileForDataDirectory(dataDirectory)
            : File(endpointFilePath));
    final client = VaultAccessClient(
      endpointFile: endpointFile,
      keypass: keypass,
    );

    switch (command) {
      case 'status':
        if (positional.length > 1) {
          throw const VaultAccessException('usage', 'status 不接受额外参数');
        }
        final status = await client.status();
        if (json) {
          _writeJson(stdoutSink, <String, Object?>{
            'ok': true,
            'data': status.toJson(),
          });
        } else {
          stdoutSink.writeln('服务：运行中');
          stdoutSink.writeln('keypass：${status.keypassLabel}');
          stdoutSink.writeln(
            '过期：${status.expiresAt?.toIso8601String() ?? '长期'}',
          );
          stdoutSink.writeln('secret 权限：${status.allowSecret ? '有' : '无'}');
          if (status.allowSecret) {
            stdoutSink.writeln('剩余 secret 读取：${status.secretReadsRemaining}');
          }
        }
        return vaultExitOk;
      case 'list':
        if (positional.length > 1) {
          throw const VaultAccessException('usage', 'list 不接受额外参数');
        }
        final shares = await client.list();
        if (json) {
          _writeJson(stdoutSink, <String, Object?>{
            'ok': true,
            'data': <String, Object?>{
              'shares': <Object?>[for (final share in shares) share.toJson()],
            },
          });
        } else if (shares.isEmpty) {
          stdoutSink.writeln('没有已开放给本机 CLI 的选项');
        } else {
          for (final share in shares) {
            stdoutSink.writeln(
              '${share.shareId}  ${share.label}'
              '${share.secret ? '（密钥项）' : ''}',
            );
          }
        }
        return vaultExitOk;
      case 'get':
        if (positional.length != 2) {
          throw const VaultAccessException('usage', '用法：vault get <shareId>');
        }
        final shareId = positional[1].trim();
        if (!isVaultShareIdFormat(shareId)) {
          throw const VaultAccessException('usage', 'shareId 格式不正确');
        }
        final result = await client.read(shareId: shareId);
        if (json) {
          _writeJson(stdoutSink, <String, Object?>{
            'ok': true,
            'data': result.toJson(),
          });
        } else {
          stdoutSink.writeln(result.value);
        }
        return vaultExitOk;
      default:
        throw VaultAccessException('usage', '未知命令：$command');
    }
  } on VaultAccessException catch (error) {
    _writeError(stderrSink, json, error.code, error.message);
    return _exitCodeFor(error.code);
  } on Object catch (error) {
    _writeError(stderrSink, json, 'unexpected', '执行失败：$error');
    return vaultExitUnexpected;
  }
}

Future<String> _resolveKeypass({
  required String? keypassFilePath,
  required bool keypassStdin,
  required String? keypassOverride,
  required Map<String, String> environment,
  required Future<String> Function()? stdinReader,
}) async {
  if (keypassOverride != null && keypassOverride.trim().isNotEmpty) {
    final value = keypassOverride.trim();
    if (!isVaultKeypassFormat(value)) {
      throw const VaultAccessException('keypass_invalid', 'keypass 格式不正确');
    }
    return value;
  }
  if (keypassFilePath != null && keypassFilePath.trim().isNotEmpty) {
    return await readVaultKeypassFile(File(keypassFilePath));
  }
  final fromEnvironment = environment['DOBUILDER_VAULT_KEYPASS']?.trim() ?? '';
  if (fromEnvironment.isNotEmpty) {
    if (!isVaultKeypassFormat(fromEnvironment)) {
      throw const VaultAccessException(
        'keypass_invalid',
        '环境变量 DOBUILDER_VAULT_KEYPASS 不是有效的 keypass',
      );
    }
    return fromEnvironment;
  }
  if (keypassStdin) {
    final reader = stdinReader ?? () => stdin.transform(utf8.decoder).join();
    final value = (await reader()).trim();
    if (!isVaultKeypassFormat(value)) {
      throw const VaultAccessException(
        'keypass_invalid',
        '标准输入的 keypass 格式不正确',
      );
    }
    return value;
  }
  throw const VaultAccessException(
    'keypass_missing',
    '缺少 keypass：请用 --keypass-file、DOBUILDER_VAULT_KEYPASS 或 --keypass-stdin 提供',
  );
}

String _nextValue(List<String> argv, int index, String name) {
  if (index + 1 >= argv.length) {
    throw VaultAccessException('usage', '$name 缺少参数值');
  }
  return argv[index + 1];
}

void _writeJson(StringSink sink, Map<String, Object?> payload) {
  sink.writeln(jsonEncode(payload));
}

void _writeError(StringSink sink, bool json, String code, String message) {
  if (json) {
    _writeJson(sink, <String, Object?>{
      'ok': false,
      'error': <String, Object?>{'code': code, 'message': message},
    });
  } else {
    sink.writeln('错误：$message');
  }
}

int _exitCodeFor(String code) {
  return switch (code) {
    'keypass_missing' ||
    'keypass_invalid' ||
    'keypass_expired' ||
    'keypass_revoked' ||
    'keypass_file_missing' ||
    'keypass_file_invalid' ||
    'secret_scope_required' ||
    'secret_limit_reached' => vaultExitAuth,
    'vault_locked' || 'app_unavailable' => vaultExitUnavailable,
    'not_found' => vaultExitNotFound,
    'protocol_mismatch' || 'network' || 'bad_response' => vaultExitNetwork,
    'bad_request' || 'usage' => vaultExitUsage,
    _ => vaultExitUnexpected,
  };
}
