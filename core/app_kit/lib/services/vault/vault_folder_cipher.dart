import 'dart:convert';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

/// 托管文件夹的文件级加密，与备份密钥做域分离。
///
/// 密钥：PBKDF2(主密码 + 文件夹 salt) → HKDF(info 带文件夹 id) → AES-256-GCM。
/// 每次写入使用新的随机 nonce，文件格式为：
/// `DBVF1` + nonce(12) + ciphertext + tag(16)。
class VaultFolderCipher {
  VaultFolderCipher(
    this._password, {
    required this.folderId,
    required Uint8List salt,
    this.iterations = 120000,
  }) : _salt = Uint8List.fromList(salt);

  static const List<int> magic = [0x44, 0x42, 0x56, 0x46, 0x31];
  static const int nonceLength = 12;
  static const int macLength = 16;

  final String _password;
  final String folderId;
  final Uint8List _salt;
  final int iterations;

  Future<SecretKey>? _keyFuture;

  static bool isEncryptedFile(List<int> bytes) {
    if (bytes.length < magic.length) {
      return false;
    }
    for (var index = 0; index < magic.length; index++) {
      if (bytes[index] != magic[index]) {
        return false;
      }
    }
    return true;
  }

  Future<Uint8List> encrypt(Uint8List clearBytes) async {
    final key = await _key();
    final secretBox = await AesGcm.with256bits().encrypt(
      clearBytes,
      secretKey: key,
    );
    final builder = BytesBuilder(copy: false)
      ..add(magic)
      ..add(secretBox.nonce)
      ..add(secretBox.cipherText)
      ..add(secretBox.mac.bytes);
    return builder.takeBytes();
  }

  Future<Uint8List> decrypt(Uint8List encryptedBytes) async {
    if (!isEncryptedFile(encryptedBytes)) {
      throw const FormatException('不是 DoBuilder 托管文件夹文件');
    }
    final nonceStart = magic.length;
    final nonceEnd = nonceStart + nonceLength;
    if (encryptedBytes.length < nonceEnd + macLength) {
      throw const FormatException('托管文件夹文件格式无效');
    }
    final nonce = encryptedBytes.sublist(nonceStart, nonceEnd);
    final macStart = encryptedBytes.length - macLength;
    if (macStart <= nonceEnd) {
      throw const FormatException('托管文件夹文件格式无效');
    }
    final cipherText = encryptedBytes.sublist(nonceEnd, macStart);
    final mac = encryptedBytes.sublist(macStart);

    final key = await _key();
    final clear = await AesGcm.with256bits().decrypt(
      SecretBox(cipherText, nonce: nonce, mac: Mac(mac)),
      secretKey: key,
    );
    return Uint8List.fromList(clear);
  }

  void dispose() {
    _keyFuture = null;
  }

  Future<SecretKey> _key() {
    return _keyFuture ??= _deriveKey();
  }

  Future<SecretKey> _deriveKey() async {
    final pbkdf2 = Pbkdf2.hmacSha256(iterations: iterations, bits: 256);
    final master = await pbkdf2.deriveKeyFromPassword(
      password: _password,
      nonce: _salt,
    );
    final hkdf = Hkdf(hmac: Hmac.sha256(), outputLength: 32);
    return hkdf.deriveKey(
      secretKey: master,
      nonce: const [],
      info: utf8.encode('DoBuilder vault folder $folderId'),
    );
  }
}
