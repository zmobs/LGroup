import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

/// 用 GitHub App 私钥签 RS256 JWT。
///
/// GitHub 只接受 RS256（有效期不超过 10 分钟、允许 60 秒时钟偏差），并且发下来的
/// 私钥是 PKCS#1 PEM。这里用 `BigInt` + `crypto` 自己做 PKCS#1 v1.5 签名：
/// 从 PEM 里解出 modulus 与 privateExponent 后直接做模幂，避免为一个签名再引
/// 一套加密库。
///
/// 只负责「签」，不碰网络；换安装令牌在 `github_app_token_service.dart` 里。
class GitHubAppJwt {
  const GitHubAppJwt._();

  /// GitHub 允许的最长有效期是 10 分钟，这里留 1 分钟余量。
  static const Duration maxLifetime = Duration(minutes: 9);

  /// 生成 `header.payload.signature`。
  ///
  /// [issuedAt] 传 [recommendedIssuedAt]，否则本机时钟略快就会得到
  /// 401 `iat in the future`。
  static String sign({
    required String appId,
    required String privateKeyPem,
    required DateTime issuedAt,
    Duration lifetime = maxLifetime,
  }) {
    if (lifetime > maxLifetime) {
      throw ArgumentError('JWT 有效期不能超过 ${maxLifetime.inMinutes} 分钟');
    }
    final key = _parsePrivateKey(privateKeyPem);
    final header = jsonEncode(<String, String>{'alg': 'RS256', 'typ': 'JWT'});
    final numericAppId = int.tryParse(appId.trim());
    final payload = jsonEncode(<String, Object>{
      'iat': issuedAt.millisecondsSinceEpoch ~/ 1000,
      'exp': issuedAt.add(lifetime).millisecondsSinceEpoch ~/ 1000,
      // GitHub 文档里的 iss 是 App ID；数字与字符串都接受，能解析成数字就发数字。
      'iss': numericAppId ?? appId.trim(),
    });
    final signingInput =
        '${_base64Url(utf8.encode(header))}.'
        '${_base64Url(utf8.encode(payload))}';
    final signature = _signPkcs1Sha256(key, utf8.encode(signingInput));
    return '$signingInput.${_base64Url(signature)}';
  }

  /// 建议的签发时间：回拨 60 秒，抵掉本机时钟略快的情况。
  static DateTime recommendedIssuedAt(DateTime now) =>
      now.toUtc().subtract(const Duration(seconds: 60));

  static String _base64Url(List<int> bytes) =>
      base64Url.encode(bytes).replaceAll('=', '');
}

/// 签名只需要这两个数：私钥的 CRT 参数用不上。
class _RsaKey {
  const _RsaKey(this.modulus, this.privateExponent);

  final BigInt modulus;
  final BigInt privateExponent;

  int get byteLength => (modulus.bitLength + 7) >> 3;
}

/// 一个 DER 元素：标签、内容与「内容结束位置」。
class _Tlv {
  const _Tlv(this.tag, this.content, this.end);

  final int tag;
  final List<int> content;
  final int end;
}

class _Cursor {
  _Cursor(this.bytes);

  final List<int> bytes;
  int offset = 0;

  _Tlv read() {
    if (offset >= bytes.length) {
      throw const FormatException('私钥内容不完整');
    }
    final tlv = _readTlv(bytes, offset);
    offset = tlv.end;
    return tlv;
  }
}

_Tlv _readTlv(List<int> data, int offset) {
  var index = offset;
  if (index + 2 > data.length) {
    throw const FormatException('私钥内容不完整');
  }
  final tag = data[index++];
  var length = data[index++];
  if (length & 0x80 != 0) {
    final count = length & 0x7f;
    if (count == 0 || count > 4 || index + count > data.length) {
      throw const FormatException('私钥长度字段不合法');
    }
    length = 0;
    for (var i = 0; i < count; i++) {
      length = (length << 8) | data[index++];
    }
  }
  if (index + length > data.length) {
    throw const FormatException('私钥内容被截断');
  }
  return _Tlv(tag, data.sublist(index, index + length), index + length);
}

BigInt _readInteger(_Cursor cursor) {
  final tlv = cursor.read();
  if (tlv.tag != 0x02) {
    throw const FormatException('私钥结构不合法：这里应该是 INTEGER');
  }
  var start = 0;
  while (start < tlv.content.length - 1 && tlv.content[start] == 0) {
    start++;
  }
  var value = BigInt.zero;
  for (var i = start; i < tlv.content.length; i++) {
    value = (value << 8) | BigInt.from(tlv.content[i]);
  }
  return value;
}

/// 解析 PKCS#1（`BEGIN RSA PRIVATE KEY`）或 PKCS#8（`BEGIN PRIVATE KEY`）。
_RsaKey _parsePrivateKey(String pem) {
  final match = RegExp(
    r'-----BEGIN ([A-Z0-9 ]+)-----(.*?)-----END \1-----',
    dotAll: true,
  ).firstMatch(pem);
  if (match == null) {
    throw const FormatException('不是 PEM 私钥：找不到 BEGIN / END 行');
  }
  final label = match.group(1)!.trim();
  final body = match.group(2)!.replaceAll(RegExp(r'\s'), '');
  if (body.isEmpty) {
    throw const FormatException('PEM 私钥内容为空');
  }
  final List<int> der;
  try {
    der = base64.decode(body);
  } on FormatException {
    throw const FormatException('PEM 私钥的 base64 内容不合法');
  }
  if (label == 'RSA PRIVATE KEY') {
    return _readPkcs1(der);
  }
  if (label == 'PRIVATE KEY') {
    return _readPkcs8(der);
  }
  throw FormatException('不支持的私钥类型：$label（需要 RSA 私钥）');
}

_RsaKey _readPkcs1(List<int> der) {
  final outer = _readTlv(der, 0);
  if (outer.tag != 0x30) {
    throw const FormatException('私钥结构不合法：外层不是 SEQUENCE');
  }
  final cursor = _Cursor(outer.content);
  cursor.read(); // version
  final modulus = _readInteger(cursor);
  cursor.read(); // publicExponent
  final privateExponent = _readInteger(cursor);
  if (modulus <= BigInt.one || privateExponent <= BigInt.one) {
    throw const FormatException('私钥里的 RSA 参数无效');
  }
  return _RsaKey(modulus, privateExponent);
}

_RsaKey _readPkcs8(List<int> der) {
  final outer = _readTlv(der, 0);
  if (outer.tag != 0x30) {
    throw const FormatException('私钥结构不合法：外层不是 SEQUENCE');
  }
  final cursor = _Cursor(outer.content);
  cursor.read(); // version
  cursor.read(); // AlgorithmIdentifier
  final octets = cursor.read();
  if (octets.tag != 0x04) {
    throw const FormatException('PKCS#8 私钥缺少 OCTET STRING');
  }
  return _readPkcs1(octets.content);
}

/// SHA-256 DigestInfo 前缀（RFC 8017 附录 A.2.4）。
const List<int> _sha256DigestInfoPrefix = <int>[
  0x30, 0x31, 0x30, 0x0d, 0x06, 0x09, 0x60, 0x86, 0x48, 0x01, 0x65, 0x03, //
  0x04, 0x02, 0x01, 0x05, 0x00, 0x04, 0x20,
];

List<int> _signPkcs1Sha256(_RsaKey key, List<int> message) {
  final digestInfo = <int>[
    ..._sha256DigestInfoPrefix,
    ...sha256.convert(message).bytes,
  ];
  final length = key.byteLength;
  if (length < digestInfo.length + 11) {
    throw const FormatException('RSA 私钥太短，无法做 SHA-256 签名');
  }
  // EM = 0x00 || 0x01 || 0xFF… || 0x00 || DigestInfo
  final em = Uint8List(length);
  em[1] = 0x01;
  final separator = length - digestInfo.length - 1;
  for (var i = 2; i < separator; i++) {
    em[i] = 0xff;
  }
  em.setRange(separator + 1, length, digestInfo);
  final signature = _bytesToBigInt(em).modPow(key.privateExponent, key.modulus);
  final result = Uint8List(length);
  final encoded = _bigIntToBytes(signature);
  result.setRange(length - encoded.length, length, encoded);
  return result;
}

BigInt _bytesToBigInt(List<int> bytes) {
  var value = BigInt.zero;
  for (final byte in bytes) {
    value = (value << 8) | BigInt.from(byte);
  }
  return value;
}

List<int> _bigIntToBytes(BigInt value) {
  if (value == BigInt.zero) {
    return const <int>[0];
  }
  final bytes = <int>[];
  var rest = value;
  while (rest > BigInt.zero) {
    bytes.insert(0, (rest & BigInt.from(0xff)).toInt());
    rest = rest >> 8;
  }
  return bytes;
}
