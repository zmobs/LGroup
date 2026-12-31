import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:cryptography/cryptography.dart';
import 'package:path/path.dart' as p;

/// 可选加密备份业务错误。
class HubBackupException implements Exception {
  const HubBackupException(this.code, this.message, {this.statusCode});

  final String code;
  final String message;
  final int? statusCode;

  @override
  String toString() =>
      'HubBackupException($code${statusCode != null ? '/$statusCode' : ''}): '
      '$message';
}

/// Hub 本地加密备份的端侧 AEAD 原语（AES-256-GCM）。
///
/// 每个逻辑行（entity / entity_id / op / rev）单独加密，密文格式为
/// `nonce(12) || ciphertext || mac(16)`，AAD 绑定实体、主键、操作与版本，
/// 防跨行替换/重放。密钥只存本地凭据文件，明文与密钥都不上传云端。
abstract final class HubBackupCrypto {
  static const int keyBytes = 32;
  static const int nonceBytes = 12;
  static const int macBytes = 16;
  static final AesGcm _cipher = AesGcm.with256bits();
  static final Random _random = Random.secure();

  static List<int> generateKey() {
    final key = Uint8List(keyBytes);
    for (var i = 0; i < key.length; i++) {
      key[i] = _random.nextInt(256);
    }
    return key;
  }

  /// 短密钥指纹，只用于诊断，不可反推密钥。
  static String keyIdOf(List<int> key) {
    final digest = crypto.sha256.convert(key).bytes;
    return digest
        .take(8)
        .map((byte) => byte.toRadixString(16).padLeft(2, '0'))
        .join();
  }

  static List<int> aadFor({
    required String entity,
    required String entityId,
    required String op,
    required int rev,
  }) => utf8.encode('hub-backup-v1|$entity|$entityId|$op|$rev');

  static Future<Uint8List> encryptItem({
    required List<int> plaintext,
    required List<int> key,
    required List<int> aad,
  }) async {
    _validateKey(key);
    final nonce = _randomNonce();
    final box = await _cipher.encrypt(
      plaintext,
      secretKey: SecretKey(key),
      nonce: nonce,
      aad: aad,
    );
    final out = BytesBuilder(copy: false)
      ..add(nonce)
      ..add(box.cipherText)
      ..add(box.mac.bytes);
    return out.takeBytes();
  }

  static Future<Uint8List> decryptItem({
    required List<int> ciphertext,
    required List<int> key,
    required List<int> aad,
  }) async {
    _validateKey(key);
    if (ciphertext.length < nonceBytes + macBytes) {
      throw const HubBackupException('bad_container', '备份密文块过短');
    }
    final data = ciphertext is Uint8List
        ? ciphertext
        : Uint8List.fromList(ciphertext);
    final nonce = data.sublist(0, nonceBytes);
    final macStart = data.length - macBytes;
    final cipherText = data.sublist(nonceBytes, macStart);
    final mac = data.sublist(macStart);
    try {
      return Uint8List.fromList(
        await _cipher.decrypt(
          SecretBox(cipherText, nonce: nonce, mac: Mac(mac)),
          secretKey: SecretKey(key),
          aad: aad,
        ),
      );
    } on Object {
      throw const HubBackupException('decrypt_failed', '备份密文认证失败（密钥错误或数据被篡改）');
    }
  }

  static void _validateKey(List<int> key) {
    if (key.length != keyBytes) {
      throw HubBackupException('invalid_args', '备份密钥必须是 $keyBytes 字节');
    }
  }

  static Uint8List _randomNonce() {
    final nonce = Uint8List(nonceBytes);
    for (var i = 0; i < nonce.length; i++) {
      nonce[i] = _random.nextInt(256);
    }
    return nonce;
  }
}

/// 备份密钥本地凭据文件（`<数据目录>/hub/backup.key.json`）。
///
/// 与设备身份密钥同模式：纯 Dart 基准实现，非 Windows 收紧为 0600；
/// 生产宿主可迁到 OS 凭据仓/DPAPI/Keychain。文件损坏时报错而不是覆盖旧密钥，
/// 避免已有密文备份全部不可解。
class HubBackupKeyStore {
  HubBackupKeyStore(this.file);

  final File file;

  Future<List<int>> loadOrCreate() async {
    if (await file.exists()) {
      return read();
    }
    final key = HubBackupCrypto.generateKey();
    await save(key);
    return key;
  }

  Future<List<int>> read() async {
    final Object? decoded;
    try {
      decoded = jsonDecode(await file.readAsString());
    } on Object catch (error) {
      throw HubBackupException('bad_key', '备份密钥文件无法读取或不是合法 JSON：$error');
    }
    if (decoded is! Map) {
      throw const HubBackupException('bad_key', '备份密钥文件不是 JSON 对象');
    }
    final map = Map<String, dynamic>.from(decoded);
    try {
      final key = base64Decode('${map['key'] ?? ''}');
      if (key.length != HubBackupCrypto.keyBytes) {
        throw const HubBackupException('bad_key', '备份密钥长度非法');
      }
      final storedKeyId = map['keyId'];
      final actualKeyId = HubBackupCrypto.keyIdOf(key);
      if (storedKeyId is String &&
          storedKeyId.isNotEmpty &&
          storedKeyId != actualKeyId) {
        throw const HubBackupException('bad_key', '备份密钥指纹与密钥不一致');
      }
      return key;
    } on HubBackupException {
      rethrow;
    } on Object catch (error) {
      throw HubBackupException('bad_key', '备份密钥文件字段非法：$error');
    }
  }

  Future<void> save(List<int> key) async {
    if (key.length != HubBackupCrypto.keyBytes) {
      throw HubBackupException(
        'invalid_args',
        '备份密钥必须是 ${HubBackupCrypto.keyBytes} 字节',
      );
    }
    final payload = <String, dynamic>{
      'version': 1,
      'keyId': HubBackupCrypto.keyIdOf(key),
      'key': base64Encode(key),
    };
    await file.parent.create(recursive: true);
    final tmp = File(
      p.join(
        file.parent.path,
        '.backup-key.${DateTime.now().microsecondsSinceEpoch}.tmp',
      ),
    );
    await tmp.writeAsString(jsonEncode(payload), flush: true);
    if (!Platform.isWindows) {
      try {
        await Process.run('chmod', <String>['600', tmp.path]);
      } on Object {
        // 权限收紧失败不阻断保存，目录仍在用户数据目录下。
      }
    }
    if (await file.exists()) {
      await file.delete();
    }
    await tmp.rename(file.path);
  }
}
