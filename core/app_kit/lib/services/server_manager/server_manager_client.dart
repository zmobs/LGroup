import 'dart:convert';
import 'dart:io';

import 'server_manager_config.dart';

/// 可注入的进程执行器，测试用它替身，不真的走 SSH。
typedef ServerManagerProcessRunner = Future<ProcessResult> Function(
  String executable,
  List<String> arguments,
);

/// server-manager 返回的业务错误。
class ServerManagerException implements Exception {
  const ServerManagerException(this.code, this.message);

  final String code;
  final String message;

  @override
  String toString() => message;
}

/// 通过 SSH 调用远端 server-manager CLI。
///
/// 只拼装固定 CLI 参数，不接受任意命令字符串；参数由宿主 action 先做白名单
/// 校验。SSH 使用 BatchMode + StrictHostKeyChecking，避免交互式密码与
/// 未知主机自动接受。
class ServerManagerClient {
  ServerManagerClient({
    required this.config,
    ServerManagerProcessRunner? runner,
  }) : _runner = runner ?? _defaultRunner;

  final ServerManagerConfig config;
  final ServerManagerProcessRunner _runner;

  static Future<ProcessResult> _defaultRunner(
    String executable,
    List<String> arguments,
  ) {
    return Process.run(executable, arguments);
  }

  /// 执行一条 server-manager 命令，返回解析后的 JSON。
  Future<Map<String, dynamic>> run(
    List<String> args, {
    Duration? timeout,
  }) async {
    if (!config.isConfigured) {
      throw const ServerManagerException(
        'not_configured',
        '还没有配置 server-manager 连接',
      );
    }
    final remote = <String>[
      config.remoteBinary,
      ...args,
    ].map(_shellQuote).join(' ');
    final sshArgs = <String>[
      '-p',
      '${config.port}',
      if (config.identityFile.trim().isNotEmpty) ...<String>[
        '-i',
        config.identityFile.trim(),
      ],
      '-o',
      'BatchMode=yes',
      '-o',
      'StrictHostKeyChecking=yes',
      '-o',
      'ConnectTimeout=10',
      '-o',
      'LogLevel=ERROR',
      if (config.knownHostsFile.trim().isNotEmpty) ...<String>[
        '-o',
        'UserKnownHostsFile=${config.knownHostsFile.trim()}',
      ],
      '${config.user}@${config.host}',
      remote,
    ];
    final future = _runner('ssh', sshArgs);
    final result = timeout == null
        ? await future
        : await future.timeout(timeout);
    final stdoutText = result.stdout.toString().trim();
    final stderrText = result.stderr.toString().trim();
    Map<String, dynamic>? decoded;
    if (stdoutText.isNotEmpty) {
      try {
        final raw = jsonDecode(stdoutText);
        if (raw is Map) {
          decoded = <String, dynamic>{
            for (final entry in raw.entries) '${entry.key}': entry.value,
          };
        }
      } catch (_) {
        // 非 JSON 输出按错误处理。
      }
    }
    if (result.exitCode != 0) {
      final message = '${decoded?['message'] ?? ''}'.trim().isNotEmpty
          ? '${decoded!['message']}'
          : (stderrText.isEmpty ? 'ssh 退出码 ${result.exitCode}' : stderrText);
      throw ServerManagerException(
        '${decoded?['code'] ?? 'ssh_failed'}',
        message,
      );
    }
    if (decoded == null) {
      throw ServerManagerException(
        'invalid_output',
        stderrText.isEmpty ? 'server-manager 没有返回 JSON' : stderrText,
      );
    }
    if (decoded['ok'] == false) {
      throw ServerManagerException(
        '${decoded['code'] ?? 'failed'}',
        '${decoded['message'] ?? 'server-manager 执行失败'}',
      );
    }
    return decoded;
  }

  Future<Map<String, dynamic>> version() => run(<String>['version', '--json']);

  Future<Map<String, dynamic>> env() => run(<String>['env', '--json']);

  Future<Map<String, dynamic>> listApps() =>
      run(<String>['apps', 'list', '--json']);

  Future<Map<String, dynamic>> show(String id) =>
      run(<String>['apps', 'show', _requireId(id), '--json']);

  Future<Map<String, dynamic>> deploy(
    String id, {
    String version = '',
    String manifest = '',
  }) {
    final args = <String>['apps', 'deploy', _requireId(id)];
    if (version.trim().isNotEmpty) {
      args.addAll(<String>['--version', _requireVersion(version)]);
    }
    if (manifest.trim().isNotEmpty) {
      args.addAll(<String>['--manifest', manifest.trim()]);
    }
    args.add('--json');
    return run(args);
  }

  Future<Map<String, dynamic>> start(String id) => _lifecycle('start', id);

  Future<Map<String, dynamic>> stop(String id) => _lifecycle('stop', id);

  Future<Map<String, dynamic>> restart(String id) => _lifecycle('restart', id);

  Future<Map<String, dynamic>> rollback(String id) =>
      _lifecycle('rollback', id);

  Future<Map<String, dynamic>> logs(String id, {int lines = 200}) {
    final safeLines = lines.clamp(1, 2000);
    return run(<String>[
      'apps',
      'logs',
      _requireId(id),
      '--lines',
      '$safeLines',
      '--json',
    ]);
  }

  Future<Map<String, dynamic>> health(String id) =>
      run(<String>['apps', 'health', _requireId(id), '--json']);

  Future<Map<String, dynamic>> _lifecycle(String action, String id) =>
      run(<String>['apps', action, _requireId(id), '--json']);

  static final RegExp _idPattern = RegExp(r'^[a-z][a-z0-9_-]{1,40}$');
  static final RegExp _versionPattern = RegExp(
    r'^[0-9]+\.[0-9]+\.[0-9]+([.+-][0-9A-Za-z.-]+)?$',
  );

  static String _requireId(String id) {
    final value = id.trim();
    if (!_idPattern.hasMatch(value)) {
      throw ServerManagerException('invalid_argument', '部署 id 非法：$value');
    }
    return value;
  }

  static String _requireVersion(String version) {
    final value = version.trim();
    if (!_versionPattern.hasMatch(value)) {
      throw ServerManagerException('invalid_argument', '版本号非法：$value');
    }
    return value;
  }

  static String _shellQuote(String value) {
    if (value.isEmpty) {
      return "''";
    }
    return "'${value.replaceAll("'", "'\"'\"'")}'";
  }
}
