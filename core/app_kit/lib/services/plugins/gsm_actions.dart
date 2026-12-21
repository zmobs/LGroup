import 'dart:convert';

import '../server_manager/gsm_client.dart';
import '../server_manager/gsm_config.dart';
import 'plugin_action.dart';

const String kGsmPluginId = 'com.dobuilder.server_manager';

/// go-server-manager 面板插件使用的宿主动作。
///
/// 网络与 AES-256-GCM 都在宿主侧完成，插件只声明 `manifest.uses` 与 `network` 权限；
/// 动作只接受固定参数，不接受任意 URL 或命令。
abstract class _GsmHandler
    implements PluginActionHandler, PluginActionTimeoutAware {
  const _GsmHandler();

  @override
  String get id;

  @override
  Duration get timeout => const Duration(seconds: 30);

  @override
  Future<PluginActionResult> invoke(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    if (context.pluginId != kGsmPluginId) {
      return PluginActionResult.failure(
        'go-server-manager 动作只允许 $kGsmPluginId 调用',
        code: 'forbidden',
      );
    }
    try {
      return await run(context, params);
    } on GsmException catch (error) {
      return PluginActionResult.failure(error.message, code: error.code);
    } catch (error) {
      return PluginActionResult.failure('go-server-manager 执行失败：$error');
    }
  }

  Future<PluginActionResult> run(
    PluginInvocationContext context,
    Map<String, Object?> params,
  );

  Future<GsmConfig> loadConfig(PluginInvocationContext context) {
    return GsmConfigStore(context.dataDirectory).load();
  }

  Future<GsmClient> client(PluginInvocationContext context) async {
    final config = await loadConfig(context);
    if (!config.isConfigured) {
      throw const GsmException('not_configured', '还没有配置 go-server-manager 连接');
    }
    return GsmClient(config: config);
  }
}

class GsmConfigGetHandler extends _GsmHandler {
  const GsmConfigGetHandler();

  @override
  String get id => 'gsm.config.get';

  @override
  Future<PluginActionResult> run(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    final config = await loadConfig(context);
    return PluginActionResult(
      form: <String, Object?>{
        ...config.toJson(),
        'configured': config.isConfigured,
      },
    );
  }
}

class GsmConfigSetHandler extends _GsmHandler {
  const GsmConfigSetHandler();

  @override
  String get id => 'gsm.config.set';

  @override
  Future<PluginActionResult> run(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    final serverUrl = '${params['serverUrl'] ?? ''}'.trim();
    final appId = '${params['appId'] ?? ''}'.trim();
    final key = '${params['key'] ?? ''}'.trim();
    final keyVersion = _intOr(params['keyVersion'], 1);
    final insecureTls = params['insecureTls'] is bool
        ? params['insecureTls'] as bool
        : true;
    final timeoutSeconds = _intOr(params['timeoutSeconds'], 20);

    final uri = Uri.tryParse(serverUrl);
    if (uri == null ||
        (uri.scheme != 'https' && uri.scheme != 'http') ||
        uri.host.isEmpty ||
        serverUrl.contains(RegExp(r'\s'))) {
      return PluginActionResult.failure('服务器 URL 必须是合法的 http(s) 地址');
    }
    if (!RegExp(r'^[A-Za-z][A-Za-z0-9_-]{1,40}$').hasMatch(appId)) {
      return PluginActionResult.failure('App ID 非法');
    }
    if (keyVersion < 1 || keyVersion > 1000000) {
      return PluginActionResult.failure('密钥版本必须是正整数');
    }
    List<int> keyBytes;
    try {
      keyBytes = base64Decode(key);
    } catch (_) {
      return PluginActionResult.failure('密钥必须是 base64 文本');
    }
    if (keyBytes.length != 32) {
      return PluginActionResult.failure('密钥必须是 32 字节（AES-256）');
    }
    if (timeoutSeconds < 5 || timeoutSeconds > 120) {
      return PluginActionResult.failure('超时必须在 5-120 秒之间');
    }
    final config = GsmConfig(
      serverUrl: serverUrl,
      appId: appId,
      keyVersion: keyVersion,
      key: key,
      insecureTls: insecureTls,
      timeoutSeconds: timeoutSeconds,
    );
    await GsmConfigStore(context.dataDirectory).save(config);
    return PluginActionResult(
      state: <String, Object?>{'config': config.toJson()},
      form: <String, Object?>{
        ...config.toJson(),
        'configured': true,
      },
      toast: '连接配置已保存',
    );
  }
}

class GsmPingHandler extends _GsmHandler {
  const GsmPingHandler();

  @override
  String get id => 'gsm.ping';

  @override
  Future<PluginActionResult> run(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    final client = await this.client(context);
    final result = await client.ping();
    return PluginActionResult(
      state: <String, Object?>{
        'connection': <String, Object?>{
          'ok': true,
          'version': result['version'],
        },
      },
      toast: '连接正常',
    );
  }
}

class GsmStatusHandler extends _GsmHandler {
  const GsmStatusHandler();

  @override
  String get id => 'gsm.status';

  @override
  Future<PluginActionResult> run(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    final client = await this.client(context);
    final result = await client.call('/v1/status');
    final data = result['data'];
    final map = data is Map ? data : const <String, Object?>{};
    return PluginActionResult(
      state: <String, Object?>{
        'machine': map['machine'] ?? const <String, Object?>{},
        'apps': map['apps'] ?? const <Object?>[],
        'version': map['version'],
        'lastJson': const JsonEncoder.withIndent('  ').convert(result),
      },
    );
  }
}

class GsmAppsListHandler extends _GsmHandler {
  const GsmAppsListHandler();

  @override
  String get id => 'gsm.apps.list';

  @override
  Future<PluginActionResult> run(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    final client = await this.client(context);
    final result = await client.call('/v1/apps/list');
    final data = result['data'];
    return PluginActionResult(
      state: <String, Object?>{
        'apps': data is List ? data : const <Object?>[],
        'lastJson': const JsonEncoder.withIndent('  ').convert(result),
      },
    );
  }
}

class GsmAppShowHandler extends _GsmHandler {
  const GsmAppShowHandler();

  @override
  String get id => 'gsm.apps.get';

  @override
  Future<PluginActionResult> run(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    final client = await this.client(context);
    final result = await client.call('/v1/apps/get', <String, Object?>{
      'id': '${params['id'] ?? ''}',
    });
    return PluginActionResult(
      state: <String, Object?>{
        'selected': result['data'],
        'lastJson': const JsonEncoder.withIndent('  ').convert(result),
      },
    );
  }
}

class GsmCreateHandler extends _GsmHandler {
  const GsmCreateHandler();

  @override
  String get id => 'gsm.apps.create';

  @override
  Duration get timeout => const Duration(minutes: 10);

  @override
  Future<PluginActionResult> run(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    final id = '${params['id'] ?? ''}'.trim();
    if (!RegExp(r'^[a-z][a-z0-9_-]{1,40}$').hasMatch(id)) {
      return PluginActionResult.failure(
        '应用 id 必须匹配 ^[a-z][a-z0-9_-]{1,40}\$',
      );
    }
    final port = _intOr(params['port'], 0);
    if (port < 0 || port > 65535) {
      return PluginActionResult.failure('端口必须在 0-65535 之间');
    }
    final client = await this.client(context);
    final result = await client.call('/v1/apps/create', <String, Object?>{
      'id': id,
      'name': '${params['name'] ?? ''}',
      'port': port,
    });
    final data = result['data'];
    final map = data is Map ? data : const <String, Object?>{};
    return PluginActionResult(
      state: <String, Object?>{
        'last': data,
        'lastKey': map['key'],
        'lastKeyVersion': map['keyVersion'],
        'lastJson': const JsonEncoder.withIndent('  ').convert(result),
      },
      toast: '应用 $id 已创建，请保存返回的密钥',
    );
  }
}

class GsmDeleteHandler extends _GsmHandler {
  const GsmDeleteHandler();

  @override
  String get id => 'gsm.apps.delete';

  @override
  Duration get timeout => const Duration(minutes: 5);

  @override
  Future<PluginActionResult> run(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    final client = await this.client(context);
    final result = await client.call('/v1/apps/delete', <String, Object?>{
      'id': '${params['id'] ?? ''}',
      'keepData': params['keepData'] == true,
    });
    return PluginActionResult(
      state: <String, Object?>{
        'last': result['data'],
        'lastJson': const JsonEncoder.withIndent('  ').convert(result),
      },
      toast: '应用已删除',
    );
  }
}

class GsmLifecycleHandler extends _GsmHandler {
  const GsmLifecycleHandler(this.action);

  final String action;

  @override
  String get id => 'gsm.apps.$action';

  @override
  Duration get timeout => const Duration(minutes: 5);

  @override
  Future<PluginActionResult> run(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    final client = await this.client(context);
    final result = await client.call('/v1/apps/$action', <String, Object?>{
      'id': '${params['id'] ?? ''}',
    });
    return PluginActionResult(
      state: <String, Object?>{
        'last': result['data'],
        'lastJson': const JsonEncoder.withIndent('  ').convert(result),
      },
      toast: '操作完成：$action',
    );
  }
}

class GsmRotateHandler extends _GsmHandler {
  const GsmRotateHandler();

  @override
  String get id => 'gsm.apps.rotate';

  @override
  Duration get timeout => const Duration(minutes: 5);

  @override
  Future<PluginActionResult> run(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    final client = await this.client(context);
    final result = await client.call('/v1/apps/rotate', <String, Object?>{
      'id': '${params['id'] ?? ''}',
      'revokePrevious': params['revokePrevious'] == true,
    });
    final data = result['data'];
    final map = data is Map ? data : const <String, Object?>{};
    return PluginActionResult(
      state: <String, Object?>{
        'last': data,
        'lastKey': map['key'],
        'lastKeyVersion': map['keyVersion'],
        'lastJson': const JsonEncoder.withIndent('  ').convert(result),
      },
      toast: '密钥已轮换，请更新应用配置',
    );
  }
}

class GsmLogsHandler extends _GsmHandler {
  const GsmLogsHandler();

  @override
  String get id => 'gsm.apps.logs';

  @override
  Duration get timeout => const Duration(minutes: 2);

  @override
  Future<PluginActionResult> run(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    final client = await this.client(context);
    final lines = _intOr(params['lines'], 200).clamp(1, 2000);
    final result = await client.call('/v1/apps/logs', <String, Object?>{
      'id': '${params['id'] ?? ''}',
      'lines': lines,
    });
    final data = result['data'];
    final map = data is Map ? data : const <String, Object?>{};
    return PluginActionResult(
      state: <String, Object?>{
        'logs': <String, Object?>{
          'id': map['id'],
          'output': map['output'],
        },
        'lastJson': const JsonEncoder.withIndent('  ').convert(result),
      },
    );
  }
}

int _intOr(Object? value, int fallback) {
  if (value is int) {
    return value;
  }
  return int.tryParse('${value ?? ''}') ?? fallback;
}

/// 供 `PluginUiActionRegistry.builtin()` 一次性注册。
List<PluginActionHandler> gsmActionHandlers() {
  return <PluginActionHandler>[
    const GsmConfigGetHandler(),
    const GsmConfigSetHandler(),
    const GsmPingHandler(),
    const GsmStatusHandler(),
    const GsmAppsListHandler(),
    const GsmAppShowHandler(),
    const GsmCreateHandler(),
    const GsmDeleteHandler(),
    const GsmLifecycleHandler('start'),
    const GsmLifecycleHandler('stop'),
    const GsmLifecycleHandler('restart'),
    const GsmRotateHandler(),
    const GsmLogsHandler(),
  ];
}
