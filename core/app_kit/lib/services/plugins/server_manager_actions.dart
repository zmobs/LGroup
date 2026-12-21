import 'dart:convert';
import 'dart:io';

import '../server_manager/server_manager_client.dart';
import '../server_manager/server_manager_config.dart';
import 'plugin_action.dart';

const String kServerManagerPluginId = 'com.dqq.server_manager';

/// server-manager 的宿主桥动作。
///
/// 插件只声明 `manifest.uses`，由这里通过 SSH 调用远端 CLI；插件本身没有
/// network 权限，也拿不到 SSH key。所有动作只接受固定参数，不接受任意命令。
abstract class _ServerManagerHandler
    implements PluginActionHandler, PluginActionTimeoutAware {
  const _ServerManagerHandler({this.runner});

  final ServerManagerProcessRunner? runner;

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
      return PluginActionResult.failure(
        'server-manager 动作只允许 $kServerManagerPluginId 调用',
        code: 'forbidden',
      );
    }
    try {
      return await run(context, params);
    } on ServerManagerException catch (error) {
      return PluginActionResult.failure(error.message, code: error.code);
    } on ProcessException catch (error) {
      return PluginActionResult.failure(
        '无法启动 ssh：${error.message}',
        code: 'ssh_failed',
      );
    } catch (error) {
      return PluginActionResult.failure('server-manager 执行失败：$error');
    }
  }

  Future<PluginActionResult> run(
    PluginInvocationContext context,
    Map<String, Object?> params,
  );

  Future<ServerManagerConfig> _loadConfig(PluginInvocationContext context) {
    return ServerManagerConfigStore(context.dataDirectory).load();
  }

  Future<ServerManagerClient> _client(PluginInvocationContext context) async {
    final config = await _loadConfig(context);
    if (!config.isConfigured) {
      throw const ServerManagerException(
        'not_configured',
        '还没有配置 server-manager 连接',
      );
    }
    return ServerManagerClient(config: config, runner: runner);
  }
}

class ServerManagerConfigGetHandler extends _ServerManagerHandler {
  const ServerManagerConfigGetHandler({super.runner});

  @override
  String get id => 'server_manager.config.get';

  @override
  Future<PluginActionResult> run(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    final config = await _loadConfig(context);
    return PluginActionResult(
      form: <String, Object?>{
        ...config.toJson(),
        'configured': config.isConfigured,
      },
    );
  }
}

class ServerManagerConfigSetHandler extends _ServerManagerHandler {
  const ServerManagerConfigSetHandler({super.runner});

  @override
  String get id => 'server_manager.config.set';

  @override
  Future<PluginActionResult> run(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    final host = '${params['host'] ?? ''}'.trim();
    final user = '${params['user'] ?? ''}'.trim();
    final portRaw = params['port'];
    final port = portRaw is int
        ? portRaw
        : int.tryParse('${portRaw ?? ''}') ?? 22;
    final identityFile = '${params['identityFile'] ?? ''}'.trim();
    final remoteBinary = '${params['remoteBinary'] ?? ''}'.trim();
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
    if (remoteBinary.isEmpty ||
        !remoteBinary.startsWith('/') ||
        remoteBinary.contains(RegExp(r'\s'))) {
      return PluginActionResult.failure('remoteBinary 必须是绝对路径且不能包含空白');
    }
    final config = ServerManagerConfig(
      host: host,
      port: port,
      user: user,
      identityFile: identityFile,
      remoteBinary: remoteBinary,
      knownHostsFile: knownHostsFile,
    );
    await ServerManagerConfigStore(context.dataDirectory).save(config);
    return PluginActionResult(
      state: <String, Object?>{'config': config.toJson()},
      form: <String, Object?>{
        ...config.toJson(),
        'configured': config.isConfigured,
      },
      toast: '连接配置已保存',
    );
  }
}

class ServerManagerPingHandler extends _ServerManagerHandler {
  const ServerManagerPingHandler({super.runner});

  @override
  String get id => 'server_manager.ping';

  @override
  Future<PluginActionResult> run(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    final client = await _client(context);
    final result = await client.version();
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
  Future<PluginActionResult> run(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    final client = await _client(context);
    final result = await client.env();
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
  Future<PluginActionResult> run(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    final client = await _client(context);
    final result = await client.listApps();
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
  Future<PluginActionResult> run(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    final client = await _client(context);
    final result = await client.show('${params['id'] ?? ''}');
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
  Future<PluginActionResult> run(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    final client = await _client(context);
    final result = await client.deploy(
      '${params['id'] ?? ''}',
      version: '${params['version'] ?? ''}',
    );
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
  Future<PluginActionResult> run(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    final client = await _client(context);
    final id = '${params['id'] ?? ''}';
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
  Future<PluginActionResult> run(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    final client = await _client(context);
    final rawLines = params['lines'];
    final lines = rawLines is int
        ? rawLines
        : int.tryParse('${rawLines ?? ''}') ?? 200;
    final result = await client.logs('${params['id'] ?? ''}', lines: lines);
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
  Future<PluginActionResult> run(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    final client = await _client(context);
    final result = await client.health('${params['id'] ?? ''}');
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
