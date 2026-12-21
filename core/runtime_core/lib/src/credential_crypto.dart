import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

/// 凭据读取失败（缺少口令、口令错误或文件损坏）。
class CredentialException implements Exception {
  const CredentialException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// 凭据文件的口令加密：PBKDF2-HMAC-SHA256 派生密钥 + AES-256-GCM 认证加密。
///
/// Linux 没有钥匙串，`SecretProtector` 在该平台是明文。这里给无头 Agent
/// 单独做一层 envelope 加密，口令由 systemd 凭据或环境变量注入。
class CredentialCipher {
  CredentialCipher({
    AesGcm? algorithm,
    KdfAlgorithm? kdf,
    this.iterations = defaultIterations,
  }) : _aes = algorithm ?? Cryptography.instance.aesGcm(),
       _kdf =
           kdf ??
           Pbkdf2(
             macAlgorithm: Hmac.sha256(),
             iterations: iterations,
             bits: 256,
           );

  static const int defaultIterations = 210000;
  final int iterations;
  static const int _saltLength = 16;
  static const String _version = '1';
  static const String _kdfName = 'pbkdf2-hmac-sha256';

  /// 本机密钥 envelope 的 kdf 名：密钥来自实例目录的 `credentials.key`。
  ///
  /// 这不等于「同用户不可读」——密钥和密文在同一目录；它的作用是避免
  /// 只拷走 `credentials.json`（备份、误发文件、日志附件）就泄露 Token，
  /// 并让默认落盘不是明文。需要更强保护时仍应使用口令（PBKDF2）方案。
  static const String localKeyKdfName = 'local-key';

  /// 本机密钥长度（AES-256）。
  static const int keyLength = 32;

  final AesGcm _aes;
  final KdfAlgorithm _kdf;

  /// 把 Token 加密成可落盘的 JSON envelope。
  Future<String> encrypt(String token, String passphrase) async {
    if (passphrase.isEmpty) {
      throw ArgumentError.value(passphrase, 'passphrase', '口令不能为空');
    }
    final salt = _randomBytes(_saltLength);
    final key = await _deriveKey(passphrase, salt, iterations);
    final box = await _aes.encrypt(utf8.encode(token.trim()), secretKey: key);
    return jsonEncode(<String, dynamic>{
      'version': _version,
      'kdf': _kdfName,
      'iterations': iterations,
      'salt': base64Encode(salt),
      'box': base64Encode(box.concatenation()),
    });
  }

  /// 解开 envelope。格式错误、口令错误或版本不支持都会抛 [FormatException]。
  Future<String> decrypt(String envelope, String passphrase) async {
    Object? decoded;
    try {
      decoded = jsonDecode(envelope);
    } on FormatException {
      throw const FormatException('凭据文件不是有效 JSON');
    }
    if (decoded is! Map) {
      throw const FormatException('凭据文件格式无法识别');
    }
    final map = Map<String, dynamic>.from(decoded);
    if (map['version'] != _version || map['kdf'] != _kdfName) {
      throw const FormatException('凭据文件版本不支持');
    }
    final iterations = map['iterations'];
    if (iterations is! num ||
        iterations.toInt() < 100000 ||
        iterations.toInt() > 5000000) {
      throw const FormatException('凭据文件的迭代次数无效');
    }
    final salt = _decodeBase64(map['salt'], 'salt');
    final boxBytes = _decodeBase64(map['box'], 'box');
    final key = await _deriveKey(passphrase, salt, iterations.toInt());
    final box = SecretBox.fromConcatenation(
      boxBytes,
      nonceLength: _aes.nonceLength,
      macLength: _aes.macAlgorithm.macLength,
    );
    try {
      final clear = await _aes.decrypt(box, secretKey: key);
      return utf8.decode(clear);
    } catch (_) {
      throw const FormatException('凭据口令错误或文件已损坏');
    }
  }

  /// 用实例目录的本机密钥加密（无口令路径的默认方案）。
  Future<String> encryptWithKey(String token, List<int> key) async {
    if (key.length != keyLength) {
      throw ArgumentError.value(key, 'key', '本机密钥必须是 $keyLength 字节');
    }
    final box = await _aes.encrypt(
      utf8.encode(token.trim()),
      secretKey: SecretKey(key),
    );
    return jsonEncode(<String, dynamic>{
      'version': _version,
      'kdf': localKeyKdfName,
      'box': base64Encode(box.concatenation()),
    });
  }

  /// 用实例目录的本机密钥解密；格式或密钥不匹配时抛 [FormatException]。
  Future<String> decryptWithKey(String envelope, List<int> key) async {
    if (key.length != keyLength) {
      throw ArgumentError.value(key, 'key', '本机密钥必须是 $keyLength 字节');
    }
    final map = _decodeEnvelope(envelope);
    if (map['kdf'] != localKeyKdfName) {
      throw const FormatException('凭据不是本机密钥格式');
    }
    final boxBytes = _decodeBase64(map['box'], 'box');
    final box = SecretBox.fromConcatenation(
      boxBytes,
      nonceLength: _aes.nonceLength,
      macLength: _aes.macAlgorithm.macLength,
    );
    try {
      final clear = await _aes.decrypt(box, secretKey: SecretKey(key));
      return utf8.decode(clear);
    } catch (_) {
      throw const FormatException('本机凭据密钥不匹配或文件已损坏');
    }
  }

  /// 读取 envelope 的 kdf 名；不是 envelope/版本不支持时返回 null。
  static String? envelopeKdf(String value) {
    final trimmed = value.trim();
    if (!trimmed.startsWith('{')) {
      return null;
    }
    try {
      final decoded = jsonDecode(trimmed);
      if (decoded is! Map || decoded['version'] != _version) {
        return null;
      }
      final kdf = decoded['kdf'];
      return kdf is String ? kdf : null;
    } on FormatException {
      return null;
    }
  }

  /// 生成一个本机密钥。
  static List<int> generateKey() {
    final random = Random.secure();
    return List<int>.generate(keyLength, (_) => random.nextInt(256));
  }

  Map<String, dynamic> _decodeEnvelope(String envelope) {
    Object? decoded;
    try {
      decoded = jsonDecode(envelope);
    } on FormatException {
      throw const FormatException('凭据文件不是有效 JSON');
    }
    if (decoded is! Map) {
      throw const FormatException('凭据文件格式无法识别');
    }
    final map = Map<String, dynamic>.from(decoded);
    if (map['version'] != _version) {
      throw const FormatException('凭据文件版本不支持');
    }
    return map;
  }

  /// 判断文件内容是否为加密 envelope；否则按历史明文处理。
  static bool isEnvelope(String value) {
    final trimmed = value.trim();
    if (!trimmed.startsWith('{')) {
      return false;
    }
    try {
      final decoded = jsonDecode(trimmed);
      return decoded is Map && decoded['version'] == _version;
    } on FormatException {
      return false;
    }
  }

  Future<SecretKey> _deriveKey(
    String passphrase,
    List<int> salt, [
    int iterations = defaultIterations,
  ]) async {
    final kdf = iterations == this.iterations
        ? _kdf
        : Pbkdf2(
            macAlgorithm: Hmac.sha256(),
            iterations: iterations,
            bits: 256,
          );
    return kdf.deriveKey(
      secretKey: SecretKey(utf8.encode(passphrase)),
      nonce: salt,
    );
  }

  Uint8List _decodeBase64(Object? value, String field) {
    if (value is! String) {
      throw FormatException('凭据文件缺少 $field');
    }
    try {
      return base64.decode(value);
    } on FormatException {
      throw FormatException('凭据文件的 $field 不是有效 Base64');
    }
  }

  List<int> _randomBytes(int length) =>
      List<int>.generate(length, (_) => Random.secure().nextInt(256));
}
