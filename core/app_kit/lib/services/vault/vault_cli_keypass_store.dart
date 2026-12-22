import 'dart:convert';
import 'dart:io';

import 'package:dobuilder_vault_access_core/vault_access_core.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../../core/app_logger.dart';
import '../../core/atomic_file.dart';

class VaultCliKeypassException implements Exception {
  const VaultCliKeypassException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// 一条本机 CLI 访问口令。明文只在签发时返回一次，文件里只存 SHA-256。
class VaultKeypass {
  const VaultKeypass({
    required this.id,
    required this.label,
    required this.hash,
    required this.createdAt,
    required this.expiresAt,
    required this.allowSecret,
    required this.secretReads,
    required this.secretReadLimit,
    required this.shares,
    this.revokedAt,
    this.lastUsedAt,
  });

  final String id;
  final String label;
  final String hash;
  final DateTime createdAt;
  final DateTime expiresAt;
  final bool allowSecret;
  final int secretReads;
  final int secretReadLimit;

  /// 签发时绑定的字段；读取只能按这些 shareId 进行。
  final List<VaultShare> shares;
  final DateTime? revokedAt;
  final DateTime? lastUsedAt;

  bool get isRevoked => revokedAt != null;

  bool isExpired(DateTime now) => !expiresAt.isAfter(now);

  bool isActive(DateTime now) => !isRevoked && !isExpired(now);

  int remainingSecretReads(DateTime now) {
    if (!isActive(now) || !allowSecret) {
      return 0;
    }
    final remaining = secretReadLimit - secretReads;
    return remaining < 0 ? 0 : remaining;
  }

  VaultKeypass copyWith({
    String? label,
    DateTime? revokedAt,
    int? secretReads,
    DateTime? lastUsedAt,
  }) {
    return VaultKeypass(
      id: id,
      label: label ?? this.label,
      hash: hash,
      createdAt: createdAt,
      expiresAt: expiresAt,
      allowSecret: allowSecret,
      secretReads: secretReads ?? this.secretReads,
      secretReadLimit: secretReadLimit,
      shares: shares,
      revokedAt: revokedAt ?? this.revokedAt,
      lastUsedAt: lastUsedAt ?? this.lastUsedAt,
    );
  }

  Map<String, Object?> toJson() {
    return <String, Object?>{
      'id': id,
      'label': label,
      'hash': hash,
      'createdAt': createdAt.millisecondsSinceEpoch,
      'expiresAt': expiresAt.millisecondsSinceEpoch,
      'revokedAt': revokedAt?.millisecondsSinceEpoch,
      'allowSecret': allowSecret,
      'secretReads': secretReads,
      'secretReadLimit': secretReadLimit,
      'shares': <Object?>[for (final share in shares) share.toJson()],
      'lastUsedAt': lastUsedAt?.millisecondsSinceEpoch,
    };
  }

  factory VaultKeypass.fromJson(Map<String, Object?> json) {
    int? time(Object? value) => value is int ? value : null;
    return VaultKeypass(
      id: json['id'] as String? ?? '',
      label: json['label'] as String? ?? '',
      hash: json['hash'] as String? ?? '',
      createdAt: DateTime.fromMillisecondsSinceEpoch(
        time(json['createdAt']) ?? 0,
      ),
      expiresAt: DateTime.fromMillisecondsSinceEpoch(
        time(json['expiresAt']) ?? 0,
      ),
      revokedAt: switch (time(json['revokedAt'])) {
        final int value => DateTime.fromMillisecondsSinceEpoch(value),
        _ => null,
      },
      allowSecret: json['allowSecret'] == true,
      secretReads: time(json['secretReads']) ?? 0,
      secretReadLimit: time(json['secretReadLimit']) ?? 0,
      shares: <VaultShare>[
        if (json['shares'] is List)
          for (final item in json['shares']! as List)
            if (item is Map) VaultShare.fromJson(item.cast<String, Object?>()),
      ],
      lastUsedAt: switch (time(json['lastUsedAt'])) {
        final int value => DateTime.fromMillisecondsSinceEpoch(value),
        _ => null,
      },
    );
  }
}

class IssuedVaultKeypass {
  const IssuedVaultKeypass({required this.record, required this.plaintext});

  final VaultKeypass record;

  /// 只在生成时出现一次，不落盘。
  final String plaintext;
}

/// keypass 存储：`<数据目录>/vault/cli_access.json`。
///
/// 文件里只有哈希；旧版 `external_access.json` 的令牌不迁移、不读取。
class VaultCliKeypassStore extends ChangeNotifier {
  VaultCliKeypassStore();

  static final VaultCliKeypassStore instance = VaultCliKeypassStore();

  static const String _fileName = 'cli_access.json';
  static const String _keypassDirName = 'keypasses';
  static const int _version = 1;

  File? _file;
  Directory? _keypassDirectory;
  bool _enabled = false;
  List<VaultKeypass> _keypasses = const <VaultKeypass>[];

  bool get isReady => _file != null;

  bool get enabled => _enabled;

  File? get file => _file;

  List<VaultKeypass> get keypasses =>
      List<VaultKeypass>.unmodifiable(_keypasses);

  Future<void> init(Directory dataDirectory) async {
    try {
      final directory = Directory(p.join(dataDirectory.path, 'vault'));
      await directory.create(recursive: true);
      final file = File(p.join(directory.path, _fileName));
      _file = file;
      _keypassDirectory = Directory(p.join(directory.path, _keypassDirName));
      _enabled = false;
      _keypasses = const <VaultKeypass>[];
      if (await file.exists()) {
        final raw = await file.readAsString();
        if (raw.trim().isNotEmpty) {
          _apply(jsonDecode(raw));
        }
      }
      notifyListeners();
    } on Object catch (error, stackTrace) {
      _file = null;
      _keypassDirectory = null;
      _enabled = false;
      _keypasses = const <VaultKeypass>[];
      AppLogger.instance.warn(
        'VaultCli',
        '读取 keypass 配置失败，按关闭处理',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }

  void _apply(Object? decoded) {
    if (decoded is! Map) {
      return;
    }
    final map = decoded.cast<String, Object?>();
    _enabled = map['enabled'] == true;
    final raw = map['keypasses'];
    if (raw is! List) {
      return;
    }
    _keypasses = <VaultKeypass>[
      for (final item in raw)
        if (item is Map) VaultKeypass.fromJson(item.cast<String, Object?>()),
    ];
  }

  Future<void> setEnabled(bool enabled) async {
    if (_enabled == enabled) {
      return;
    }
    _enabled = enabled;
    notifyListeners();
    await _persist();
    AppLogger.instance.info('VaultCli', '本机 CLI 访问${enabled ? '开启' : '关闭'}');
  }

  Future<IssuedVaultKeypass> issue({
    required String label,
    required Duration ttl,
    required bool allowSecret,
    required List<VaultShare> shares,
  }) async {
    final normalizedLabel = label.trim();
    if (normalizedLabel.isEmpty) {
      throw const VaultCliKeypassException('请填写 keypass 名称');
    }
    if (shares.isEmpty) {
      throw const VaultCliKeypassException('没有可分享的字段：请先在密码凭据里开启「允许本机 CLI 读取」');
    }
    if (!allowSecret && shares.any((share) => share.secret)) {
      throw const VaultCliKeypassException('密钥项需要开启「允许读取密钥项」后才能分享');
    }
    final plaintext = generateVaultKeypass();
    final now = DateTime.now();
    final effectiveTtl = allowSecret ? vaultSecretKeypassTtl : _clampTtl(ttl);
    final hash = hashVaultKeypass(plaintext);
    final record = VaultKeypass(
      id: hash.substring(0, 12),
      label: normalizedLabel,
      hash: hash,
      createdAt: now,
      expiresAt: now.add(effectiveTtl),
      allowSecret: allowSecret,
      secretReads: 0,
      secretReadLimit: allowSecret ? vaultSecretReadLimit : 0,
      shares: List<VaultShare>.unmodifiable(shares),
    );
    final previous = _keypasses;
    _keypasses = <VaultKeypass>[record, ...previous];
    try {
      await _persist();
    } on Object {
      _keypasses = previous;
      rethrow;
    }
    notifyListeners();
    AppLogger.instance.info(
      'VaultCli',
      '生成 keypass ${record.id}（secret=${record.allowSecret}）',
    );
    return IssuedVaultKeypass(record: record, plaintext: plaintext);
  }

  /// 把 keypass 明文写到 `<数据目录>/vault/keypasses/<id>.keypass`，返回文件。
  ///
  /// 写入后 UI 只复制引用这个文件的命令，避免把明文塞进聊天上下文。
  Future<File> saveKeypassFile(IssuedVaultKeypass issued) async {
    final directory = _keypassDirectory;
    if (directory == null) {
      throw const VaultCliKeypassException('keypass 存储尚未初始化');
    }
    await directory.create(recursive: true);
    final file = File(p.join(directory.path, '${issued.record.id}.keypass'));
    await file.writeAsString(issued.plaintext, flush: true);
    if (!Platform.isWindows) {
      await Process.run('chmod', <String>['600', file.path]);
    }
    return file;
  }

  /// 删除某个 keypass 的本地明文文件；文件不存在时静默返回。
  Future<void> deleteKeypassFile(String id) async {
    final directory = _keypassDirectory;
    if (directory == null) {
      return;
    }
    final file = File(p.join(directory.path, '$id.keypass'));
    try {
      if (await file.exists()) {
        await file.delete();
      }
    } on FileSystemException catch (error, stackTrace) {
      AppLogger.instance.warn(
        'VaultCli',
        '删除 keypass 文件失败',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }

  Future<void> revoke(String id) async {
    final now = DateTime.now();
    var found = false;
    _keypasses = <VaultKeypass>[
      for (final item in _keypasses)
        if (item.id == id)
          () {
            found = true;
            return item.copyWith(revokedAt: now);
          }()
        else
          item,
    ];
    if (!found) {
      return;
    }
    await _persist();
    await deleteKeypassFile(id);
    notifyListeners();
    AppLogger.instance.info('VaultCli', '撤销 keypass $id');
  }

  /// 校验 keypass；返回 active 记录，失败时抛稳定错误码。
  VaultKeypass validate(String token) {
    if (!isVaultKeypassFormat(token)) {
      throw const VaultAccessException('keypass_invalid', 'keypass 格式不正确');
    }
    final hash = hashVaultKeypass(token);
    VaultKeypass? matched;
    for (final item in _keypasses) {
      if (constantTimeEquals(item.hash, hash)) {
        matched = item;
        break;
      }
    }
    if (matched == null) {
      throw const VaultAccessException('keypass_invalid', 'keypass 不存在');
    }
    final now = DateTime.now();
    if (matched.isRevoked) {
      throw const VaultAccessException('keypass_revoked', 'keypass 已被撤销');
    }
    if (matched.isExpired(now)) {
      throw const VaultAccessException('keypass_expired', 'keypass 已过期');
    }
    return matched;
  }

  /// 记录一次成功读取，并返回更新后的记录。
  Future<VaultKeypass> noteRead(
    VaultKeypass record, {
    required bool secret,
  }) async {
    if (secret && record.secretReads >= record.secretReadLimit) {
      throw const VaultAccessException(
        'secret_limit_reached',
        '这个 keypass 的 secret 读取次数已用完',
      );
    }
    final updated = record.copyWith(
      secretReads: secret ? record.secretReads + 1 : record.secretReads,
      lastUsedAt: DateTime.now(),
    );
    _keypasses = <VaultKeypass>[
      for (final item in _keypasses)
        if (item.id == updated.id) updated else item,
    ];
    try {
      await _persist();
    } on Object catch (error, stackTrace) {
      // 计数落盘失败不阻断本次读取，但必须留痕。
      AppLogger.instance.warn(
        'VaultCli',
        '更新 keypass 使用记录失败',
        error: error,
        stackTrace: stackTrace,
      );
    }
    // 让首页提示条与分享列表里的剩余次数立即刷新。
    notifyListeners();
    return updated;
  }

  Future<void> _persist() async {
    final file = _file;
    if (file == null) {
      throw const VaultCliKeypassException('keypass 存储尚未初始化');
    }
    await writeStringAtomically(
      file,
      jsonEncode(<String, Object?>{
        'version': _version,
        'enabled': _enabled,
        'keypasses': <Object?>[for (final item in _keypasses) item.toJson()],
      }),
    );
  }

  static Duration _clampTtl(Duration ttl) {
    if (ttl <= Duration.zero) {
      return vaultDefaultKeypassTtl;
    }
    if (ttl > vaultMaxKeypassTtl) {
      return vaultMaxKeypassTtl;
    }
    return ttl;
  }
}
