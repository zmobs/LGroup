import 'dart:convert';
import 'dart:io';

import '../../data/password_repository.dart';
import '../../models/password_entry.dart';
import '../server_manager/server_manager_client.dart';
import '../server_manager/server_manager_config.dart';
import '../vault/vault_credential_scope.dart';

import 'package:lgroup_plugin_engine/lgroup_plugin_engine.dart';

const String kServerManagerPluginId = 'com.dqq.server_manager';
const String _vaultServerGroup = '服务器';
const int _maxPrivateKeyBytes = 256 * 1024;

/// server-manager 的宿主桥动作。
///
/// 连接配置与 PEM 私钥保存在保险箱（个人数据），归属调用插件；动作只按
/// `entryId` 取回本插件名下条目。执行 SSH 前把 PEM 临时落盘为 0600 文件，
/// 调用结束立即删除。所有动作只接受固定参数，不接受任意命令。
abstract class _ServerManagerHandler
    implements
        PluginActionHandler,
        PluginActionPermissionAware,
        PluginActionTimeoutAware {
  const _ServerManagerHandler({this.runner});

  final ServerManagerProcessRunner? runner;

  @override
  Set<String> get requiredPermissions => const <String>{'vault'};

  @override
  String get id;

  @override
  Duration get timeout => const Duration(seconds: 60);

  @override
  Future<PluginActionResult> invoke(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    if (context.pluginId != kServerManagerPluginId) {
      return _forbiddenResult();
    }
    _ResolvedServer? resolved;
    try {
      resolved = await _resolve(context, params);
      return await _run(context, params, resolved);
    } on ServerManagerException catch (error) {
      return PluginActionResult.failure(error.message, code: error.code);
    } on ProcessException catch (error) {
      return PluginActionResult.failure(
        '无法启动 ssh：${error.message}',
        code: 'ssh_failed',
      );
    } catch (error) {
      return PluginActionResult.failure('server-manager 执行失败：$error');
    } finally {
      await resolved?.dispose();
    }
  }

  Future<PluginActionResult> _run(
    PluginInvocationContext context,
    Map<String, Object?> params,
    _ResolvedServer resolved,
  );

  Future<_ResolvedServer> _resolve(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    final entry = await _ownedEntry(params);
    if (entry == null) {
      throw const ServerManagerException('not_configured', '还没有配置服务器连接');
    }
    return _ResolvedServer.load(entry);
  }

  ServerManagerClient _client(_ResolvedServer resolved) =>
      ServerManagerClient(config: resolved.config, runner: runner);

  PasswordRepository _requireRepository() {
    final repository = VaultCredentialScope.instance.repository;
    if (repository == null) {
      throw const ServerManagerException(
        'vault_locked',
        '个人数据（保险箱）尚未解锁，请先解锁后重试',
      );
    }
    return repository;
  }

  Future<List<PasswordEntry>> _ownedEntries() async {
    final repository = _requireRepository();
    final owned = <PasswordEntry>[];
    for (final entry in await repository.list()) {
      if (entry.ownerPlugin == kServerManagerPluginId) {
        owned.add(entry);
      }
    }
    return owned;
  }

  Future<PasswordEntry?> _ownedEntry(Map<String, Object?> params) async {
    final owned = await _ownedEntries();
    final rawId = params['entryId'];
    final wantedId = rawId is int ? rawId : int.tryParse('${rawId ?? ''}');
    if (wantedId == null) {
      return owned.isEmpty ? null : owned.first;
    }
    for (final entry in owned) {
      if (entry.id == wantedId) {
        return entry;
      }
    }
    throw const ServerManagerException('not_found', '服务器配置不存在');
  }
}

PluginActionResult _forbiddenResult() => PluginActionResult.failure(
  'server-manager 动作只允许 $kServerManagerPluginId 调用',
  code: 'forbidden',
);

class _ResolvedServer {
  _ResolvedServer._({
    required this.entryId,
    required this.config,
    required this.originalIdentityFile,
    required this.hasPrivateKey,
    this._keyDirectory,
  });

  final int entryId;
  final ServerManagerConfig config;
  final String originalIdentityFile;
  final bool hasPrivateKey;
  final Directory? _keyDirectory;

  static Future<_ResolvedServer> load(PasswordEntry entry) async {
    final options = <String, PasswordOption>{};
    for (final option in entry.options) {
      options[option.key] = option;
    }
    String opt(String key) => options[key]?.value.trim() ?? '';
    var host = opt('host');
    if (host.isEmpty) {
      host = entry.website.trim();
    }
    var user = opt('user');
    if (user.isEmpty) {
      user = entry.username.trim();
    }
    final port = int.tryParse(opt('port')) ?? 22;
    final remoteBinaryRaw = opt('remoteBinary');
    final remoteBinary = remoteBinaryRaw.isEmpty
        ? '/usr/local/bin/server-manager'
        : remoteBinaryRaw;
    final knownHostsFile = opt('knownHostsFile');
    final identityFile = opt('identityFile');
    final privateKey = options['privateKey']?.value.trim() ?? '';
    if (host.isEmpty || host.contains(RegExp(r'\s'))) {
      throw const ServerManagerException('invalid_config', '服务器配置的主机不合法');
    }
    if (user.isEmpty || user.contains(RegExp(r'\s'))) {
      throw const ServerManagerException('invalid_config', '服务器配置的用户不合法');
    }
    if (port < 1 || port > 65535) {
      throw const ServerManagerException('invalid_config', '服务器配置的端口不合法');
    }
    final base = ServerManagerConfig(
      host: host,
      port: port,
      user: user,
      identityFile: identityFile,
      remoteBinary: remoteBinary,
      knownHostsFile: knownHostsFile,
    );
    Directory? keyDirectory;
    var effective = base;
    if (privateKey.isNotEmpty) {
      keyDirectory = await Directory.systemTemp.createTemp('lgroup_sm_key_');
      final file = File(
        '${keyDirectory.path}${Platform.pathSeparator}identity_key',
      );
      await file.writeAsString(privateKey, flush: true);
      if (!Platform.isWindows) {
        await Process.run('chmod', <String>['600', file.path]);
      }
      effective = base.copyWith(identityFile: file.path);
    }
    return _ResolvedServer._(
      entryId: entry.id ?? 0,
      config: effective,
      originalIdentityFile: identityFile,
      hasPrivateKey: privateKey.isNotEmpty,
      keyDirectory: keyDirectory,
    );
  }

  Future<void> dispose() async {
    final directory = _keyDirectory;
    if (directory != null && await directory.exists()) {
      await directory.delete(recursive: true);
    }
  }
}

class ServerManagerConfigGetHandler extends _ServerManagerHandler {
  const ServerManagerConfigGetHandler({super.runner});

  @override
  String get id => 'server_manager.config.get';

  @override
  Future<PluginActionResult> invoke(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    if (context.pluginId != kServerManagerPluginId) {
      return _forbiddenResult();
    }
    try {
      final entry = await _ownedEntry(params);
      if (entry == null) {
        return const PluginActionResult(
          form: <String, Object?>{
            'entryId': 0,
            'host': '',
            'port': 22,
            'user': '',
            'identityFile': '',
            'knownHostsFile': '',
            'remoteBinary': '/usr/local/bin/server-manager',
            'hasPrivateKey': false,
            'configured': false,
          },
        );
      }
      final options = <String, String>{
        for (final option in entry.options) option.key: option.value.trim(),
      };
      var host = options['host'] ?? '';
      if (host.isEmpty) {
        host = entry.website.trim();
      }
      var user = options['user'] ?? '';
      if (user.isEmpty) {
        user = entry.username.trim();
      }
      final remoteBinary = options['remoteBinary'] ?? '';
      return PluginActionResult(
        form: <String, Object?>{
          'entryId': entry.id ?? 0,
          'host': host,
          'port': int.tryParse(options['port'] ?? '') ?? 22,
          'user': user,
          'identityFile': options['identityFile'] ?? '',
          'knownHostsFile': options['knownHostsFile'] ?? '',
          'remoteBinary': remoteBinary.isEmpty
              ? '/usr/local/bin/server-manager'
              : remoteBinary,
          'hasPrivateKey': (options['privateKey'] ?? '').isNotEmpty,
          'configured': host.isNotEmpty && user.isNotEmpty,
        },
      );
    } on ServerManagerException catch (error) {
      return PluginActionResult.failure(error.message, code: error.code);
    } catch (error) {
      return PluginActionResult.failure('读取服务器配置失败：$error');
    }
  }

  @override
  Future<PluginActionResult> _run(
    PluginInvocationContext context,
    Map<String, Object?> params,
    _ResolvedServer resolved,
  ) => throw StateError('unused');
}

class ServerManagerConfigSetHandler extends _ServerManagerHandler {
  const ServerManagerConfigSetHandler({super.runner});

  @override
  String get id => 'server_manager.config.set';

  @override
  Future<PluginActionResult> invoke(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    if (context.pluginId != kServerManagerPluginId) {
      return _forbiddenResult();
    }
    try {
      return await _save(params);
    } on ServerManagerException catch (error) {
      return PluginActionResult.failure(error.message, code: error.code);
    } catch (error) {
      return PluginActionResult.failure('保存服务器配置失败：$error');
    }
  }

  Future<PluginActionResult> _save(Map<String, Object?> params) async {
    final repository = _requireRepository();
    final host = '${params['host'] ?? ''}'.trim();
    final user = '${params['user'] ?? ''}'.trim();
    final portRaw = params['port'];
    final port = portRaw is int
        ? portRaw
        : int.tryParse('${portRaw ?? ''}') ?? 22;
    final identityFile = '${params['identityFile'] ?? ''}'.trim();
    final remoteBinaryRaw = '${params['remoteBinary'] ?? ''}'.trim();
    final remoteBinary = remoteBinaryRaw.isEmpty
        ? '/usr/local/bin/server-manager'
        : remoteBinaryRaw;
    final knownHostsFile = '${params['knownHostsFile'] ?? ''}'.trim();

    if (host.isEmpty || host.contains(RegExp(r'\s'))) {
      return PluginActionResult.failure('host 不能为空且不能包含空白');
    }
    if (user.isEmpty || user.contains(RegExp(r'\s'))) {
      return PluginActionResult.failure('user 不能为空且不能包含空白');
    }
    if (port < 1 || port > 65535) {
      return PluginActionResult.failure('port 必须在 1-65535 之间');
    }
    if (identityFile.isNotEmpty && !File(identityFile).existsSync()) {
      return PluginActionResult.failure('identityFile 不存在：$identityFile');
    }
    if (!remoteBinary.startsWith('/') || remoteBinary.contains(RegExp(r'\s'))) {
      return PluginActionResult.failure('remoteBinary 必须是绝对路径且不能包含空白');
    }

    final owned = await _ownedEntries();
    final rawId = params['entryId'];
    final wantedId = rawId is int ? rawId : int.tryParse('${rawId ?? ''}');
    PasswordEntry? existing;
    if (wantedId != null) {
      for (final entry in owned) {
        if (entry.id == wantedId) {
          existing = entry;
          break;
        }
      }
      if (existing == null) {
        return PluginActionResult.failure('服务器配置不存在', code: 'not_found');
      }
    } else if (owned.isNotEmpty) {
      existing = owned.first;
    }

    final rawPrivateKey = params['privateKey'];
    String privateKey;
    if (rawPrivateKey == null) {
      privateKey = '';
      if (existing != null) {
        for (final option in existing.options) {
          if (option.key == 'privateKey') {
            privateKey = option.value.trim();
            break;
          }
        }
      }
    } else {
      privateKey = normalizeSecretText('$rawPrivateKey');
      if (privateKey.isNotEmpty) {
        final issue = secretTextIssue(privateKey);
        if (issue != null) {
          return PluginActionResult.failure(issue, code: 'bad_params');
        }
      }
    }

    final options = <PasswordOption>[
      PasswordOption(key: 'host', value: host),
      PasswordOption(key: 'port', value: '$port'),
      PasswordOption(key: 'user', value: user),
      PasswordOption(key: 'remoteBinary', value: remoteBinary),
      if (knownHostsFile.isNotEmpty)
        PasswordOption(key: 'knownHostsFile', value: knownHostsFile),
      if (identityFile.isNotEmpty)
        PasswordOption(key: 'identityFile', value: identityFile),
      if (privateKey.isNotEmpty)
        PasswordOption(key: 'privateKey', value: privateKey, secret: true),
    ];
    final now = DateTime.now();
    final titleRaw = '${params['title'] ?? ''}'.trim();
    final title = titleRaw.isNotEmpty
        ? titleRaw
        : (existing != null && existing.title.trim().isNotEmpty
              ? existing.title
              : '$user@$host');
    final PasswordEntry saved;
    if (existing == null) {
      final entry = PasswordEntry(
        title: title,
        username: user,
        password: '',
        notes: '',
        website: host,
        group: _vaultServerGroup,
        options: options,
        ownerPlugin: kServerManagerPluginId,
        createdAt: now,
        updatedAt: now,
      );
      final id = await repository.insert(entry);
      saved = entry.copyWith(id: id);
    } else {
      saved = existing.copyWith(
        title: title,
        username: user,
        website: host,
        group: existing.group.trim().isEmpty
            ? _vaultServerGroup
            : existing.group,
        options: options,
        ownerPlugin: kServerManagerPluginId,
        updatedAt: now,
      );
      await repository.update(saved);
    }
    final form = <String, Object?>{
      'entryId': saved.id ?? 0,
      'host': host,
      'port': port,
      'user': user,
      'identityFile': identityFile,
      'knownHostsFile': knownHostsFile,
      'remoteBinary': remoteBinary,
      'hasPrivateKey': privateKey.isNotEmpty,
      'configured': true,
    };
    return PluginActionResult(
      state: <String, Object?>{'config': form},
      form: form,
      toast: '服务器配置已保存到个人数据',
    );
  }

  @override
  Future<PluginActionResult> _run(
    PluginInvocationContext context,
    Map<String, Object?> params,
    _ResolvedServer resolved,
  ) => throw StateError('unused');
}

class ServerManagerIdentityImportHandler extends _ServerManagerHandler {
  const ServerManagerIdentityImportHandler({super.runner});

  @override
  Set<String> get requiredPermissions => const <String>{'vault', 'files'};

  @override
  Duration get timeout => const Duration(seconds: 30);

  @override
  String get id => 'server_manager.identity.import';

  @override
  Future<PluginActionResult> invoke(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    if (context.pluginId != kServerManagerPluginId) {
      return _forbiddenResult();
    }
    final rawPath = '${params['path'] ?? ''}'.trim();
    if (rawPath.isEmpty) {
      return const PluginActionResult.failure('缺少私钥文件路径', code: 'bad_params');
    }
    final file = File(rawPath);
    try {
      if (!await file.exists()) {
        return PluginActionResult.failure(
          '私钥文件不存在：$rawPath',
          code: 'file_not_found',
        );
      }
      final length = await file.length();
      if (length > _maxPrivateKeyBytes) {
        return const PluginActionResult.failure(
          '私钥文件过大，无法导入',
          code: 'bad_params',
        );
      }
      final text = normalizeSecretText(await file.readAsString());
      if (!text.contains('-----BEGIN ')) {
        return const PluginActionResult.failure(
          '选中的文件不是 PEM 私钥',
          code: 'bad_params',
        );
      }
      final issue = secretTextIssue(text);
      if (issue != null) {
        return PluginActionResult.failure(issue, code: 'bad_params');
      }
      return PluginActionResult(
        state: <String, Object?>{'privateKey': text},
        toast: '已读取私钥文件，保存后写入个人数据',
      );
    } catch (error) {
      return PluginActionResult.failure('读取私钥文件失败：$error');
    }
  }

  @override
  Future<PluginActionResult> _run(
    PluginInvocationContext context,
    Map<String, Object?> params,
    _ResolvedServer resolved,
  ) => throw StateError('unused');
}

class ServerManagerPingHandler extends _ServerManagerHandler {
  const ServerManagerPingHandler({super.runner});

  @override
  String get id => 'server_manager.ping';

  @override
  Future<PluginActionResult> _run(
    PluginInvocationContext context,
    Map<String, Object?> params,
    _ResolvedServer resolved,
  ) async {
    final result = await _client(resolved).version();
    return PluginActionResult(
      state: <String, Object?>{
        'connection': <String, Object?>{
          'ok': true,
          'version': result['version'],
        },
      },
      toast: 'SSH 连接正常',
    );
  }
}

class ServerManagerEnvHandler extends _ServerManagerHandler {
  const ServerManagerEnvHandler({super.runner});

  @override
  String get id => 'server_manager.env';

  @override
  Future<PluginActionResult> _run(
    PluginInvocationContext context,
    Map<String, Object?> params,
    _ResolvedServer resolved,
  ) async {
    final result = await _client(resolved).env();
    final data = result['data'];
    return PluginActionResult(
      state: <String, Object?>{
        'env': data is Map ? data : const <String, Object?>{},
        'lastJson': const JsonEncoder.withIndent('  ').convert(result),
      },
    );
  }
}

class ServerManagerAppsListHandler extends _ServerManagerHandler {
  const ServerManagerAppsListHandler({super.runner});

  @override
  String get id => 'server_manager.apps.list';

  @override
  Future<PluginActionResult> _run(
    PluginInvocationContext context,
    Map<String, Object?> params,
    _ResolvedServer resolved,
  ) async {
    final result = await _client(resolved).listApps();
    final data = result['data'];
    return PluginActionResult(
      state: <String, Object?>{
        'apps': data is List ? data : const <Object?>[],
        'lastJson': const JsonEncoder.withIndent('  ').convert(result),
      },
    );
  }
}

class ServerManagerAppShowHandler extends _ServerManagerHandler {
  const ServerManagerAppShowHandler({super.runner});

  @override
  String get id => 'server_manager.apps.show';

  @override
  Future<PluginActionResult> _run(
    PluginInvocationContext context,
    Map<String, Object?> params,
    _ResolvedServer resolved,
  ) async {
    final result = await _client(resolved).show('${params['id'] ?? ''}');
    return PluginActionResult(
      state: <String, Object?>{
        'selected': result,
        'lastJson': const JsonEncoder.withIndent('  ').convert(result),
      },
    );
  }
}

class ServerManagerDeployHandler extends _ServerManagerHandler {
  const ServerManagerDeployHandler({super.runner});

  @override
  String get id => 'server_manager.apps.deploy';

  @override
  Duration get timeout => const Duration(minutes: 10);

  @override
  Future<PluginActionResult> _run(
    PluginInvocationContext context,
    Map<String, Object?> params,
    _ResolvedServer resolved,
  ) async {
    final result = await _client(resolved)
        .deploy('${params['id'] ?? ''}', version: '${params['version'] ?? ''}');
    return PluginActionResult(
      state: <String, Object?>{
        'last': result,
        'lastJson': const JsonEncoder.withIndent('  ').convert(result),
      },
      toast: '${result['message'] ?? '部署完成'}',
    );
  }
}

class ServerManagerLifecycleHandler extends _ServerManagerHandler {
  const ServerManagerLifecycleHandler(this.action, {super.runner});

  final String action;

  @override
  String get id => 'server_manager.apps.$action';

  @override
  Duration get timeout => action == 'rollback'
      ? const Duration(minutes: 10)
      : const Duration(minutes: 5);

  @override
  Future<PluginActionResult> _run(
    PluginInvocationContext context,
    Map<String, Object?> params,
    _ResolvedServer resolved,
  ) async {
    final id = '${params['id'] ?? ''}';
    final client = _client(resolved);
    final result = switch (action) {
      'start' => await client.start(id),
      'stop' => await client.stop(id),
      'restart' => await client.restart(id),
      'rollback' => await client.rollback(id),
      _ => throw ServerManagerException('invalid_argument', '未知动作：$action'),
    };
    return PluginActionResult(
      state: <String, Object?>{
        'last': result,
        'lastJson': const JsonEncoder.withIndent('  ').convert(result),
      },
      toast: '${result['message'] ?? '完成'}',
    );
  }
}

class ServerManagerLogsHandler extends _ServerManagerHandler {
  const ServerManagerLogsHandler({super.runner});

  @override
  String get id => 'server_manager.apps.logs';

  @override
  Duration get timeout => const Duration(minutes: 2);

  @override
  Future<PluginActionResult> _run(
    PluginInvocationContext context,
    Map<String, Object?> params,
    _ResolvedServer resolved,
  ) async {
    final rawLines = params['lines'];
    final lines = rawLines is int
        ? rawLines
        : int.tryParse('${rawLines ?? ''}') ?? 200;
    final result = await _client(resolved)
        .logs('${params['id'] ?? ''}', lines: lines);
    return PluginActionResult(
      state: <String, Object?>{
        'logs': result,
        'lastJson': const JsonEncoder.withIndent('  ').convert(result),
      },
    );
  }
}

class ServerManagerHealthHandler extends _ServerManagerHandler {
  const ServerManagerHealthHandler({super.runner});

  @override
  String get id => 'server_manager.apps.health';

  @override
  Duration get timeout => const Duration(minutes: 2);

  @override
  Future<PluginActionResult> _run(
    PluginInvocationContext context,
    Map<String, Object?> params,
    _ResolvedServer resolved,
  ) async {
    final result = await _client(resolved).health('${params['id'] ?? ''}');
    return PluginActionResult(
      state: <String, Object?>{
        'last': result,
        'lastJson': const JsonEncoder.withIndent('  ').convert(result),
      },
      toast: '健康检查通过',
    );
  }
}

/// 供 `PluginUiActionRegistry.builtin()` 一次性注册。
List<PluginActionHandler> serverManagerActionHandlers({
  ServerManagerProcessRunner? runner,
}) {
  return <PluginActionHandler>[
    ServerManagerConfigGetHandler(runner: runner),
    ServerManagerConfigSetHandler(runner: runner),
    ServerManagerIdentityImportHandler(runner: runner),
    ServerManagerPingHandler(runner: runner),
    ServerManagerEnvHandler(runner: runner),
    ServerManagerAppsListHandler(runner: runner),
    ServerManagerAppShowHandler(runner: runner),
    ServerManagerDeployHandler(runner: runner),
    ServerManagerLifecycleHandler('start', runner: runner),
    ServerManagerLifecycleHandler('stop', runner: runner),
    ServerManagerLifecycleHandler('restart', runner: runner),
    ServerManagerLifecycleHandler('rollback', runner: runner),
    ServerManagerLogsHandler(runner: runner),
    ServerManagerHealthHandler(runner: runner),
  ];
}
