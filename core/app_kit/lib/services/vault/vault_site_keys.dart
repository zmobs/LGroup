import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart' as crypto;
import 'package:cryptography/cryptography.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// 一条「本机授权给某个网站」的站点密钥。
///
/// 只有公钥会离开本机：用户把 [publicKey] 粘到网站后台，网站据此验签。
/// 私钥是 32 字节种子，只存在 SQLCipher 库里，锁箱后连本进程都读不到明文。
class VaultSiteKey {
  const VaultSiteKey({
    required this.id,
    required this.name,
    required this.origin,
    required this.publicKey,
    required this.requireConfirm,
    required this.createdAt,
    this.kind = VaultSiteKeyRepository.kindWeb,
  });

  final String id;

  /// 站点显示名，例如「书单」。
  final String name;

  /// 站点前端来源，必须与浏览器发出的 `Origin` 完全一致，例如
  /// `https://book.laizutuan.com`。空串表示没配对完整，网页通道签名请求一律拒绝。
  final String origin;

  /// `web`：浏览器通道，校验 `Origin`；`app`：本机应用通道，令牌鉴权、不需要来源。
  final String kind;

  /// Ed25519 公钥（base64，32 字节原始值）。
  final String publicKey;

  /// true 时每次签名都要在本机点一次确认；false 则按站点静默签名。
  final bool requireConfirm;

  final DateTime createdAt;

  bool get isApp => kind == VaultSiteKeyRepository.kindApp;
}

/// 站点密钥的存储与签名。
///
/// 表结构见 `app_database.dart` 的 `vault_site_keys`。
class VaultSiteKeyRepository {
  VaultSiteKeyRepository(this._db);

  final Database _db;

  static final Ed25519 _ed25519 = Ed25519();

  /// 浏览器通道：必须登记 `origin` 并逐次校验。
  static const String kindWeb = 'web';

  /// 本机应用通道：令牌鉴权，允许 `origin` 为空。
  static const String kindApp = 'app';

  Future<List<VaultSiteKey>> list() async {
    final rows = await _db.query('vault_site_keys', orderBy: 'created_at ASC');
    return rows.map(_fromRow).toList();
  }

  Future<VaultSiteKey?> find(String id) async {
    final rows = await _db.query(
      'vault_site_keys',
      where: 'id = ?',
      whereArgs: [id],
      limit: 1,
    );
    return rows.isEmpty ? null : _fromRow(rows.first);
  }

  /// 新建站点并生成密钥对；返回的记录里带公钥，供界面展示与复制。
  Future<VaultSiteKey> create({
    required String name,
    required String origin,
    bool requireConfirm = true,
    String kind = kindWeb,
  }) async {
    final keyPair = await _ed25519.newKeyPair();
    final seed = await keyPair.extractPrivateKeyBytes();
    final publicKey = await keyPair.extractPublicKey();
    final normalizedKind = kind == kindApp ? kindApp : kindWeb;
    final record = VaultSiteKey(
      id: _newId(),
      name: name.trim(),
      origin: normalizedKind == kindApp ? '' : normalizeOrigin(origin),
      kind: normalizedKind,
      publicKey: base64.encode(publicKey.bytes),
      requireConfirm: requireConfirm,
      createdAt: DateTime.now(),
    );
    await _db.insert('vault_site_keys', <String, Object?>{
      'id': record.id,
      'name': record.name,
      'origin': record.origin,
      'kind': record.kind,
      'public_key': record.publicKey,
      'private_key': base64.encode(seed),
      'require_confirm': record.requireConfirm ? 1 : 0,
      'created_at': record.createdAt.millisecondsSinceEpoch,
    });
    return record;
  }

  Future<void> delete(String id) async {
    await _db.delete('vault_site_keys', where: 'id = ?', whereArgs: [id]);
  }

  /// 用站点私钥对挑战串签名（base64）。
  ///
  /// [challenge] 必须是网站每次登录新生成的随机串：签名可以被重放，防重放由
  /// 网站自行校验一次性挑战，本机不做二次去重。
  Future<String> sign({
    required String siteId,
    required String challenge,
  }) async {
    final rows = await _db.query(
      'vault_site_keys',
      columns: ['private_key'],
      where: 'id = ?',
      whereArgs: [siteId],
      limit: 1,
    );
    if (rows.isEmpty) {
      throw StateError('站点不存在：$siteId');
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
  ///
  /// 用户和网站后台核对指纹，避免粘贴时被换成别的公钥。
  static String fingerprint(String publicKeyBase64) {
    final digest = crypto.sha256.convert(base64.decode(publicKeyBase64));
    final hex = digest.bytes
        .take(16)
        .map((byte) => byte.toRadixString(16).padLeft(2, '0'))
        .join();
    return [for (var i = 0; i < hex.length; i += 4) hex.substring(i, i + 4)]
        .join(' ');
  }

  /// 统一 Origin 写法：去掉结尾斜杠、小写协议与主机。
  static String normalizeOrigin(String raw) {
    var value = raw.trim();
    if (value.isEmpty) {
      return '';
    }
    while (value.endsWith('/')) {
      value = value.substring(0, value.length - 1);
    }
    final uri = Uri.tryParse(value);
    if (uri == null || uri.host.isEmpty) {
      return value.toLowerCase();
    }
    return '${uri.scheme.toLowerCase()}://${uri.host.toLowerCase()}'
        '${uri.hasPort ? ':${uri.port}' : ''}';
  }

  static VaultSiteKey _fromRow(Map<String, Object?> row) {
    final kind = row['kind'] as String? ?? kindWeb;
    return VaultSiteKey(
      id: row['id'] as String? ?? '',
      name: row['name'] as String? ?? '',
      origin: row['origin'] as String? ?? '',
      kind: kind == kindApp ? kindApp : kindWeb,
      publicKey: row['public_key'] as String? ?? '',
      requireConfirm: (row['require_confirm'] as int? ?? 1) != 0,
      createdAt: DateTime.fromMillisecondsSinceEpoch(
        row['created_at'] as int? ?? 0,
      ),
    );
  }

  static String _newId() {
    final random = Random.secure();
    final bytes = List<int>.generate(12, (_) => random.nextInt(256));
    return base64Url.encode(bytes).replaceAll('=', '');
  }
}
