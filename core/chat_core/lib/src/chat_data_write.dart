/// 分身向主终端写入数据（保险箱新增凭据 / 资料库导入）的共用协议与端到端信封。
///
/// 纯 Dart，Flutter 主终端与无头 daemon 共用同一份编码/校验；服务端只做白名单、
/// 路由与超时，不解析信封、不落盘。
library;

import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

/// 允许经云端中继的写能力 canonical id。
const Set<String> kPrimaryDataWriteCapabilities = <String>{
  'data.vault.entry.create',
  'data.library.import',
};

/// 聊天动作 id / canonical id 到 canonical 写能力的映射；未知返回空串。
String canonicalDataWriteCapabilityId(String id) {
  final value = id.trim();
  if (kPrimaryDataWriteCapabilities.contains(value)) {
    return value;
  }
  return switch (value) {
    'vault.entry.create' => 'data.vault.entry.create',
    'library.import' => 'data.library.import',
    _ => '',
  };
}

/// 云端写入相关帧类型。
abstract final class DataWriteFrame {
  static const String write = 'data.write';
  static const String writeResult = 'data.write.result';
  static const String uploadBegin = 'data.upload.begin';
  static const String uploadChunk = 'data.upload.chunk';
  static const String uploadFinish = 'data.upload.finish';
  static const String uploadAck = 'data.upload.ack';
  static const String uploadResult = 'data.upload.result';
  static const String terminalKeyGet = 'terminal.key.get';
  static const String terminalKeyResult = 'terminal.key.result';
}

/// 请求帧 → 主终端回帧类型；不是写/上传请求返回空串。
String dataWriteResponseType(String requestType) => switch (requestType) {
  DataWriteFrame.write => DataWriteFrame.writeResult,
  DataWriteFrame.uploadBegin => DataWriteFrame.uploadAck,
  DataWriteFrame.uploadChunk => DataWriteFrame.uploadAck,
  DataWriteFrame.uploadFinish => DataWriteFrame.uploadResult,
  _ => '',
};

/// 是否为需要主终端处理的云端写入请求帧。
bool isPrimaryDataWriteRequestType(String type) =>
    dataWriteResponseType(type).isNotEmpty;

const int dataUploadChunkBytes = 256 * 1024;

/// 终端 X25519 写入密钥对（base64url 编码）。
class TerminalWriteKeyPair {
  const TerminalWriteKeyPair({
    required this.publicKey,
    required this.privateKey,
  });

  final String publicKey;
  final String privateKey;
}

final X25519 _x25519 = X25519();
final Hkdf _hkdf = Hkdf(hmac: Hmac.sha256(), outputLength: 32);
const List<int> _envelopeInfo = <int>[
  0x4c,
  0x47,
  0x72,
  0x6f,
  0x75,
  0x70,
  0x20,
  0x64,
  0x61,
  0x74,
  0x61,
  0x2e,
  0x77,
  0x72,
  0x69,
  0x74,
  0x65,
  0x20,
  0x76,
  0x31,
];
const String _envelopeVersion = 'v1';

/// 生成终端写入密钥对。
Future<TerminalWriteKeyPair> generateTerminalWriteKeyPair() async {
  final keyPair = await _x25519.newKeyPair();
  final publicKey = await keyPair.extractPublicKey();
  final privateKey = await keyPair.extractPrivateKeyBytes();
  return TerminalWriteKeyPair(
    publicKey: _b64(publicKey.bytes),
    privateKey: _b64(privateKey),
  );
}

/// 用主终端公钥加密任意字节，返回 `v1.<ephPub>.<nonce>.<cipher+tag>`。
Future<String> sealTerminalPayload(
  Uint8List clearBytes, {
  required String ownerPublicKey,
}) async {
  final ownerKey = _decodePublicKey(ownerPublicKey);
  final ephemeral = await _x25519.newKeyPair();
  final ephemeralPublic = await ephemeral.extractPublicKey();
  final shared = await _x25519.sharedSecretKey(
    keyPair: ephemeral,
    remotePublicKey: ownerKey,
  );
  final key = await _deriveKey(shared);
  final box = await AesGcm.with256bits().encrypt(clearBytes, secretKey: key);
  final packed = BytesBuilder(copy: false)
    ..add(box.cipherText)
    ..add(box.mac.bytes);
  return '$_envelopeVersion.${_b64(ephemeralPublic.bytes)}.'
      '${_b64(box.nonce)}.${_b64(packed.takeBytes())}';
}

/// 主终端用私钥解开信封；格式错误或认证失败返回 null。
Future<Uint8List?> openTerminalPayload(
  String envelope, {
  required String privateKey,
}) async {
  final parts = envelope.split('.');
  if (parts.length != 4 || parts[0] != _envelopeVersion) {
    return null;
  }
  try {
    final ephemeralBytes = _unb64(parts[1]);
    final nonce = _unb64(parts[2]);
    final packed = _unb64(parts[3]);
    if (ephemeralBytes.length != 32 || packed.length <= 16) {
      return null;
    }
    final ephemeralKey = SimplePublicKey(
      ephemeralBytes,
      type: KeyPairType.x25519,
    );
    final localKey = SimpleKeyPairData(
      _unb64(privateKey),
      publicKey: await _publicKeyOfPrivate(_unb64(privateKey)),
      type: KeyPairType.x25519,
    );
    final shared = await _x25519.sharedSecretKey(
      keyPair: localKey,
      remotePublicKey: ephemeralKey,
    );
    final key = await _deriveKey(shared);
    final macStart = packed.length - 16;
    final clear = await AesGcm.with256bits().decrypt(
      SecretBox(
        packed.sublist(0, macStart),
        nonce: nonce,
        mac: Mac(packed.sublist(macStart)),
      ),
      secretKey: key,
    );
    return Uint8List.fromList(clear);
  } catch (_) {
    return null;
  }
}

/// 便于测试与调用方：加密一个 JSON map。
Future<String> sealTerminalJson(
  Map<String, Object?> payload, {
  required String ownerPublicKey,
}) {
  final bytes = Uint8List.fromList(utf8.encode(jsonEncode(payload)));
  return sealTerminalPayload(bytes, ownerPublicKey: ownerPublicKey);
}

/// 解开信封并解析 JSON；失败返回 null。
Future<Map<String, dynamic>?> openTerminalJson(
  String envelope, {
  required String privateKey,
}) async {
  final bytes = await openTerminalPayload(envelope, privateKey: privateKey);
  if (bytes == null) {
    return null;
  }
  try {
    final decoded = jsonDecode(utf8.decode(bytes));
    if (decoded is! Map) {
      return null;
    }
    return Map<String, dynamic>.from(decoded);
  } catch (_) {
    return null;
  }
}

Future<SimplePublicKey> _publicKeyOfPrivate(List<int> privateKey) async {
  final keyPair = await _x25519.newKeyPairFromSeed(privateKey);
  return keyPair.extractPublicKey();
}

SimplePublicKey _decodePublicKey(String raw) {
  final bytes = _unb64(raw);
  if (bytes.length != 32) {
    throw FormatException('主终端公钥长度无效');
  }
  return SimplePublicKey(bytes, type: KeyPairType.x25519);
}

Future<SecretKey> _deriveKey(SecretKey shared) {
  return _hkdf.deriveKey(
    secretKey: shared,
    nonce: const <int>[],
    info: _envelopeInfo,
  );
}

String _b64(List<int> bytes) => base64UrlEncode(bytes).replaceAll('=', '');

List<int> _unb64(String value) {
  final padded = value.padRight((value.length + 3) ~/ 4 * 4, '=');
  return base64Url.decode(padded);
}

/// 生成短请求 id；仅用于关联，不含身份信息。
String newDataWriteRequestId() {
  final random = Random.secure();
  final bytes = List<int>.generate(12, (_) => random.nextInt(256));
  return _b64(bytes);
}
