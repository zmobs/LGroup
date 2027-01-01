import '../../models/password_entry.dart';
import '../vault/vault_gateway.dart';
import '../vault/vault_plugin_keys.dart';
import '../vault/vault_plugin_store.dart';

import 'package:lgroup_plugin_engine/lgroup_plugin_engine.dart';

const String kVaultPermission = 'vault';
const String kVaultStorePermission = 'vault.store';
const String kVaultKeyPermission = 'vault.key';

/// 插件宿主动作：只做协议适配，统一经 [VaultGateway] 访问插件专属空间。
abstract class _VaultPluginActionHandler
    implements PluginActionHandler, PluginActionPermissionAware {
  const _VaultPluginActionHandler();

  @override
  Set<String> get requiredPermissions => const <String>{kVaultPermission};

  @override
  String get id;

  VaultGateway get _gateway => VaultGateway.instance;

  VaultCaller _caller(PluginInvocationContext context) {
    return VaultCaller.plugin(context.pluginId.trim());
  }

  Future<PluginActionResult> run(
    PluginInvocationContext context,
    Map<String, Object?> params,
  );

  @override
  Future<PluginActionResult> invoke(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    final pluginId = context.pluginId.trim();
    if (pluginId.isEmpty) {
      return const PluginActionResult.failure('缺少调用插件身份', code: 'forbidden');
    }
    try {
      return await run(context, params);
    } on VaultApiException catch (error) {
      return PluginActionResult.failure(error.message, code: error.code);
    } on ArgumentError catch (error) {
      return PluginActionResult.failure('${error.message}', code: 'bad_params');
    } catch (error) {
      return PluginActionResult.failure('保险箱操作失败：$error');
    }
  }
}

abstract class _VaultStoreActionHandler extends _VaultPluginActionHandler {
  const _VaultStoreActionHandler();

  @override
  Set<String> get requiredPermissions => const <String>{kVaultStorePermission};
}

abstract class _VaultKeyActionHandler extends _VaultPluginActionHandler {
  const _VaultKeyActionHandler();

  @override
  Set<String> get requiredPermissions => const <String>{kVaultKeyPermission};
}

int _requireId(Map<String, Object?> params) {
  final raw = params['id'];
  final id = raw is int ? raw : int.tryParse('${raw ?? ''}');
  if (id == null || id <= 0) {
    throw const VaultApiException('bad_params', '缺少合法的条目 id');
  }
  return id;
}

String _text(Map<String, Object?> params, String key, [String? fallback]) {
  final raw = params[key];
  if (raw == null) {
    if (fallback != null) {
      return fallback;
    }
    throw VaultApiException('bad_params', '缺少参数 $key');
  }
  return '$raw'.trim();
}

Map<String, Object?> _entryJson(
  PasswordEntry entry, {
  required bool includeSecrets,
}) {
  final options = <Object?>[];
  for (final option in entry.options) {
    final hidden = option.secret && !includeSecrets;
    options.add(<String, Object?>{
      'key': option.key,
      'value': hidden ? '' : option.value,
      'secret': option.secret,
      'hidden': hidden,
    });
  }
  return <String, Object?>{
    'id': entry.id,
    'title': entry.title,
    'username': entry.username,
    'website': entry.website,
    'group': entry.group,
    'notes': entry.notes,
    'options': options,
    'createdAt': entry.createdAt.toIso8601String(),
    'updatedAt': entry.updatedAt.toIso8601String(),
  };
}

class VaultStatusHandler extends _VaultPluginActionHandler {
  const VaultStatusHandler();

  @override
  String get id => 'vault.status';

  @override
  Future<PluginActionResult> run(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    final gateway = _gateway;
    final caller = _caller(context);
    if (!gateway.isUnlocked) {
      return const PluginActionResult(
        state: <String, Object?>{'unlocked': false, 'entryCount': 0},
      );
    }
    final count = await gateway.countPluginEntries(caller);
    return PluginActionResult(
      state: <String, Object?>{'unlocked': true, 'entryCount': count},
    );
  }
}

class VaultEntriesListHandler extends _VaultPluginActionHandler {
  const VaultEntriesListHandler();

  @override
  String get id => 'vault.entries.list';

  @override
  Future<PluginActionResult> run(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    final entries = await _gateway.listEntries(_caller(context));
    final items = <Object?>[];
    for (final entry in entries) {
      items.add(<String, Object?>{
        'id': entry.id,
        'title': entry.title,
        'username': entry.username,
        'website': entry.website,
        'group': entry.group,
        'notes': entry.notes,
        'optionKeys': <Object?>[for (final option in entry.options) option.key],
        'options': <Object?>[
          for (final option in entry.options)
            if (!option.secret)
              <String, Object?>{'key': option.key, 'value': option.value},
        ],
        'updatedAt': entry.updatedAt.toIso8601String(),
      });
    }
    return PluginActionResult(
      state: <String, Object?>{'entries': items, 'unlocked': true},
    );
  }
}

class VaultEntryGetHandler extends _VaultPluginActionHandler {
  const VaultEntryGetHandler();

  @override
  String get id => 'vault.entry.get';

  @override
  Future<PluginActionResult> run(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    final entry = await _gateway.findEntry(
      _caller(context),
      _requireId(params),
    );
    if (entry == null) {
      throw const VaultApiException('not_found', '条目不存在');
    }
    return PluginActionResult(
      state: <String, Object?>{
        'entry': _entryJson(
          entry,
          includeSecrets: params['includeSecrets'] == true,
        ),
      },
    );
  }
}

class VaultEntrySaveHandler extends _VaultPluginActionHandler {
  const VaultEntrySaveHandler();

  @override
  String get id => 'vault.entry.save';

  @override
  Future<PluginActionResult> run(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    final saved = await _gateway.savePluginEntry(_caller(context), params);
    return PluginActionResult(
      state: <String, Object?>{
        'entry': _entryJson(saved, includeSecrets: true),
      },
      toast: '已保存到个人数据',
    );
  }
}

class VaultEntryDeleteHandler extends _VaultPluginActionHandler {
  const VaultEntryDeleteHandler();

  @override
  String get id => 'vault.entry.delete';

  @override
  Future<PluginActionResult> run(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    await _gateway.deletePluginEntry(_caller(context), _requireId(params));
    return const PluginActionResult(
      state: <String, Object?>{'deleted': true},
      toast: '已删除',
    );
  }
}

class VaultStoreGetHandler extends _VaultStoreActionHandler {
  const VaultStoreGetHandler();

  @override
  String get id => 'vault.store.get';

  @override
  Future<PluginActionResult> run(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    final key = _text(params, 'key');
    final value = await _gateway.getPluginStoreValue(_caller(context), key);
    return PluginActionResult(
      state: <String, Object?>{'found': value != null, 'value': value ?? ''},
    );
  }
}

class VaultStoreSetHandler extends _VaultStoreActionHandler {
  const VaultStoreSetHandler();

  @override
  String get id => 'vault.store.set';

  @override
  Future<PluginActionResult> run(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    final key = _text(params, 'key');
    final value = '${params['value'] ?? ''}';
    await _gateway.setPluginStoreValue(_caller(context), key, value);
    return const PluginActionResult(
      state: <String, Object?>{'saved': true},
      toast: '已保存到保险箱插件存储',
    );
  }
}

class VaultStoreDeleteHandler extends _VaultStoreActionHandler {
  const VaultStoreDeleteHandler();

  @override
  String get id => 'vault.store.delete';

  @override
  Future<PluginActionResult> run(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    final key = _text(params, 'key');
    final deleted = await _gateway.deletePluginStoreValue(
      _caller(context),
      key,
    );
    return PluginActionResult(state: <String, Object?>{'deleted': deleted});
  }
}

class VaultStoreListHandler extends _VaultStoreActionHandler {
  const VaultStoreListHandler();

  @override
  String get id => 'vault.store.list';

  @override
  Future<PluginActionResult> run(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    final List<VaultPluginStoreEntry> entries = await _gateway.listPluginStore(
      _caller(context),
    );
    return PluginActionResult(
      state: <String, Object?>{
        'unlocked': true,
        'entries': <Object?>[
          for (final entry in entries)
            <String, Object?>{
              'key': entry.key,
              'valueBytes': entry.valueBytes,
              'createdAt': entry.createdAt.toIso8601String(),
              'updatedAt': entry.updatedAt.toIso8601String(),
            },
        ],
      },
    );
  }
}

class VaultKeyGenerateHandler extends _VaultKeyActionHandler {
  const VaultKeyGenerateHandler();

  @override
  String get id => 'vault.key.generate';

  @override
  Future<PluginActionResult> run(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    final key = await _gateway.generatePluginKey(_caller(context), params);
    return PluginActionResult(
      state: <String, Object?>{'key': key.toPublicJson()},
      toast: '已生成身份依据',
    );
  }
}

class VaultKeyListHandler extends _VaultKeyActionHandler {
  const VaultKeyListHandler();

  @override
  String get id => 'vault.key.list';

  @override
  Future<PluginActionResult> run(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    final List<VaultPluginKey> list = await _gateway.listPluginKeys(
      _caller(context),
    );
    return PluginActionResult(
      state: <String, Object?>{
        'unlocked': true,
        'keys': <Object?>[for (final key in list) key.toPublicJson()],
      },
    );
  }
}

class VaultKeySignHandler extends _VaultKeyActionHandler {
  const VaultKeySignHandler();

  @override
  String get id => 'vault.key.sign';

  @override
  Future<PluginActionResult> run(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    final result = await _gateway.signPluginKey(
      _caller(context),
      id: _text(params, 'id'),
      challenge: _text(params, 'challenge'),
    );
    final key = result.key;
    return PluginActionResult(
      state: <String, Object?>{
        'id': key.id,
        'algorithm': 'Ed25519',
        'signature': result.signature,
        'publicKey': key.publicKey,
        'fingerprint': VaultPluginKeyRepository.fingerprint(key.publicKey),
        'signedAt': DateTime.now().toUtc().toIso8601String(),
      },
    );
  }
}

class VaultKeyDeleteHandler extends _VaultKeyActionHandler {
  const VaultKeyDeleteHandler();

  @override
  String get id => 'vault.key.delete';

  @override
  Future<PluginActionResult> run(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    final deleted = await _gateway.deletePluginKey(
      _caller(context),
      _text(params, 'id'),
    );
    return PluginActionResult(
      state: <String, Object?>{'deleted': deleted},
      toast: deleted ? '已删除身份依据' : null,
    );
  }
}

List<PluginActionHandler> vaultActionHandlers() {
  return const <PluginActionHandler>[
    VaultStatusHandler(),
    VaultEntriesListHandler(),
    VaultEntryGetHandler(),
    VaultEntrySaveHandler(),
    VaultEntryDeleteHandler(),
    VaultStoreGetHandler(),
    VaultStoreSetHandler(),
    VaultStoreDeleteHandler(),
    VaultStoreListHandler(),
    VaultKeyGenerateHandler(),
    VaultKeyListHandler(),
    VaultKeySignHandler(),
    VaultKeyDeleteHandler(),
  ];
}
