import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart' as crypto;
import 'package:cryptography/cryptography.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// 插件名下的一条身份依据（Ed25519 密钥对）。
///
/// 只有公钥会离开宿主：插件侧的动作只返回 [publicKey]、指纹与签名，
/// 私钥是 32 字节种子，只存在 SQLCipher 的 `vault_plugin_keys` 表里，
/// 锁箱后连本进程都读不到明文。
typedef VaultPluginKeySignConfirmer = Future<bool> Function(
  VaultPluginKey key,
  String challenge,
);

/// 宿主侧「每次签名确认」回调的作用域。
///
/// 回调由桌面端在启动时注册（弹原生确认框）；未注册时一律按拒绝处理，
/// 避免插件绕过确认。
class VaultPluginKeyConfirmScope {
  VaultPluginKeyConfirmScope._();

  static VaultPluginKeySignConfirmer? _confirmer;

  static void register(VaultPluginKeySignConfirmer confirmer) {
    _confirmer = confirmer;
  }

  static void clear() {
    _confirmer = null;
  }

  static Future<bool> confirm(VaultPluginKey key, String challenge) async {
    final confirmer = _confirmer;
    if (confirmer == null) {
      return false;
    }
    return confirmer(key, challenge);
  }
}

class VaultPluginKey {
  const VaultPluginKey({
    required this.id,
    required this.pluginId,
    required this.label,
    required this.target,
    required this.targetKind,
    required this.publicKey,
    required this.requireConfirm,
    required this.createdAt,
    required this.updatedAt,
  });

  final String id;
  final String pluginId;

  /// 显示名，例如「书单」「桌面版 XX」。
  final String label;

  /// 绑定目标：网站 `域名:端口` 或本机应用标识；仅作展示与授权元数据。
  final String target;

  /// `web`（网站）或 `app`（本机桌面软件）。
  final String targetKind;

  /// Ed25519 公钥（base64，32 字节原始值）。
  final String publicKey;

  /// true 时每次签名都需要在宿主弹确认。
  final bool requireConfirm;

  final DateTime createdAt;
  final DateTime updatedAt;

  bool get isApp => targetKind == VaultPluginKeyRepository.kindApp;

  /// 供界面/动作返回的公开字段（绝不含私钥）。
  Map<String, Object?> toPublicJson() {
    return <String, Object?>{
      'id': id,
      'label': label,
      'target': target,
      'targetKind': targetKind,
      'algorithm': 'Ed25519',
      'publicKey': publicKey,
      'fingerprint': VaultPluginKeyRepository.fingerprint(publicKey),
      'requireConfirm': requireConfirm,
      'createdAt': createdAt.toIso8601String(),
      'updatedAt': updatedAt.toIso8601String(),
    };
  }
}

/// 插件名下身份依据的存储与签名。
///
/// 表结构见 `app_database.dart` 的 `vault_plugin_keys`。读写按 `pluginId`
/// 隔离，私钥不对外返回。
class VaultPluginKeyRepository {
  VaultPluginKeyRepository(this._db);

  final Database _db;

  static final Ed25519 _ed25519 = Ed25519();

  static const String kindWeb = 'web';
  static const String kindApp = 'app';

  static const int maxLabelLength = 80;
  static const int maxTargetLength = 512;

  Future<List<VaultPluginKey>> list(String pluginId) async {
    final rows = await _db.query(
      'vault_plugin_keys',
      where: 'plugin_id = ?',
      whereArgs: [pluginId],
      orderBy: 'created_at ASC',
    );
    return rows.map(_fromRow).toList();
  }

  Future<VaultPluginKey?> find(String pluginId, String id) async {
    final rows = await _db.query(
      'vault_plugin_keys',
      where: 'plugin_id = ? AND id = ?',
      whereArgs: [pluginId, id],
      limit: 1,
    );
    return rows.isEmpty ? null : _fromRow(rows.first);
  }

  /// 生成一对新的 Ed25519 密钥并保存；返回的记录不含私钥。
  Future<VaultPluginKey> generate({
    required String pluginId,
    required String label,
    String target = '',
    String targetKind = kindWeb,
    bool requireConfirm = true,
  }) async {
    final trimmedLabel = label.trim();
    if (trimmedLabel.isEmpty) {
      throw ArgumentError('label 不能为空');
    }
    if (trimmedLabel.length > maxLabelLength) {
      throw ArgumentError('label 长度不能超过 $maxLabelLength');
    }
    final trimmedTarget = target.trim();
    if (trimmedTarget.length > maxTargetLength) {
      throw ArgumentError('target 长度不能超过 $maxTargetLength');
    }
    final keyPair = await _ed25519.newKeyPair();
    final seed = await keyPair.extractPrivateKeyBytes();
    final publicKey = await keyPair.extractPublicKey();
    final now = DateTime.now();
    final normalizedKind = targetKind == kindApp ? kindApp : kindWeb;
    final record = VaultPluginKey(
      id: _newId(),
      pluginId: pluginId,
      label: trimmedLabel,
      target: trimmedTarget,
      targetKind: normalizedKind,
      publicKey: base64.encode(publicKey.bytes),
      requireConfirm: requireConfirm,
      createdAt: now,
      updatedAt: now,
    );
    await _db.insert('vault_plugin_keys', <String, Object?>{
      'id': record.id,
      'plugin_id': record.pluginId,
      'label': record.label,
      'target': record.target,
      'target_kind': record.targetKind,
      'public_key': record.publicKey,
      'private_key': base64.encode(seed),
      'require_confirm': record.requireConfirm ? 1 : 0,
      'created_at': now.millisecondsSinceEpoch,
      'updated_at': now.millisecondsSinceEpoch,
    });
    return record;
  }

  Future<bool> delete(String pluginId, String id) async {
    final count = await _db.delete(
      'vault_plugin_keys',
      where: 'plugin_id = ? AND id = ?',
      whereArgs: [pluginId, id],
    );
    return count > 0;
  }

  Future<int> deleteAll(String pluginId) {
    return _db.delete(
      'vault_plugin_keys',
      where: 'plugin_id = ?',
      whereArgs: [pluginId],
    );
  }

  /// 用插件名下某条身份依据的私钥对挑战串签名（base64）。
  Future<String> sign({
    required String pluginId,
    required String id,
    required String challenge,
  }) async {
    if (challenge.isEmpty) {
      throw ArgumentError('challenge 不能为空');
    }
    final rows = await _db.query(
      'vault_plugin_keys',
      columns: ['private_key'],
      where: 'plugin_id = ? AND id = ?',
      whereArgs: [pluginId, id],
      limit: 1,
    );
    if (rows.isEmpty) {
      throw StateError('身份依据不存在');
    }
    final seed = base64.decode(rows.first['private_key'] as String? ?? '');
    final keyPair = await _ed25519.newKeyPairFromSeed(seed);
    final signature = await _ed25519.sign(
      utf8.encode(challenge),
      keyPair: keyPair,
    );
    return base64.encode(signature.bytes);
  }

  /// 公钥指纹：sha256(公钥) 的前 16 字节，按 4 位一组展示。
  static String fingerprint(String publicKeyBase64) {
    final digest = crypto.sha256.convert(base64.decode(publicKeyBase64));
    final hex = digest.bytes
        .take(16)
        .map((byte) => byte.toRadixString(16).padLeft(2, '0'))
        .join();
    return [for (var i = 0; i < hex.length; i += 4) hex.substring(i, i + 4)]
        .join(' ');
  }

  static VaultPluginKey _fromRow(Map<String, Object?> row) {
    final kind = row['target_kind'] as String? ?? kindWeb;
    return VaultPluginKey(
      id: row['id'] as String? ?? '',
      pluginId: row['plugin_id'] as String? ?? '',
      label: row['label'] as String? ?? '',
      target: row['target'] as String? ?? '',
      targetKind: kind == kindApp ? kindApp : kindWeb,
      publicKey: row['public_key'] as String? ?? '',
      requireConfirm: (row['require_confirm'] as int? ?? 1) != 0,
      createdAt: DateTime.fromMillisecondsSinceEpoch(
        row['created_at'] as int? ?? 0,
      ),
      updatedAt: DateTime.fromMillisecondsSinceEpoch(
        row['updated_at'] as int? ?? 0,
      ),
    );
  }

  static String _newId() {
    final random = Random.secure();
    final bytes = List<int>.generate(12, (_) => random.nextInt(256));
    return base64Url.encode(bytes).replaceAll('=', '');
  }
}
