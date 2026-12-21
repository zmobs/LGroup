import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

import '../../core/app_logger.dart';
import '../../core/secret_protector.dart';
import '../../data/app_config.dart';
import '../../models/chat_models.dart';
import '../chat/pairing_service.dart';

/// 服务器运维失败。[message] 面向用户，不含任何凭据值。
class CloudServerOpsException implements Exception {
  const CloudServerOpsException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// 设置页里「服务器部署与运维」的持久化配置。
class CloudServerOpsSettings {
  const CloudServerOpsSettings({
    required this.serverDir,
    required this.adminToken,
    required this.apiToken,
  });

  /// 服务器源码目录（包含 `package.json` 与 `wrangler.toml`）。
  final String serverDir;

  /// Worker 管理员口令，认领主终端时使用；落盘前加密。
  final String adminToken;

  /// Cloudflare API Token，部署时注入 `CLOUDFLARE_API_TOKEN`；落盘前加密。
  final String apiToken;

  CloudServerOpsSettings copyWith({
    String? serverDir,
    String? adminToken,
    String? apiToken,
  }) {
    return CloudServerOpsSettings(
      serverDir: serverDir ?? this.serverDir,
      adminToken: adminToken ?? this.adminToken,
      apiToken: apiToken ?? this.apiToken,
    );
  }
}

/// 服务器当前状态快照。
class CloudServerStatus {
  const CloudServerStatus({
    required this.reachable,
    required this.remoteCommit,
    required this.ownerTerminalId,
    this.error = '',
  });

  final bool reachable;
  final String remoteCommit;
  final String ownerTerminalId;
  final String error;

  static const CloudServerStatus unknown = CloudServerStatus(
    reachable: false,
    remoteCommit: '',
    ownerTerminalId: '',
    error: '尚未检查',
  );
}

/// 自动核对主终端的结果。
enum OwnerBootstrapStage {
  /// 本机已经是服务器主终端。
  alreadyOwner,

  /// 服务器尚未认领，本次已自动认领成功。
  claimed,

  /// 服务器已经认领给另一台终端，不抢占。
  ownerIsOther,

  /// 未认领，但本机没有保存管理员口令。
  needsAdminToken,

  /// 旧部署没有 `/api/owner` 接口。
  unsupported,

  /// 网络不可达，保持原状等下次启动。
  unreachable,

  /// 服务器可达，但查询或认领失败。
  failed,
}

class OwnerBootstrapResult {
  const OwnerBootstrapResult({
    required this.stage,
    this.ownerTerminalId,
    this.message = '',
  });

  final OwnerBootstrapStage stage;
  final String? ownerTerminalId;
  final String message;

  /// 本机当前是否具备主终端管理权。
  bool get isOwner =>
      stage == OwnerBootstrapStage.alreadyOwner ||
      stage == OwnerBootstrapStage.claimed;
}

/// 一次本机命令（迁移 / 部署）的执行句柄。
class CloudServerJob {
  CloudServerJob(this.label, this._process, this._done, this._output);

  final String label;
  final Process _process;
  final Future<int> _done;
  final StreamController<String> _output;

  Stream<String> get output => _output.stream;

  /// 退出码；启动失败或取消时为 -1。
  Future<int> get done => _done;

  Future<void> cancel() async {
    if (_output.isClosed) {
      return;
    }
    try {
      if (Platform.isWindows) {
        await Process.run('taskkill.exe', [
          '/PID',
          '${_process.pid}',
          '/T',
          '/F',
        ]);
      } else {
        _process.kill(ProcessSignal.sigterm);
      }
    } catch (_) {
      // 进程可能已经退出，忽略。
    }
  }
}

/// 主终端的服务器控制面：读状态、认领 owner、跑迁移与部署。
///
/// 只负责「控制面」：命令在本机 `server/` 目录执行，服务器仍跑在 Cloudflare。
/// 凭据（管理员口令 / API Token）经 [SecretProtector] 加密后存进 `config.json`
/// 的 `plugins.cloud_server_ops`，不写日志、不进命令行参数。
class CloudServerOpsService {
  CloudServerOpsService({http.Client? client, this.defaultServerDir})
    : _client = client ?? http.Client();

  static const String _tag = 'CloudServerOps';
  static const String _pluginId = 'cloud_server_ops';

  final http.Client _client;
  final String? defaultServerDir;
  final Duration timeout = const Duration(seconds: 15);

  /// 默认源码目录：优先用调用方注入的路径，否则在常见位置找含 package.json 的 server。
  String resolveDefaultServerDir() {
    if (defaultServerDir != null && defaultServerDir!.trim().isNotEmpty) {
      return defaultServerDir!.trim();
    }
    final candidates = <String>[
      p.join(Directory.current.path, 'server'),
      p.join(Directory.current.path, '..', 'server'),
    ];
    for (final candidate in candidates) {
      if (File(p.join(candidate, 'package.json')).existsSync()) {
        return candidate;
      }
    }
    return candidates.first;
  }

  Future<CloudServerOpsSettings> loadSettings() async {
    final raw = await AppConfig.instance.readPluginConfig(_pluginId);
    return CloudServerOpsSettings(
      serverDir:
          raw['serverDir'] is String &&
              (raw['serverDir'] as String).trim().isNotEmpty
          ? (raw['serverDir'] as String).trim()
          : resolveDefaultServerDir(),
      adminToken: _reveal(raw['adminToken']),
      apiToken: _reveal(raw['apiToken']),
    );
  }

  Future<void> saveSettings(CloudServerOpsSettings settings) {
    return AppConfig.instance.writePluginConfig(_pluginId, <String, dynamic>{
      'serverDir': settings.serverDir.trim(),
      'adminToken': _conceal(settings.adminToken.trim()),
      'apiToken': _conceal(settings.apiToken.trim()),
    });
  }

  /// 读服务器状态：可达性、线上部署版本、owner 终端。
  Future<CloudServerStatus> readStatus(String serverUrl) async {
    final base = normalizeChatServerUrl(serverUrl);
    if (base.isEmpty) {
      return const CloudServerStatus(
        reachable: false,
        remoteCommit: '',
        ownerTerminalId: '',
        error: '服务器地址无效',
      );
    }
    var reachable = false;
    var remoteCommit = '';
    var owner = '';
    var error = '';
    try {
      final health = await _client
          .get(Uri.parse('$base/health'))
          .timeout(timeout);
      reachable = health.statusCode >= 200 && health.statusCode < 300;
    } catch (err) {
      error = '无法连接服务器：$err';
    }
    if (reachable) {
      try {
        final version = await _client
            .get(Uri.parse('$base/api/version'))
            .timeout(timeout);
        if (version.statusCode >= 200 && version.statusCode < 300) {
          final decoded = _decode(version.bodyBytes);
          final commit = decoded?['commit'];
          if (commit is String) {
            remoteCommit = commit.trim();
          }
        }
      } catch (_) {
        // 版本接口失败不影响可达性判断。
      }
      try {
        final ownerResponse = await _client
            .get(Uri.parse('$base/api/owner'))
            .timeout(timeout);
        if (ownerResponse.statusCode >= 200 && ownerResponse.statusCode < 300) {
          final decoded = _decode(ownerResponse.bodyBytes);
          final id = decoded?['ownerTerminalId'];
          if (id is String) {
            owner = id.trim();
          }
        }
      } catch (_) {
        // owner 接口在旧部署上可能不存在，按未认领处理。
      }
    }
    return CloudServerStatus(
      reachable: reachable,
      remoteCommit: remoteCommit,
      ownerTerminalId: owner,
      error: error,
    );
  }

  /// 认领本机为服务器主终端。
  Future<void> claimOwner({
    required String serverUrl,
    required ChatCredentials credentials,
    required String adminToken,
  }) {
    if (adminToken.trim().isEmpty) {
      throw const CloudServerOpsException('请先填写管理员口令（ADMIN_TOKEN）');
    }
    return PairingService(client: _client).claimOwner(
      serverUrl: serverUrl,
      credentials: credentials,
      adminToken: adminToken,
    );
  }

  /// 自动核对并认领主终端。
  ///
  /// 管理员口令只在「服务器明确未认领」时使用一次；已认领给本机直接返回，
  /// 已认领给别的终端绝不抢占，读不到或旧部署保持原状。调用方不需要再区分
  /// 这些情况，按返回的 [OwnerBootstrapStage] 决定是否提示即可。
  Future<OwnerBootstrapResult> ensureOwner({
    required String serverUrl,
    required ChatCredentials credentials,
    String adminToken = '',
  }) async {
    final base = normalizeChatServerUrl(serverUrl);
    if (base.isEmpty) {
      return const OwnerBootstrapResult(
        stage: OwnerBootstrapStage.failed,
        message: '服务器地址无效',
      );
    }
    final pairing = PairingService(client: _client);
    final lookup = await pairing.lookupOwner(serverUrl: base);
    if (!lookup.reachable) {
      return OwnerBootstrapResult(
        stage: OwnerBootstrapStage.unreachable,
        message: lookup.error,
      );
    }
    if (!lookup.supported) {
      return OwnerBootstrapResult(
        stage: OwnerBootstrapStage.unsupported,
        message: lookup.error,
      );
    }
    if (lookup.error.isNotEmpty) {
      return OwnerBootstrapResult(
        stage: OwnerBootstrapStage.failed,
        message: lookup.error,
      );
    }
    final owner = lookup.ownerTerminalId;
    if (owner == credentials.terminalId) {
      return OwnerBootstrapResult(
        stage: OwnerBootstrapStage.alreadyOwner,
        ownerTerminalId: owner,
      );
    }
    if (lookup.claimed) {
      return OwnerBootstrapResult(
        stage: OwnerBootstrapStage.ownerIsOther,
        ownerTerminalId: owner,
      );
    }
    if (adminToken.trim().isEmpty) {
      return const OwnerBootstrapResult(
        stage: OwnerBootstrapStage.needsAdminToken,
        message: '请先填写管理员口令（ADMIN_TOKEN）',
      );
    }
    try {
      await pairing.claimOwner(
        serverUrl: base,
        credentials: credentials,
        adminToken: adminToken,
      );
      return OwnerBootstrapResult(
        stage: OwnerBootstrapStage.claimed,
        ownerTerminalId: credentials.terminalId,
      );
    } on PairingException catch (error) {
      AppLogger.instance.warn(_tag, '自动认领主终端失败：${error.message}');
      return OwnerBootstrapResult(
        stage: OwnerBootstrapStage.failed,
        message: error.message,
      );
    }
  }

  /// 启动一条本机 npm 脚本（`db:migrate:remote` / `deploy`）。
  ///
  /// [apiToken] 有值时注入 `CLOUDFLARE_API_TOKEN`，避免落盘到临时脚本；
  /// 已用 `wrangler login` 的环境可以留空。
  Future<CloudServerJob> startJob({
    required String serverDir,
    required String script,
    String apiToken = '',
  }) async {
    final dir = serverDir.trim();
    if (dir.isEmpty) {
      throw const CloudServerOpsException('请先填写服务器源码目录');
    }
    final package = File(p.join(dir, 'package.json'));
    if (!await package.exists()) {
      throw CloudServerOpsException('目录里没有 package.json：$dir');
    }
    final environment = <String, String>{
      ...Platform.environment,
      if (apiToken.trim().isNotEmpty) 'CLOUDFLARE_API_TOKEN': apiToken.trim(),
    };
    final Process process;
    try {
      if (Platform.isWindows) {
        process = await Process.start(
          'cmd.exe',
          <String>['/d', '/s', '/c', 'npm run $script'],
          workingDirectory: dir,
          environment: environment,
          runInShell: false,
        );
      } else {
        process = await Process.start(
          '/bin/sh',
          <String>['-c', 'npm run $script'],
          workingDirectory: dir,
          environment: environment,
          runInShell: false,
        );
      }
    } on ProcessException catch (error) {
      throw CloudServerOpsException('启动 npm 失败：${error.message}');
    }

    final controller = StreamController<String>.broadcast();
    void emit(String text) {
      if (controller.isClosed) {
        return;
      }
      final trimmed = text.trimRight();
      if (trimmed.isNotEmpty) {
        controller.add(trimmed);
      }
    }

    process.stdout.transform(utf8.decoder).listen(emit);
    process.stderr.transform(utf8.decoder).listen(emit);
    final done = process.exitCode.then((code) {
      if (!controller.isClosed) {
        unawaited(controller.close());
      }
      AppLogger.instance.info(_tag, 'npm run $script 结束，退出码 $code');
      return code;
    });
    AppLogger.instance.info(_tag, '开始 npm run $script（$dir）');
    return CloudServerJob('npm run $script', process, done, controller);
  }

  void close() => _client.close();

  static String _conceal(String value) {
    if (value.isEmpty || SecretProtector.isProtected(value)) {
      return value;
    }
    return SecretProtector.protectIfNeeded(value);
  }

  static String _reveal(Object? value) {
    if (value is! String || value.isEmpty) {
      return '';
    }
    if (!SecretProtector.isProtected(value)) {
      return value;
    }
    try {
      return SecretProtector.readOrKeep(value);
    } catch (_) {
      return '';
    }
  }

  Map<String, dynamic>? _decode(List<int> bytes) {
    try {
      final decoded = jsonDecode(utf8.decode(bytes, allowMalformed: true));
      return decoded is Map
          ? decoded.map((key, value) => MapEntry('$key', value))
          : null;
    } catch (_) {
      return null;
    }
  }
}
