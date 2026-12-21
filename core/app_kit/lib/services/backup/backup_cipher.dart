import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

/// 日记与日记附件的文件加密。
///
/// 密钥分两层：
///
/// 1. 主密钥 = PBKDF2(主密码, 安装盐)，同一安装只派生一次；
/// 2. 文件密钥 = HKDF(主密钥, 日期)，所以同一天的文件共用一个密钥，
///    但每天不同。日期不是秘密，安全性仍然来自主密码。
///
/// 密文文件头保存盐值、日期和随机 nonce，因此单个文件即可解密，
/// 换台机器 clone 时不需要额外的本地状态。
class BackupCipher {
  BackupCipher(this._password, {this.iterations = 120000});

  /// `DBB2`：第二版文件格式（按日期派生密钥）。
  static const List<int> _magic = [0x44, 0x42, 0x42, 0x32];
  static const int saltLength = 16;
  static const int _macLength = 16;
  static const int _maxDateLength = 32;

  final String _password;
  final int iterations;

  final Map<String, SecretKey> _masterKeys = {};
  final Map<String, SecretKey> _fileKeys = {};

  static Uint8List generateSalt() {
    final random = Random.secure();
    return Uint8List.fromList(
      List<int>.generate(saltLength, (_) => random.nextInt(256)),
    );
  }

  static bool isEncryptedFile(List<int> bytes) {
    if (bytes.length < _magic.length) {
      return false;
    }
    for (var index = 0; index < _magic.length; index++) {
      if (bytes[index] != _magic[index]) {
        return false;
      }
    }
    return true;
  }

  /// 加密一篇日记或一个附件。
  ///
  /// [dateKey] 必须是 `YYYY-MM-DD`，它决定文件密钥，
  /// 也写入文件头，恢复时无需额外信息。
  Future<Uint8List> encryptForDate(
    Uint8List clearBytes, {
    required String dateKey,
    required Uint8List installSalt,
  }) async {
    final dateBytes = utf8.encode(dateKey);
    if (dateBytes.length > _maxDateLength) {
      throw ArgumentError.value(dateKey, 'dateKey', 'date key is too long');
    }

    final key = await _fileKey(installSalt, dateKey);
    final secretBox = await AesGcm.with256bits().encrypt(
      clearBytes,
      secretKey: key,
    );

    final builder = BytesBuilder(copy: false)
      ..add(_magic)
      ..addByte(installSalt.length)
      ..add(installSalt)
      ..addByte(dateBytes.length)
      ..add(dateBytes)
      ..addByte(secretBox.nonce.length)
      ..add(secretBox.nonce)
      ..add(secretBox.cipherText)
      ..add(secretBox.mac.bytes);
    return builder.takeBytes();
  }

  /// 解密由 [encryptForDate] 生成的文件。
  Future<Uint8List> decryptFile(Uint8List encryptedBytes) async {
    if (!isEncryptedFile(encryptedBytes)) {
      throw const FormatException('不是 DoBuilder 备份文件');
    }

    var offset = _magic.length;
    if (offset >= encryptedBytes.length) {
      throw const FormatException('备份文件格式无效');
    }
    final saltSize = encryptedBytes[offset++];
    if (saltSize == 0 || encryptedBytes.length < offset + saltSize + 1) {
      throw const FormatException('备份文件格式无效');
    }
    final salt = Uint8List.fromList(
      encryptedBytes.sublist(offset, offset + saltSize),
    );
    offset += saltSize;

    final dateSize = encryptedBytes[offset++];
    if (dateSize == 0 ||
        dateSize > _maxDateLength ||
        encryptedBytes.length < offset + dateSize + 1) {
      throw const FormatException('备份文件格式无效');
    }
    final dateKey = utf8.decode(
      encryptedBytes.sublist(offset, offset + dateSize),
      allowMalformed: true,
    );
    offset += dateSize;

    final nonceSize = encryptedBytes[offset++];
    if (nonceSize == 0 ||
        encryptedBytes.length < offset + nonceSize + _macLength) {
      throw const FormatException('备份文件格式无效');
    }
    final nonce = encryptedBytes.sublist(offset, offset + nonceSize);
    offset += nonceSize;

    final macStart = encryptedBytes.length - _macLength;
    final cipherText = encryptedBytes.sublist(offset, macStart);
    final mac = encryptedBytes.sublist(macStart);

    final key = await _fileKey(salt, dateKey);
    final clear = await AesGcm.with256bits().decrypt(
      SecretBox(cipherText, nonce: nonce, mac: Mac(mac)),
      secretKey: key,
    );
    return Uint8List.fromList(clear);
  }

  void clearCache() {
    _masterKeys.clear();
    _fileKeys.clear();
  }

  Future<SecretKey> _fileKey(Uint8List installSalt, String dateKey) async {
    final cacheKey = '${base64Encode(installSalt)}|$dateKey';
    final cached = _fileKeys[cacheKey];
    if (cached != null) {
      return cached;
    }

    final master = await _masterKey(installSalt);
    final hkdf = Hkdf(hmac: Hmac.sha256(), outputLength: 32);
    final key = await hkdf.deriveKey(
      secretKey: master,
      nonce: const [],
      info: utf8.encode('DoBuilder diary $dateKey'),
    );
    _fileKeys[cacheKey] = key;
    return key;
  }

  Future<SecretKey> _masterKey(Uint8List installSalt) async {
    final cacheKey = base64Encode(installSalt);
    final cached = _masterKeys[cacheKey];
    if (cached != null) {
      return cached;
    }

    final pbkdf2 = Pbkdf2.hmacSha256(iterations: iterations, bits: 256);
    final key = await pbkdf2.deriveKeyFromPassword(
      password: _password,
      nonce: installSalt,
    );
    _masterKeys[cacheKey] = key;
    return key;
  }
}
