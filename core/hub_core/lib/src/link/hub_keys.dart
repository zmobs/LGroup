import 'dart:convert';
import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:path/path.dart' as p;

/// 终端长期设备密钥（Ed25519 签名 + X25519 密钥协商），私钥只存本地凭据文件。
class HubIdentityKeys {
  HubIdentityKeys._({
    required this.signingKeyPair,
    required this.agreementKeyPair,
    required this.signingPublicKey,
    required this.agreementPublicKey,
    required this.keyId,
  });

  final SimpleKeyPair signingKeyPair;
  final SimpleKeyPair agreementKeyPair;
  final SimplePublicKey signingPublicKey;
  final SimplePublicKey agreementPublicKey;

  /// 公钥指纹短 id（签名公钥 + 协商公钥 sha256 前 8 字节 hex）。
  final String keyId;

  String get signingPublicKeyBase64 => base64Encode(signingPublicKey.bytes);

  String get agreementPublicKeyBase64 => base64Encode(agreementPublicKey.bytes);

  /// 生成新的长期设备密钥对。
  static Future<HubIdentityKeys> generate() async {
    final signing = await Ed25519().newKeyPair();
    final agreement = await X25519().newKeyPair();
    return _fromKeyPairs(signing, agreement);
  }

  /// 从持久化的种子恢复（种子均为 32 字节）。
  static Future<HubIdentityKeys> fromSeeds({
    required List<int> signingSeed,
    required List<int> agreementSeed,
  }) async {
    final signing = await Ed25519().newKeyPairFromSeed(signingSeed);
    final agreement = await X25519().newKeyPairFromSeed(agreementSeed);
    return _fromKeyPairs(signing, agreement);
  }

  static Future<HubIdentityKeys> _fromKeyPairs(
    SimpleKeyPair signing,
    SimpleKeyPair agreement,
  ) async {
    final signingPublic = await signing.extractPublicKey();
    final agreementPublic = await agreement.extractPublicKey();
    final digest = await Sha256().hash(<int>[
      ...signingPublic.bytes,
      ...agreementPublic.bytes,
    ]);
    final keyId = digest.bytes
        .take(8)
        .map((byte) => byte.toRadixString(16).padLeft(2, '0'))
        .join();
    return HubIdentityKeys._(
      signingKeyPair: signing,
      agreementKeyPair: agreement,
      signingPublicKey: signingPublic,
      agreementPublicKey: agreementPublic,
      keyId: keyId,
    );
  }

  /// 用设备签名私钥签 transcript，返回 base64 签名（64 字节）。
  Future<String> signString(String transcript) async {
    final signature = await Ed25519().sign(
      utf8.encode(transcript),
      keyPair: signingKeyPair,
    );
    return base64Encode(signature.bytes);
  }

  /// 用对方 pin 住的 Ed25519 公钥验证签名；格式非法一律按验签失败处理。
  static Future<bool> verifyString(
    String transcript,
    String signatureBase64,
    String publicKeyBase64,
  ) async {
    final List<int> signatureBytes;
    final List<int> publicKeyBytes;
    try {
      signatureBytes = base64Decode(signatureBase64);
      publicKeyBytes = base64Decode(publicKeyBase64);
    } on FormatException {
      return false;
    }
    if (signatureBytes.length != 64 || publicKeyBytes.length != 32) {
      return false;
    }
    final publicKey = SimplePublicKey(
      publicKeyBytes,
      type: KeyPairType.ed25519,
    );
    try {
      return await Ed25519().verify(
        utf8.encode(transcript),
        signature: Signature(signatureBytes, publicKey: publicKey),
      );
    } on Object {
      return false;
    }
  }

  Future<List<int>> extractSigningSeed() =>
      signingKeyPair.extractPrivateKeyBytes();

  Future<List<int>> extractAgreementSeed() =>
      agreementKeyPair.extractPrivateKeyBytes();
}

/// 密钥文件损坏或字段不合法时抛出；调用方不得静默重新生成覆盖旧身份。
class HubKeyStoreException implements Exception {
  const HubKeyStoreException(this.message, [this.cause]);

  final String message;
  final Object? cause;

  @override
  String toString() => 'HubKeyStoreException: $message';
}

/// 设备长期密钥的本地凭据文件（`<数据目录>/hub/identity.json`）。
///
/// 私钥只在该文件中保存（JSON 里是种子 base64）；非 Windows 权限收紧为 0600。
/// 生产宿主可把文件迁到 OS 安全存储 / 现有凭据仓（AES-GCM），本包只提供纯 Dart 基准实现。
class HubKeyStore {
  HubKeyStore(this.file);

  final File file;

  Future<HubIdentityKeys> loadOrCreate() async {
    if (await file.exists()) {
      return _read();
    }
    final keys = await HubIdentityKeys.generate();
    await save(keys);
    return keys;
  }

  Future<void> save(HubIdentityKeys keys) async {
    final signingSeed = await keys.extractSigningSeed();
    final agreementSeed = await keys.extractAgreementSeed();
    final payload = <String, dynamic>{
      'version': 1,
      'keyId': keys.keyId,
      'signingSeed': base64Encode(signingSeed),
      'agreementSeed': base64Encode(agreementSeed),
      'publicKey': keys.signingPublicKeyBase64,
      'agreementKey': keys.agreementPublicKeyBase64,
    };
    await file.parent.create(recursive: true);
    final tmp = File(
      p.join(
        file.parent.path,
        '.identity.${DateTime.now().microsecondsSinceEpoch}.tmp',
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

  Future<HubIdentityKeys> _read() async {
    final Object? decoded;
    try {
      final raw = await file.readAsString();
      decoded = jsonDecode(raw);
    } on Object catch (error) {
      throw HubKeyStoreException('设备密钥文件无法读取或不是合法 JSON', error);
    }
    if (decoded is! Map) {
      throw const HubKeyStoreException('设备密钥文件不是 JSON 对象');
    }
    final map = Map<String, dynamic>.from(decoded);
    try {
      final signingSeed = base64Decode('${map['signingSeed'] ?? ''}');
      final agreementSeed = base64Decode('${map['agreementSeed'] ?? ''}');
      if (signingSeed.length != 32 || agreementSeed.length != 32) {
        throw const HubKeyStoreException('设备密钥种子长度非法');
      }
      final keys = await HubIdentityKeys.fromSeeds(
        signingSeed: signingSeed,
        agreementSeed: agreementSeed,
      );
      final storedKeyId = map['keyId'];
      if (storedKeyId is String &&
          storedKeyId.isNotEmpty &&
          storedKeyId != keys.keyId) {
        throw const HubKeyStoreException('设备密钥公钥指纹与种子不一致');
      }
      return keys;
    } on HubKeyStoreException {
      rethrow;
    } on Object catch (error) {
      throw HubKeyStoreException('设备密钥文件字段非法', error);
    }
  }
}
