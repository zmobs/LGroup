import '../../data/password_repository.dart';
import '../../models/password_entry.dart';
import '../vault/vault_credential_scope.dart';
import '../vault/vault_plugin_keys.dart';
import '../vault/vault_plugin_store.dart';

import 'package:lgroup_plugin_engine/lgroup_plugin_engine.dart';

const String kVaultPermission = 'vault';

final class _VaultActionException implements Exception {
  const _VaultActionException(this.code, this.message);

  final String code;
  final String message;
}

abstract class _VaultActionHandler
    implements PluginActionHandler, PluginActionPermissionAware {
  const _VaultActionHandler();

  @override
  Set<String> get requiredPermissions => const <String>{kVaultPermission};

  @override
  String get id;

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
    } on _VaultActionException catch (error) {
      return PluginActionResult.failure(error.message, code: error.code);
    } catch (error) {
      return PluginActionResult.failure('保险箱操作失败：$error');
    }
  }

  Future<PluginActionResult> run(
    PluginInvocationContext context,
    Map<String, Object?> params,
  );

  PasswordRepository? get _repository =>
      VaultCredentialScope.instance.repository;

  PasswordRepository _requireRepository() {
    final repository = _repository;
    if (repository == null) {
      throw const _VaultActionException('vault_locked', '保险箱尚未解锁，请先解锁个人数据');
    }
    return repository;
  }

  Future<PasswordEntry> _ownedEntry(int id, String pluginId) async {
    final repository = _requireRepository();
    final entry = await repository.findById(id);
    if (entry == null || entry.ownerPlugin != pluginId) {
      throw const _VaultActionException('not_found', '条目不存在');
    }
    return entry;
  }

  static int _requireId(Map<String, Object?> params) {
    final raw = params['id'];
    final id = raw is int ? raw : int.tryParse('${raw ?? ''}');
    if (id == null || id <= 0) {
      throw const _VaultActionException('bad_params', '缺少合法的条目 id');
    }
    return id;
  }

  static String _text(
    Map<String, Object?> params,
    String key, [
    String? fallback,
  ]) {
    final raw = params[key];
    if (raw == null) {
      if (fallback != null) {
        return fallback;
      }
      throw _VaultActionException('bad_params', '缺少参数 $key');
    }
    return '$raw'.trim();
  }

  static List<PasswordOption>? _parseOptions(Object? raw) {
    if (raw == null) {
      return null;
    }
    if (raw is! List) {
      throw const _VaultActionException('bad_params', 'options 必须是数组');
    }
    final options = <PasswordOption>[];
    for (final item in raw) {
      if (item is! Map) {
        throw const _VaultActionException('bad_params', 'options 的每一项必须是对象');
      }
      final key = '${item['key'] ?? ''}'.trim();
      if (key.isEmpty) {
        throw const _VaultActionException('bad_params', 'options 项的 key 不能为空');
      }
      final secret = item['secret'] == true;
      final value = '${item['value'] ?? ''}';
      if (secret) {
        final issue = secretTextIssue(value);
        if (issue != null) {
          throw _VaultActionException('bad_params', issue);
        }
      }
      options.add(PasswordOption(key: key, value: value, secret: secret));
    }
    return options;
  }

  static Map<String, Object?> entryJson(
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
}

class VaultStatusHandler extends _VaultActionHandler {
  const VaultStatusHandler();

  @override
  String get id => 'vault.status';

  @override
  Future<PluginActionResult> run(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    final repository = _repository;
    if (repository == null) {
      return const PluginActionResult(
        state: <String, Object?>{'unlocked': false, 'entryCount': 0},
      );
    }
    final pluginId = context.pluginId.trim();
    final entries = await repository.list();
    var count = 0;
    for (final entry in entries) {
      if (entry.ownerPlugin == pluginId) {
        count++;
      }
    }
    return PluginActionResult(
      state: <String, Object?>{'unlocked': true, 'entryCount': count},
    );
  }
}

class VaultEntriesListHandler extends _VaultActionHandler {
  const VaultEntriesListHandler();

  @override
  String get id => 'vault.entries.list';

  @override
  Future<PluginActionResult> run(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    final repository = _requireRepository();
    final pluginId = context.pluginId.trim();
    final entries = await repository.list();
    final items = <Object?>[];
    for (final entry in entries) {
      if (entry.ownerPlugin != pluginId) {
        continue;
      }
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

class VaultEntryGetHandler extends _VaultActionHandler {
  const VaultEntryGetHandler();

  @override
  String get id => 'vault.entry.get';

  @override
  Future<PluginActionResult> run(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    final pluginId = context.pluginId.trim();
    final entry = await _ownedEntry(
      _VaultActionHandler._requireId(params),
      pluginId,
    );
    return PluginActionResult(
      state: <String, Object?>{
        'entry': _VaultActionHandler.entryJson(
          entry,
          includeSecrets: params['includeSecrets'] == true,
        ),
      },
    );
  }
}

class VaultEntrySaveHandler extends _VaultActionHandler {
  const VaultEntrySaveHandler();

  @override
  String get id => 'vault.entry.save';

  @override
  Future<PluginActionResult> run(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    final repository = _requireRepository();
    final pluginId = context.pluginId.trim();
    final now = DateTime.now();
    final options = _VaultActionHandler._parseOptions(params['options']);
    final rawId = params['id'];
    final id = rawId == null ? null : _VaultActionHandler._requireId(params);
    PasswordEntry saved;
    if (id == null) {
      final title = _VaultActionHandler._text(params, 'title');
      if (title.isEmpty) {
        throw const _VaultActionException('bad_params', 'title 不能为空');
      }
      saved = PasswordEntry(
        title: title,
        username: _VaultActionHandler._text(params, 'username', ''),
        password: '',
        notes: _VaultActionHandler._text(params, 'notes', ''),
        website: _VaultActionHandler._text(params, 'website', ''),
        group: _VaultActionHandler._text(params, 'group', ''),
        options: options ?? const <PasswordOption>[],
        ownerPlugin: pluginId,
        createdAt: now,
        updatedAt: now,
      );
      final newId = await repository.insert(saved);
      saved = saved.copyWith(id: newId);
    } else {
      final existing = await _ownedEntry(id, pluginId);
      saved = existing.copyWith(
        title: params['title'] == null
            ? existing.title
            : _VaultActionHandler._text(params, 'title'),
        username: params['username'] == null
            ? existing.username
            : _VaultActionHandler._text(params, 'username'),
        website: params['website'] == null
            ? existing.website
            : _VaultActionHandler._text(params, 'website'),
        group: params['group'] == null
            ? existing.group
            : _VaultActionHandler._text(params, 'group'),
        notes: params['notes'] == null
            ? existing.notes
            : _VaultActionHandler._text(params, 'notes'),
        options: options ?? existing.options,
        ownerPlugin: pluginId,
        updatedAt: now,
      );
      if (saved.title.trim().isEmpty) {
        throw const _VaultActionException('bad_params', 'title 不能为空');
      }
      await repository.update(saved);
    }
    return PluginActionResult(
      state: <String, Object?>{
        'entry': _VaultActionHandler.entryJson(saved, includeSecrets: true),
      },
      toast: '已保存到个人数据',
    );
  }
}

class VaultEntryDeleteHandler extends _VaultActionHandler {
  const VaultEntryDeleteHandler();

  @override
  String get id => 'vault.entry.delete';

  @override
  Future<PluginActionResult> run(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    final repository = _requireRepository();
    final pluginId = context.pluginId.trim();
    final entry = await _ownedEntry(
      _VaultActionHandler._requireId(params),
      pluginId,
    );
    await repository.delete(entry.id!);
    return const PluginActionResult(
      state: <String, Object?>{'deleted': true},
      toast: '已删除',
    );
  }
}

const String kVaultStorePermission = 'vault.store';
const String kVaultKeyPermission = 'vault.key';

/// 插件专属保险箱存储动作的公共基类：按调用插件隔离，未解锁报错。
abstract class _VaultStoreActionHandler
    implements PluginActionHandler, PluginActionPermissionAware {
  const _VaultStoreActionHandler();

  @override
  Set<String> get requiredPermissions => const <String>{kVaultStorePermission};

  @override
  String get id;

  VaultPluginStoreRepository _requireStore() {
    final database = VaultCredentialScope.instance.database;
    if (database == null) {
      throw const _VaultActionException('vault_locked', '保险箱尚未解锁，请先解锁个人数据');
    }
    return VaultPluginStoreRepository(database);
  }

  String _requirePluginId(PluginInvocationContext context) {
    final pluginId = context.pluginId.trim();
    if (pluginId.isEmpty) {
      throw const _VaultActionException('forbidden', '缺少调用插件身份');
    }
    return pluginId;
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
    try {
      return await run(context, params);
    } on _VaultActionException catch (error) {
      return PluginActionResult.failure(error.message, code: error.code);
    } on ArgumentError catch (error) {
      return PluginActionResult.failure('${error.message}', code: 'bad_params');
    } catch (error) {
      return PluginActionResult.failure('保险箱插件存储操作失败：$error');
    }
  }
}

/// 身份依据动作的公共基类：按调用插件隔离，私钥不出宿主。
abstract class _VaultKeyActionHandler
    implements PluginActionHandler, PluginActionPermissionAware {
  const _VaultKeyActionHandler();

  @override
  Set<String> get requiredPermissions => const <String>{kVaultKeyPermission};

  @override
  String get id;

  VaultPluginKeyRepository _requireKeys() {
    final database = VaultCredentialScope.instance.database;
    if (database == null) {
      throw const _VaultActionException('vault_locked', '保险箱尚未解锁，请先解锁个人数据');
    }
    return VaultPluginKeyRepository(database);
  }

  String _requirePluginId(PluginInvocationContext context) {
    final pluginId = context.pluginId.trim();
    if (pluginId.isEmpty) {
      throw const _VaultActionException('forbidden', '缺少调用插件身份');
    }
    return pluginId;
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
    try {
      return await run(context, params);
    } on _VaultActionException catch (error) {
      return PluginActionResult.failure(error.message, code: error.code);
    } on ArgumentError catch (error) {
      return PluginActionResult.failure('${error.message}', code: 'bad_params');
    } catch (error) {
      return PluginActionResult.failure('身份依据操作失败：$error');
    }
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
    final store = _requireStore();
    final pluginId = _requirePluginId(context);
    final key = _VaultActionHandler._text(params, 'key');
    final value = await store.get(pluginId, key);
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
    final store = _requireStore();
    final pluginId = _requirePluginId(context);
    final key = _VaultActionHandler._text(params, 'key');
    final value = '${params['value'] ?? ''}';
    await store.set(pluginId, key, value);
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
    final store = _requireStore();
    final pluginId = _requirePluginId(context);
    final key = _VaultActionHandler._text(params, 'key');
    final deleted = await store.delete(pluginId, key);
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
    final store = _requireStore();
    final pluginId = _requirePluginId(context);
    final entries = await store.listKeys(pluginId);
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
    final keys = _requireKeys();
    final pluginId = _requirePluginId(context);
    final key = await keys.generate(
      pluginId: pluginId,
      label: _VaultActionHandler._text(params, 'label'),
      target: _VaultActionHandler._text(params, 'target', ''),
      targetKind: _VaultActionHandler._text(params, 'targetKind', 'web'),
      requireConfirm: params['requireConfirm'] != false,
    );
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
    final keys = _requireKeys();
    final pluginId = _requirePluginId(context);
    final list = await keys.list(pluginId);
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
    const maxChallengeLength = 512;
    final keys = _requireKeys();
    final pluginId = _requirePluginId(context);
    final id = _VaultActionHandler._text(params, 'id');
    final challenge = _VaultActionHandler._text(params, 'challenge');
    if (id.isEmpty ||
        challenge.isEmpty ||
        challenge.length > maxChallengeLength) {
      throw const _VaultActionException('bad_params', '缺少合法的 id 或 challenge');
    }
    final key = await keys.find(pluginId, id);
    if (key == null) {
      throw const _VaultActionException('not_found', '身份依据不存在');
    }
    if (key.requireConfirm) {
      final approved = await VaultPluginKeyConfirmScope.confirm(key, challenge);
      if (!approved) {
        throw const _VaultActionException('denied', '本地已取消签名');
      }
    }
    final signature = await keys.sign(
      pluginId: pluginId,
      id: id,
      challenge: challenge,
    );
    return PluginActionResult(
      state: <String, Object?>{
        'id': key.id,
        'algorithm': 'Ed25519',
        'signature': signature,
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
    final keys = _requireKeys();
    final pluginId = _requirePluginId(context);
    final id = _VaultActionHandler._text(params, 'id');
    final deleted = await keys.delete(pluginId, id);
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
