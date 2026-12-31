import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:cryptography/cryptography.dart';
import 'package:path/path.dart' as p;

/// 可选加密备份业务错误。
class HubBackupException implements Exception {
  const HubBackupException(
    this.code,
    this.message, {
    this.statusCode,
    this.details,
  });

  final String code;
  final String message;
  final int? statusCode;
  final Map<String, dynamic>? details;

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

  /// 从备份主密钥派生独立的附件备份子密钥（HMAC-SHA256 域分离）；
  /// 子密钥只在本机内存派生，不落盘也不上传，主密钥丢失则附件不可解。
  static List<int> deriveAttachmentKey(List<int> backupKey) {
    _validateKey(backupKey);
    return crypto.Hmac(
      crypto.sha256,
      backupKey,
    ).convert(utf8.encode('hub-backup-attachment-key-v1')).bytes;
  }

  /// 附件备份条目 AAD：绑定类型（manifest/chunk）、sha256 与序号/版本。
  static List<int> attachmentAadFor({
    required String sha256,
    required String kind,
    required int rev,
  }) => utf8.encode('hub-backup-attachment-v1|$kind|$sha256|$rev');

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

/// 备份密钥文件的保护方式。
enum HubBackupKeyProtection {
  /// 兼容旧格式：明文 base64 密钥，非 Windows 收紧为 0600（默认）。
  file,

  /// Windows DPAPI（当前用户）包裹密钥；其它平台不可用。
  dpapi,

  /// 口令派生密钥（PBKDF2-HMAC-SHA256 + AES-256-GCM）包裹密钥；跨平台可用。
  passphrase,
}

/// 可替换的 OS 密钥保护实现（默认使用 Windows DPAPI）。
abstract interface class HubBackupKeyProtector {
  Future<String> protect(List<int> key);

  Future<List<int>> unprotect(String payload);
}

/// Windows DPAPI 保护（通过 PowerShell ProtectedData，当前用户作用域）。
///
/// 不依赖 Flutter/宿主进程；非 Windows 调用时明确报错。
class HubBackupDpapiProtector implements HubBackupKeyProtector {
  const HubBackupDpapiProtector({this.entropy = 'hub-backup-key-v1'});

  final String entropy;

  static bool get isSupported => Platform.isWindows;

  @override
  Future<String> protect(List<int> key) async {
    _ensureSupported();
    final output = await _run('Protect', base64Encode(key));
    return 'dpapi:v1:$output';
  }

  @override
  Future<List<int>> unprotect(String payload) async {
    _ensureSupported();
    if (!payload.startsWith('dpapi:v1:')) {
      throw const HubBackupException('bad_key', 'DPAPI 密钥载荷前缀非法');
    }
    final output = await _run('Unprotect', payload.substring(9));
    try {
      final decoded = base64Decode(output);
      if (decoded.length != HubBackupCrypto.keyBytes) {
        throw const HubBackupException('bad_key', 'DPAPI 解出的备份密钥长度非法');
      }
      return decoded;
    } on HubBackupException {
      rethrow;
    } on Object catch (error) {
      throw HubBackupException('bad_key', 'DPAPI 密钥载荷不是合法 base64：$error');
    }
  }

  void _ensureSupported() {
    if (!isSupported) {
      throw const HubBackupException(
        'key_protection_unavailable',
        'DPAPI 密钥保护仅支持 Windows；其它平台请使用 file（0600）或口令保护',
      );
    }
  }

  Future<String> _run(String method, String input) async {
    final script =
        '''
Add-Type -AssemblyName System.Security
\$bytes = [Convert]::FromBase64String(\$env:HUB_BACKUP_DPAPI_INPUT)
\$entropy = [Text.Encoding]::UTF8.GetBytes('${entropy.replaceAll("'", "''")}')
\$out = [System.Security.Cryptography.ProtectedData]::$method(\$bytes, \$entropy, [System.Security.Cryptography.DataProtectionScope]::CurrentUser)
[Convert]::ToBase64String(\$out)
''';
    final ProcessResult result;
    try {
      result = await Process.run(
        'powershell',
        <String>['-NoProfile', '-NonInteractive', '-Command', script],
        environment: <String, String>{'HUB_BACKUP_DPAPI_INPUT': input},
      );
    } on Object catch (error) {
      throw HubBackupException('bad_key', '调用 DPAPI 失败：$error');
    }
    if (result.exitCode != 0) {
      final detail = '${result.stderr}'.trim();
      throw HubBackupException(
        'bad_key',
        'DPAPI 操作失败（退出码 ${result.exitCode}）${detail.isEmpty ? '' : '：$detail'}',
      );
    }
    final output = '${result.stdout}'.trim();
    if (output.isEmpty) {
      throw const HubBackupException('bad_key', 'DPAPI 未返回结果');
    }
    return output;
  }
}

/// 备份密钥本地凭据文件（`<数据目录>/hub/backup.key.json`）。
///
/// 兼容旧版明文密钥文件（`version=1`）；默认仍写旧格式（非 Windows 0600），
/// 可选启用 Windows DPAPI 或口令加密（`version=2`）。文件损坏时报错而不是覆盖
/// 旧密钥，避免已有密文备份全部不可解。
class HubBackupKeyStore {
  HubBackupKeyStore(
    this.file, {
    this.protection = HubBackupKeyProtection.file,
    String? passphrase,
    HubBackupKeyProtector? protector,
  }) : _passphrase = passphrase,
       _protector = protector ?? const HubBackupDpapiProtector();

  final File file;
  final HubBackupKeyProtection protection;
  final String? _passphrase;
  final HubBackupKeyProtector _protector;

  static const int _passphraseIterations = 120000;
  static const int _maxPassphraseIterations = 2000000;
  static final AesGcm _passphraseCipher = AesGcm.with256bits();
  static final Random _passphraseRandom = Random.secure();

  Future<List<int>> loadOrCreate() async {
    if (await file.exists()) {
      final key = await read();
      if (protection != HubBackupKeyProtection.file) {
        final stored = await _storedProtection();
        if (stored != protection.name) {
          await save(key);
        }
      }
      return key;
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
      final version = map['version'];
      final List<int> key;
      if (version == null || version == 1) {
        key = _decodeLegacyKey(map);
      } else if (version == 2) {
        key = await _decodeProtectedKey(map);
      } else {
        throw HubBackupException('bad_key', '备份密钥文件版本不支持：$version');
      }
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
    final Map<String, dynamic> payload;
    switch (protection) {
      case HubBackupKeyProtection.file:
        payload = <String, dynamic>{
          'version': 1,
          'keyId': HubBackupCrypto.keyIdOf(key),
          'key': base64Encode(key),
        };
      case HubBackupKeyProtection.dpapi:
        final protected = await _protector.protect(key);
        payload = <String, dynamic>{
          'version': 2,
          'keyId': HubBackupCrypto.keyIdOf(key),
          'protection': 'dpapi',
          'payload': protected,
        };
      case HubBackupKeyProtection.passphrase:
        final passphrase = _requirePassphrase();
        final salt = _randomBytes(16);
        final nonce = _randomBytes(12);
        final derived = await _derivePassphraseKey(
          passphrase,
          salt,
          _passphraseIterations,
        );
        final box = await _passphraseCipher.encrypt(
          key,
          secretKey: derived,
          nonce: nonce,
          aad: utf8.encode('hub-backup-key-v2'),
        );
        final blob = <int>[...nonce, ...box.cipherText, ...box.mac.bytes];
        payload = <String, dynamic>{
          'version': 2,
          'keyId': HubBackupCrypto.keyIdOf(key),
          'protection': 'passphrase',
          'kdf': 'pbkdf2-hmac-sha256',
          'iterations': _passphraseIterations,
          'salt': base64Encode(salt),
          'payload': base64Encode(blob),
        };
    }
    await file.parent.create(recursive: true);
    final tmp = File(
      p.join(
        file.parent.path,
        '.backup-key.${DateTime.now().microsecondsSinceEpoch}.tmp',
      ),
    );
    await tmp.writeAsString(jsonEncode(payload), flush: true);
    if (!Platform.isWindows) {
      await _tightenFileMode(tmp.path);
    }
    if (await file.exists()) {
      await file.delete();
    }
    await tmp.rename(file.path);
  }

  List<int> _decodeLegacyKey(Map<String, dynamic> map) {
    final raw = map['key'];
    if (raw is! String || raw.trim().isEmpty) {
      throw const HubBackupException('bad_key', '备份密钥文件缺少 key 字段');
    }
    return base64Decode(raw);
  }

  Future<List<int>> _decodeProtectedKey(Map<String, dynamic> map) async {
    final scheme = '${map['protection'] ?? ''}'.trim();
    final payload = '${map['payload'] ?? ''}'.trim();
    if (payload.isEmpty) {
      throw const HubBackupException('bad_key', '备份密钥文件缺少 payload 字段');
    }
    switch (scheme) {
      case 'dpapi':
        return _protector.unprotect(payload);
      case 'passphrase':
        final passphrase = _requirePassphrase();
        final kdf = '${map['kdf'] ?? ''}'.trim();
        if (kdf.isNotEmpty && kdf != 'pbkdf2-hmac-sha256') {
          throw HubBackupException('bad_key', '备份密钥口令 KDF 不支持：$kdf');
        }
        final iterationsRaw = map['iterations'];
        final iterations = iterationsRaw is int
            ? iterationsRaw
            : int.tryParse('${iterationsRaw ?? ''}');
        if (iterations == null ||
            iterations < 1 ||
            iterations > _maxPassphraseIterations) {
          throw const HubBackupException('bad_key', '备份密钥口令迭代次数非法');
        }
        final List<int> salt;
        final List<int> blob;
        try {
          salt = base64Decode('${map['salt'] ?? ''}');
          blob = base64Decode(payload);
        } on Object catch (error) {
          throw HubBackupException('bad_key', '备份密钥口令载荷不是合法 base64：$error');
        }
        if (salt.length < 8 ||
            blob.length <
                HubBackupCrypto.nonceBytes + HubBackupCrypto.macBytes) {
          throw const HubBackupException('bad_key', '备份密钥口令载荷损坏');
        }
        final derived = await _derivePassphraseKey(
          passphrase,
          salt,
          iterations,
        );
        final nonce = blob.sublist(0, HubBackupCrypto.nonceBytes);
        final macStart = blob.length - HubBackupCrypto.macBytes;
        final cipherText = blob.sublist(HubBackupCrypto.nonceBytes, macStart);
        final mac = blob.sublist(macStart);
        try {
          final clear = await _passphraseCipher.decrypt(
            SecretBox(cipherText, nonce: nonce, mac: Mac(mac)),
            secretKey: derived,
            aad: utf8.encode('hub-backup-key-v2'),
          );
          return Uint8List.fromList(clear);
        } on Object {
          throw const HubBackupException(
            'bad_key',
            '无法解开口令保护的备份密钥（口令错误或文件被篡改）',
          );
        }
      default:
        throw HubBackupException('bad_key', '备份密钥保护方式不支持：$scheme');
    }
  }

  String _requirePassphrase() {
    final passphrase = _passphrase;
    if (passphrase == null || passphrase.isEmpty) {
      throw const HubBackupException(
        'bad_key',
        '备份密钥受口令保护，请提供口令（--backup-key-passphrase 或环境变量 LGROUP_HUB_BACKUP_KEY_PASSPHRASE）',
      );
    }
    return passphrase;
  }

  Future<SecretKey> _derivePassphraseKey(
    String passphrase,
    List<int> salt,
    int iterations,
  ) {
    final pbkdf2 = Pbkdf2(
      macAlgorithm: Hmac.sha256(),
      iterations: iterations,
      bits: HubBackupCrypto.keyBytes * 8,
    );
    return pbkdf2.deriveKey(
      secretKey: SecretKey(utf8.encode(passphrase)),
      nonce: salt,
    );
  }

  Future<String?> _storedProtection() async {
    try {
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is! Map) {
        return null;
      }
      final version = decoded['version'];
      if (version == null || version == 1) {
        return HubBackupKeyProtection.file.name;
      }
      return '${decoded['protection'] ?? ''}'.trim();
    } on Object {
      return null;
    }
  }

  static List<int> _randomBytes(int length) {
    final out = Uint8List(length);
    for (var i = 0; i < out.length; i++) {
      out[i] = _passphraseRandom.nextInt(256);
    }
    return out;
  }

  static Future<void> _tightenFileMode(String path) async {
    try {
      await Process.run('chmod', <String>['600', path]);
    } on Object {
      // 权限收紧失败不阻断保存，目录仍在用户数据目录下。
    }
  }
}
