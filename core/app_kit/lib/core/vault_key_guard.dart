import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

/// 由保险箱主密码派生的密钥保护层。
///
/// 与 [SecretProtector] 的 DPAPI 方案不同，这里的密文不绑定 Windows 登录
/// 账户：同一个配置文件被复制到其他账户或其他机器后，没有主密码就无法解密。
/// 代价是必须解锁保险箱才能加密或解密，锁箱后 [clear] 会丢弃派生密钥缓存。
///
/// 密文格式：`vault:v1:` + base64(nonce12 + ciphertext + tag16)，salt 随配置
/// 单独保存（salt 不是秘密）。
class VaultKeyGuard {
  VaultKeyGuard._();

  static const String prefix = 'vault:v1:';
  static const int _iterations = 120000;
  static const int _nonceLength = 12;
  static const int _macLength = 16;
  static const int _saltLength = 16;

  static String? _masterPassword;
  static final Map<String, Future<SecretKey>> _keyCache =
      <String, Future<SecretKey>>{};

  static bool get isUnlocked => _masterPassword != null;

  /// 保险箱解锁成功后调用；重复解锁会清掉旧密钥缓存。
  static void unlock(String masterPassword) {
    if (masterPassword.isEmpty) {
      return;
    }
    _masterPassword = masterPassword;
    _keyCache.clear();
  }

  /// 锁箱或退出时调用，确保派生密钥不在内存里继续可用。
  static void clear() {
    _masterPassword = null;
    _keyCache.clear();
  }

  static bool isVaultValue(String value) => value.startsWith(prefix);

  /// 生成新的随机 salt（base64）。
  static String newSalt() {
    final random = Random.secure();
    final bytes = Uint8List.fromList(
      List<int>.generate(_saltLength, (_) => random.nextInt(256)),
    );
    return base64.encode(bytes);
  }

  static Future<String> protect(
    String clear, {
    required String saltBase64,
  }) async {
    if (clear.isEmpty || isVaultValue(clear)) {
      return clear;
    }
    final key = await _deriveKey(saltBase64);
    final box = await AesGcm.with256bits().encrypt(
      utf8.encode(clear),
      secretKey: key,
    );
    final packed = <int>[...box.nonce, ...box.cipherText, ...box.mac.bytes];
    return '$prefix${base64.encode(packed)}';
  }

  static Future<String> unprotect(
    String value, {
    required String saltBase64,
  }) async {
    if (!isVaultValue(value)) {
      return value;
    }
    final Uint8List packed;
    try {
      packed = Uint8List.fromList(
        base64.decode(value.substring(prefix.length)),
      );
    } on FormatException {
      throw const FormatException('受保护密钥格式无效');
    }
    if (packed.length <= _nonceLength + _macLength) {
      throw const FormatException('受保护密钥格式无效');
    }
    final nonce = packed.sublist(0, _nonceLength);
    final macStart = packed.length - _macLength;
    final cipherText = packed.sublist(_nonceLength, macStart);
    final mac = packed.sublist(macStart);
    final key = await _deriveKey(saltBase64);
    final clear = await AesGcm.with256bits().decrypt(
      SecretBox(cipherText, nonce: nonce, mac: Mac(mac)),
      secretKey: key,
    );
    return utf8.decode(clear);
  }

  static Future<SecretKey> _deriveKey(String saltBase64) {
    final password = _masterPassword;
    if (password == null) {
      throw StateError('保险箱未解锁，无法处理受保护密钥');
    }
    return _keyCache.putIfAbsent(
      saltBase64,
      () => _derive(password, saltBase64),
    );
  }

  static Future<SecretKey> _derive(String password, String saltBase64) async {
    final pbkdf2 = Pbkdf2.hmacSha256(iterations: _iterations, bits: 256);
    final master = await pbkdf2.deriveKeyFromPassword(
      password: password,
      nonce: base64.decode(saltBase64),
    );
    final hkdf = Hkdf(hmac: Hmac.sha256(), outputLength: 32);
    return hkdf.deriveKey(
      secretKey: master,
      nonce: const [],
      info: utf8.encode('DoBuilder llm key'),
    );
  }
}
