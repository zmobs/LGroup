import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../../core/app_logger.dart';
import '../../data/password_repository.dart';
import '../../models/password_entry.dart';
import 'vault_credential_scope.dart';
import 'vault_plugin_keys.dart';
import 'vault_plugin_store.dart';

/// 对外访问保险箱的调用方类型。
enum VaultCallerKind { plugin, satellite, cli }

/// 调用方身份。
///
/// 专属空间由身份推导（[ownerKey]），接口参数里不允许传归属字段，避免越权。
/// 插件与分身只能访问各自专属空间；[cli] 是用户明确授权后的本机 CLI 适配层。
class VaultCaller {
  const VaultCaller._(this.kind, this.id);

  factory VaultCaller.plugin(String pluginId) {
    final trimmed = pluginId.trim();
    if (trimmed.isEmpty) {
      throw ArgumentError('缺少插件身份');
    }
    return VaultCaller._(VaultCallerKind.plugin, trimmed);
  }

  factory VaultCaller.satellite(String terminalId) {
    final trimmed = terminalId.trim();
    if (trimmed.isEmpty) {
      throw ArgumentError('缺少分身终端身份');
    }
    return VaultCaller._(VaultCallerKind.satellite, trimmed);
  }

  factory VaultCaller.cli([String label = 'cli']) {
    final trimmed = label.trim();
    return VaultCaller._(
      VaultCallerKind.cli,
      trimmed.isEmpty ? 'cli' : trimmed,
    );
  }

  final VaultCallerKind kind;
  final String id;

  /// 专属空间归属键；用户级 CLI 授权为 null。
  String? get ownerKey => switch (kind) {
    VaultCallerKind.plugin => id,
    VaultCallerKind.satellite => 'satellite:$id',
    VaultCallerKind.cli => null,
  };

  String get label => switch (kind) {
    VaultCallerKind.plugin => 'plugin:$id',
    VaultCallerKind.satellite => 'satellite:$id',
    VaultCallerKind.cli => 'cli:$id',
  };
}

/// 保险箱内部 API 的统一错误；适配层按 `code` 映射到各自协议。
class VaultApiException implements Exception {
  const VaultApiException(this.code, this.message);

  final String code;
  final String message;

  @override
  String toString() => message;
}

/// 身份依据签名结果：只含公钥与签名，绝不返回私钥。
class VaultPluginSignature {
  const VaultPluginSignature({required this.key, required this.signature});

  final VaultPluginKey key;
  final String signature;
}

/// 保险箱内部 API：插件、分身与 CLI 适配层的唯一入口。
///
/// 所有解锁判断、空间隔离、参数校验、确认与审计都在这里完成；插件动作、
/// 分身写入、本机 CLI 与 keypass 只做协议适配，不直连仓库。
class VaultGateway {
  VaultGateway({
    PasswordRepository? Function()? repositoryProvider,
    Database? Function()? databaseProvider,
  }) : _repositoryProvider =
           repositoryProvider ??
           (() => VaultCredentialScope.instance.repository),
       _databaseProvider =
           databaseProvider ?? (() => VaultCredentialScope.instance.database);

  VaultGateway._default() : this();

  static final VaultGateway instance = VaultGateway._default();

  final PasswordRepository? Function() _repositoryProvider;
  final Database? Function() _databaseProvider;

  bool get isUnlocked => _repositoryProvider() != null;

  PasswordRepository _repository() {
    final repository = _repositoryProvider();
    if (repository == null) {
      throw const VaultApiException('vault_locked', '保险箱尚未解锁，请先解锁个人数据');
    }
    return repository;
  }

  Database _database() {
    final database = _databaseProvider();
    if (database == null) {
      throw const VaultApiException('vault_locked', '保险箱尚未解锁，请先解锁个人数据');
    }
    return database;
  }

  String _requirePlugin(VaultCaller caller) {
    if (caller.kind != VaultCallerKind.plugin) {
      throw const VaultApiException('forbidden', '仅插件专属空间可调用该操作');
    }
    return caller.id;
  }

  String _requireSatellite(VaultCaller caller) {
    if (caller.kind != VaultCallerKind.satellite) {
      throw const VaultApiException('forbidden', '仅分身专属空间可调用该操作');
    }
    return caller.ownerKey!;
  }

  void _requireCli(VaultCaller caller) {
    if (caller.kind != VaultCallerKind.cli) {
      throw const VaultApiException('forbidden', '仅用户授权的本机 CLI 可调用该操作');
    }
  }

  void _audit(
    VaultCaller caller,
    String op, {
    String result = 'ok',
    String detail = '',
  }) {
    // 审计只记调用方、操作与结果，不记任何凭据内容。
    AppLogger.instance.info(
      'VaultGateway',
      'caller=${caller.label} op=$op result=$result'
          '${detail.isEmpty ? '' : ' $detail'}',
    );
  }

  // --------------------------------------------------------------- 条目查询

  /// 插件专属空间内的条目数量。
  Future<int> countPluginEntries(VaultCaller caller) async {
    final pluginId = _requirePlugin(caller);
    final repository = _repository();
    final entries = await repository.list();
    var count = 0;
    for (final entry in entries) {
      if (entry.ownerPlugin == pluginId) {
        count++;
      }
    }
    _audit(caller, 'entries.count', detail: 'count=$count');
    return count;
  }

  /// 列出可见条目：插件/分身只返回自己空间内的条目；用户级 CLI 可列全部。
  ///
  /// 分身目前只有新增能力，不提供列表读取。
  Future<List<PasswordEntry>> listEntries(
    VaultCaller caller, {
    String query = '',
  }) async {
    if (caller.kind == VaultCallerKind.satellite) {
      throw const VaultApiException('forbidden', '分身专属空间不支持读取操作');
    }
    final repository = _repository();
    final entries = await repository.list(query: query);
    final scoped = caller.kind == VaultCallerKind.plugin
        ? entries
              .where((entry) => entry.ownerPlugin == caller.ownerKey)
              .toList()
        : entries;
    _audit(caller, 'entries.list', detail: 'count=${scoped.length}');
    return scoped;
  }

  /// 按 id 读取条目；插件只能看到自己空间内的条目，其他一律视为不存在。
  Future<PasswordEntry?> findEntry(VaultCaller caller, int id) async {
    if (caller.kind == VaultCallerKind.satellite) {
      throw const VaultApiException('forbidden', '分身专属空间不支持读取操作');
    }
    final repository = _repository();
    final entry = await repository.findById(id);
    if (entry == null) {
      _audit(caller, 'entries.get', result: 'not_found', detail: 'id=$id');
      return null;
    }
    if (caller.kind == VaultCallerKind.plugin &&
        entry.ownerPlugin != caller.ownerKey) {
      _audit(caller, 'entries.get', result: 'not_found', detail: 'id=$id');
      return null;
    }
    _audit(caller, 'entries.get', detail: 'id=$id');
    return entry;
  }

  // --------------------------------------------------------------- 条目写入

  /// 插件新增或更新自己空间内的条目；归属由调用方身份决定。
  Future<PasswordEntry> savePluginEntry(
    VaultCaller caller,
    Map<String, Object?> args,
  ) async {
    final pluginId = _requirePlugin(caller);
    final repository = _repository();
    final now = DateTime.now();
    final options = _parsePluginOptions(args['options']);
    final rawId = args['id'];
    final id = rawId == null ? null : _requireEntryId(rawId);
    PasswordEntry saved;
    if (id == null) {
      final title = _pluginText(args, 'title');
      if (title.isEmpty) {
        throw const VaultApiException('bad_params', 'title 不能为空');
      }
      saved = PasswordEntry(
        title: title,
        username: _pluginText(args, 'username', ''),
        password: '',
        notes: _pluginText(args, 'notes', ''),
        website: _pluginText(args, 'website', ''),
        group: _pluginText(args, 'group', ''),
        options: options ?? const <PasswordOption>[],
        ownerPlugin: pluginId,
        createdAt: now,
        updatedAt: now,
      );
      final newId = await repository.insert(saved);
      saved = saved.copyWith(id: newId);
      _audit(caller, 'entries.create', detail: 'id=$newId');
    } else {
      final existing = await _ownedEntry(repository, pluginId, id);
      saved = existing.copyWith(
        title: args['title'] == null
            ? existing.title
            : _pluginText(args, 'title'),
        username: args['username'] == null
            ? existing.username
            : _pluginText(args, 'username'),
        website: args['website'] == null
            ? existing.website
            : _pluginText(args, 'website'),
        group: args['group'] == null
            ? existing.group
            : _pluginText(args, 'group'),
        notes: args['notes'] == null
            ? existing.notes
            : _pluginText(args, 'notes'),
        options: options ?? existing.options,
        ownerPlugin: pluginId,
        updatedAt: now,
      );
      if (saved.title.trim().isEmpty) {
        throw const VaultApiException('bad_params', 'title 不能为空');
      }
      await repository.update(saved);
      _audit(caller, 'entries.update', detail: 'id=$id');
    }
    return saved;
  }

  /// 删除插件自己空间内的条目；其他空间的条目视为不存在。
  Future<bool> deletePluginEntry(VaultCaller caller, int id) async {
    final pluginId = _requirePlugin(caller);
    final repository = _repository();
    final existing = await _ownedEntry(repository, pluginId, id);
    await repository.delete(existing.id!);
    _audit(caller, 'entries.delete', detail: 'id=$id');
    return true;
  }

  /// 分身向自己的专属空间新增条目；只允许新增、不返回秘密值。
  ///
  /// [approve] 在参数校验通过后、写库前调用；未提供或返回 false 一律拒绝。
  Future<PasswordEntry> createSatelliteEntry(
    VaultCaller caller,
    Map<String, Object?> args, {
    Future<bool> Function(PasswordEntry entry)? approve,
  }) async {
    final ownerKey = _requireSatellite(caller);
    final repository = _repository();
    final title = _rawString(args, 'title').trim();
    if (title.isEmpty) {
      throw const VaultApiException('invalid_arguments', 'title 不能为空');
    }
    final options = _parseSatelliteOptions(args['options']);
    final now = DateTime.now();
    final entry = PasswordEntry(
      title: title,
      username: _rawString(args, 'username'),
      password: _rawString(args, 'password'),
      notes: _rawString(args, 'notes'),
      website: _rawString(args, 'website').trim(),
      group: _rawString(args, 'group').trim(),
      options: options ?? const <PasswordOption>[],
      ownerPlugin: ownerKey,
      createdAt: now,
      updatedAt: now,
    );
    final approved = approve == null ? false : await approve(entry);
    if (!approved) {
      throw const VaultApiException('denied', '用户拒绝写入保险箱');
    }
    final id = await repository.insert(entry);
    _audit(caller, 'entries.create', detail: 'id=$id');
    return entry.copyWith(id: id);
  }

  /// 用户级 CLI 新增条目（归属用户，不进入任何插件/分身专属空间）。
  Future<int> addCliEntry(VaultCaller caller, PasswordEntry entry) async {
    _requireCli(caller);
    final repository = _repository();
    final userEntry = entry.ownerPlugin.isEmpty
        ? entry
        : PasswordEntry(
            id: entry.id,
            title: entry.title,
            username: entry.username,
            password: entry.password,
            notes: entry.notes,
            phone: entry.phone,
            email: entry.email,
            website: entry.website,
            group: entry.group,
            options: entry.options,
            ownerPlugin: '',
            createdAt: entry.createdAt,
            updatedAt: entry.updatedAt,
          );
    final id = await repository.insert(userEntry);
    _audit(caller, 'entries.create', detail: 'id=$id');
    return id;
  }

  /// 用户级 CLI 更新条目（保留原归属）。
  Future<void> updateCliEntry(VaultCaller caller, PasswordEntry entry) async {
    _requireCli(caller);
    final repository = _repository();
    final id = entry.id;
    if (id == null) {
      throw const VaultApiException('not_found', '凭据不存在');
    }
    final existing = await repository.findById(id);
    if (existing == null) {
      throw VaultApiException('not_found', '凭据不存在：$id');
    }
    await repository.update(entry);
    _audit(caller, 'entries.update', detail: 'id=$id');
  }

  /// 用户级 CLI 删除条目。
  Future<void> deleteCliEntry(VaultCaller caller, int id) async {
    _requireCli(caller);
    final repository = _repository();
    final existing = await repository.findById(id);
    if (existing == null) {
      throw VaultApiException('not_found', '凭据不存在：$id');
    }
    await repository.delete(id);
    _audit(caller, 'entries.delete', detail: 'id=$id');
  }

  // ------------------------------------------------------------- CLI 只读项

  /// keypass 只读读取 `cliReadable` 的字段；密码等内置字段永不返回。
  Future<PasswordOption?> readCliReadableOption(
    VaultCaller caller, {
    required int entryId,
    required String key,
    required bool allowSecret,
  }) async {
    _requireCli(caller);
    final repository = _repository();
    final entry = await repository.findById(entryId);
    if (entry == null) {
      _audit(caller, 'cli.read', result: 'not_found', detail: 'entry=$entryId');
      return null;
    }
    PasswordOption? matched;
    for (final option in entry.options) {
      if (option.key == key) {
        matched = option;
        break;
      }
    }
    if (matched == null ||
        !matched.cliReadable ||
        (matched.secret && !allowSecret)) {
      _audit(caller, 'cli.read', result: 'not_found', detail: 'entry=$entryId');
      return null;
    }
    _audit(
      caller,
      'cli.read',
      detail: 'entry=$entryId secret=${matched.secret}',
    );
    return matched;
  }

  // --------------------------------------------------------------- 插件存储

  Future<String?> getPluginStoreValue(VaultCaller caller, String key) async {
    final pluginId = _requirePlugin(caller);
    final store = VaultPluginStoreRepository(_database());
    final value = await store.get(pluginId, key);
    _audit(caller, 'store.get', result: value == null ? 'missing' : 'ok');
    return value;
  }

  Future<void> setPluginStoreValue(
    VaultCaller caller,
    String key,
    String value,
  ) async {
    final pluginId = _requirePlugin(caller);
    final store = VaultPluginStoreRepository(_database());
    await store.set(pluginId, key, value);
    _audit(caller, 'store.set');
  }

  Future<bool> deletePluginStoreValue(VaultCaller caller, String key) async {
    final pluginId = _requirePlugin(caller);
    final store = VaultPluginStoreRepository(_database());
    final deleted = await store.delete(pluginId, key);
    _audit(caller, 'store.delete', result: deleted ? 'ok' : 'missing');
    return deleted;
  }

  Future<List<VaultPluginStoreEntry>> listPluginStore(
    VaultCaller caller,
  ) async {
    final pluginId = _requirePlugin(caller);
    final store = VaultPluginStoreRepository(_database());
    final entries = await store.listKeys(pluginId);
    _audit(caller, 'store.list', detail: 'count=${entries.length}');
    return entries;
  }

  // ------------------------------------------------------------- 身份依据

  Future<VaultPluginKey> generatePluginKey(
    VaultCaller caller,
    Map<String, Object?> args,
  ) async {
    final pluginId = _requirePlugin(caller);
    final keys = VaultPluginKeyRepository(_database());
    try {
      final key = await keys.generate(
        pluginId: pluginId,
        label: _pluginText(args, 'label'),
        target: _pluginText(args, 'target', ''),
        targetKind: _pluginText(args, 'targetKind', 'web'),
        requireConfirm: args['requireConfirm'] != false,
      );
      _audit(caller, 'key.generate', detail: 'id=${key.id}');
      return key;
    } on ArgumentError catch (error) {
      throw VaultApiException('bad_params', '${error.message}');
    }
  }

  Future<List<VaultPluginKey>> listPluginKeys(VaultCaller caller) async {
    final pluginId = _requirePlugin(caller);
    final keys = VaultPluginKeyRepository(_database());
    final list = await keys.list(pluginId);
    _audit(caller, 'key.list', detail: 'count=${list.length}');
    return list;
  }

  Future<VaultPluginSignature> signPluginKey(
    VaultCaller caller, {
    required String id,
    required String challenge,
  }) async {
    const maxChallengeLength = 512;
    final pluginId = _requirePlugin(caller);
    if (id.isEmpty ||
        challenge.isEmpty ||
        challenge.length > maxChallengeLength) {
      throw const VaultApiException('bad_params', '缺少合法的 id 或 challenge');
    }
    final keys = VaultPluginKeyRepository(_database());
    final key = await keys.find(pluginId, id);
    if (key == null) {
      _audit(caller, 'key.sign', result: 'not_found', detail: 'id=$id');
      throw const VaultApiException('not_found', '身份依据不存在');
    }
    if (key.requireConfirm) {
      final approved = await VaultPluginKeyConfirmScope.confirm(key, challenge);
      if (!approved) {
        _audit(caller, 'key.sign', result: 'denied', detail: 'id=$id');
        throw const VaultApiException('denied', '本地已取消签名');
      }
    }
    try {
      final signature = await keys.sign(
        pluginId: pluginId,
        id: id,
        challenge: challenge,
      );
      _audit(caller, 'key.sign', detail: 'id=$id');
      return VaultPluginSignature(key: key, signature: signature);
    } on ArgumentError catch (error) {
      throw VaultApiException('bad_params', '${error.message}');
    }
  }

  Future<bool> deletePluginKey(VaultCaller caller, String id) async {
    final pluginId = _requirePlugin(caller);
    final keys = VaultPluginKeyRepository(_database());
    final deleted = await keys.delete(pluginId, id);
    _audit(caller, 'key.delete', result: deleted ? 'ok' : 'missing');
    return deleted;
  }

  // ----------------------------------------------------------------- 私有

  Future<PasswordEntry> _ownedEntry(
    PasswordRepository repository,
    String pluginId,
    int id,
  ) async {
    final entry = await repository.findById(id);
    if (entry == null || entry.ownerPlugin != pluginId) {
      throw const VaultApiException('not_found', '条目不存在');
    }
    return entry;
  }

  static int _requireEntryId(Object raw) {
    final id = raw is int ? raw : int.tryParse('$raw');
    if (id == null || id <= 0) {
      throw const VaultApiException('bad_params', '缺少合法的条目 id');
    }
    return id;
  }

  static String _pluginText(
    Map<String, Object?> args,
    String key, [
    String? fallback,
  ]) {
    final raw = args[key];
    if (raw == null) {
      if (fallback != null) {
        return fallback;
      }
      throw VaultApiException('bad_params', '缺少参数 $key');
    }
    return '$raw'.trim();
  }

  static String _rawString(Map<String, Object?> args, String key) {
    final value = args[key];
    return value is String ? value : '';
  }

  static List<PasswordOption>? _parsePluginOptions(Object? raw) {
    if (raw == null) {
      return null;
    }
    if (raw is! List) {
      throw const VaultApiException('bad_params', 'options 必须是数组');
    }
    final options = <PasswordOption>[];
    for (final item in raw) {
      if (item is! Map) {
        throw const VaultApiException('bad_params', 'options 的每一项必须是对象');
      }
      final key = '${item['key'] ?? ''}'.trim();
      if (key.isEmpty) {
        throw const VaultApiException('bad_params', 'options 项的 key 不能为空');
      }
      final secret = item['secret'] == true;
      final value = '${item['value'] ?? ''}';
      if (secret) {
        final issue = secretTextIssue(value);
        if (issue != null) {
          throw VaultApiException('bad_params', issue);
        }
      }
      options.add(PasswordOption(key: key, value: value, secret: secret));
    }
    return options;
  }

  static List<PasswordOption>? _parseSatelliteOptions(Object? raw) {
    if (raw == null) {
      return const <PasswordOption>[];
    }
    if (raw is! List) {
      throw const VaultApiException('invalid_arguments', 'options 必须是数组');
    }
    final options = <PasswordOption>[];
    for (final item in raw) {
      if (item is! Map) {
        throw const VaultApiException('invalid_arguments', 'options 每项必须是对象');
      }
      if (item.containsKey('cliReadable')) {
        throw const VaultApiException(
          'invalid_arguments',
          '分身不允许设置 cliReadable',
        );
      }
      final key = _rawString(Map<String, Object?>.from(item), 'key').trim();
      final value = _rawString(Map<String, Object?>.from(item), 'value');
      if (key.isEmpty) {
        throw const VaultApiException('invalid_arguments', 'options.key 不能为空');
      }
      final secret = item['secret'] == true;
      final normalized = secret ? normalizeSecretText(value) : value;
      if (secret) {
        final issue = secretTextIssue(normalized);
        if (issue != null) {
          throw VaultApiException('invalid_arguments', issue);
        }
      }
      options.add(PasswordOption(key: key, value: normalized, secret: secret));
    }
    return options;
  }
}
