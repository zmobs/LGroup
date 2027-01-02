import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;

/// 把字符串按 RFC 3986 编码（S3 SigV4 的 URI 编码规则）。
String s3UriEncode(String value) {
  final bytes = utf8.encode(value);
  final buffer = StringBuffer();
  for (final byte in bytes) {
    final isUnreserved =
        (byte >= 0x41 && byte <= 0x5A) ||
        (byte >= 0x61 && byte <= 0x7A) ||
        (byte >= 0x30 && byte <= 0x39) ||
        byte == 0x2D ||
        byte == 0x2E ||
        byte == 0x5F ||
        byte == 0x7E;
    if (isUnreserved) {
      buffer.writeCharCode(byte);
    } else {
      buffer.write('%${byte.toRadixString(16).toUpperCase().padLeft(2, '0')}');
    }
  }
  return buffer.toString();
}

/// 对对象 key 按段编码，保留 `/` 分隔符。
String s3EncodeKey(String key) {
  return key.split('/').map(s3UriEncode).join('/');
}

/// S3 兼容接口的 AWS Signature Version 4 签名器。
class S3Signer {
  const S3Signer({
    required this.accessKey,
    required this.secretKey,
    required this.region,
    this.service = 's3',
  });

  static const String emptyPayloadSha256 =
      'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855';

  final String accessKey;
  final String secretKey;
  final String region;
  final String service;

  String payloadHash(Uint8List? body) {
    if (body == null || body.isEmpty) {
      return emptyPayloadSha256;
    }
    return crypto.sha256.convert(body).toString();
  }

  /// 返回带签名头的请求头集合。
  ///
  /// [canonicalUri] 必须是已按 [s3UriEncode] 编码好的路径，
  /// [canonicalQuery] 必须是已编码且按 key/value 排序好的查询串。
  Map<String, String> sign({
    required String method,
    required String canonicalUri,
    required String canonicalQuery,
    required Map<String, String> headers,
    required String requestPayloadHash,
    DateTime? now,
  }) {
    final utc = (now ?? DateTime.now()).toUtc();
    final amzDate = _formatAmzDate(utc);
    final dateStamp = amzDate.substring(0, 8);

    final headerMap = <String, String>{
      for (final entry in headers.entries)
        entry.key.toLowerCase(): entry.value.trim(),
      'x-amz-date': amzDate,
      'x-amz-content-sha256': requestPayloadHash,
    };
    final sortedKeys = headerMap.keys.toList()..sort();
    final canonicalHeaders = sortedKeys
        .map(
          (key) => '$key:${headerMap[key]!.replaceAll(RegExp(r'\s+'), ' ')}\n',
        )
        .join();
    final signedHeaders = sortedKeys.join(';');

    final canonicalRequest =
        '$method\n$canonicalUri\n$canonicalQuery\n'
        '$canonicalHeaders\n$signedHeaders\n$requestPayloadHash';
    final scope = '$dateStamp/$region/$service/aws4_request';
    final stringToSign =
        'AWS4-HMAC-SHA256\n$amzDate\n$scope\n'
        '${crypto.sha256.convert(utf8.encode(canonicalRequest))}';

    final signingKey = _signingKey(dateStamp);
    final signature = _hex(
      crypto.Hmac(
        crypto.sha256,
        signingKey,
      ).convert(utf8.encode(stringToSign)).bytes,
    );
    final authorization =
        'AWS4-HMAC-SHA256 Credential=$accessKey/$scope, '
        'SignedHeaders=$signedHeaders, Signature=$signature';

    return <String, String>{...headerMap, 'Authorization': authorization};
  }

  List<int> _signingKey(String dateStamp) {
    final kDate = _hmac(utf8.encode('AWS4$secretKey'), dateStamp);
    final kRegion = _hmac(kDate, region);
    final kService = _hmac(kRegion, service);
    return _hmac(kService, 'aws4_request');
  }

  List<int> _hmac(List<int> key, String data) {
    return crypto.Hmac(crypto.sha256, key).convert(utf8.encode(data)).bytes;
  }

  String _hex(List<int> bytes) {
    final buffer = StringBuffer();
    for (final byte in bytes) {
      buffer.write(byte.toRadixString(16).padLeft(2, '0'));
    }
    return buffer.toString();
  }

  String _formatAmzDate(DateTime utc) {
    String two(int value) => value.toString().padLeft(2, '0');
    return '${utc.year.toString().padLeft(4, '0')}${two(utc.month)}${two(utc.day)}'
        'T${two(utc.hour)}${two(utc.minute)}${two(utc.second)}Z';
  }
}
