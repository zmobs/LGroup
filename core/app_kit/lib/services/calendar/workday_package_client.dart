import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:cryptography/cryptography.dart';
import 'package:dobuilder_calendar_core/dobuilder_calendar_core.dart';
import 'package:http/http.dart' as http;

/// 法定工作日数据包的下载、校验与结果。
///
/// 数据包由官方公告整理后发布，形状固定：
///
/// ```json
/// {
///   "schemaVersion": 1,
///   "publishedAt": "2026-11-20T00:00:00Z",
///   "payload": {
///     "id": "cn-workday",
///     "version": "2027.1",
///     "coverageStart": "2026-01-01",
///     "coverageEnd": "2027-12-31",
///     "holidays": ["2027-01-01"],
///     "workdays": ["2027-02-06"]
///   },
///   "checksum": "sha256:<hex>",
///   "signature": "<base64 Ed25519>"
/// }
/// ```
///
/// - `checksum` 是 `payload` 规范化 JSON（键排序、无空白）的 SHA-256；
/// - `signature` 使用同一规范化字节做 Ed25519 签名，配置公钥时强制校验，
///   未配置公钥时只校验 checksum（公钥分发链路启用后再收紧）；
/// - 覆盖期已过期、结构不合法、checksum/签名不匹配的数据包一律拒绝，
///   调用方继续使用本机旧数据。
enum WorkdayPackageStatus {
  /// 拿到并校验通过的新数据包。
  updated,

  /// 服务端 304，数据未变化。
  notModified,

  /// 网络、HTTP 状态或校验失败；本机数据保持不变。
  unavailable,

  /// 已有同步在途，本次跳过。
  busy,
}

/// 一份通过校验的法定工作日数据包。
class WorkdayPackage {
  const WorkdayPackage({required this.data, required this.checksum});

  final HolidayDataSet data;

  /// 与发布方一致的 `sha256:<hex>` 校验值。
  final String checksum;
}

/// 一次拉取的结果；[message] 只用于日志/界面提示，不参与判定。
class WorkdayFetchResult {
  const WorkdayFetchResult({
    required this.status,
    this.package,
    this.etag,
    this.message,
  });

  final WorkdayPackageStatus status;
  final WorkdayPackage? package;
  final String? etag;
  final String? message;

  bool get updated => status == WorkdayPackageStatus.updated;
}

/// 数据包格式不合法；只在客户端内部使用，对外统一转成 [WorkdayPackageStatus.unavailable]。
class WorkdayPackageFormatException implements Exception {
  const WorkdayPackageFormatException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// 从分发地址拉取并校验法定工作日数据包。
class WorkdayPackageClient {
  WorkdayPackageClient({
    required this.endpoint,
    http.Client? httpClient,
    this.timeout = const Duration(seconds: 30),
    this.publicKeyBase64,
    DateTime Function()? clock,
  }) : _http = httpClient ?? http.Client(),
       _clock = clock ?? DateTime.now;

  /// 数据包完整地址，例如 `https://<server>/api/calendar/cn-workdays`。
  final Uri endpoint;
  final Duration timeout;

  /// Ed25519 公钥（base64 或 base64url，32 字节）；为空时跳过验签。
  final String? publicKeyBase64;

  static const int schemaVersion = 1;

  /// 数据包上限；工作日数据是纯文本日期集合，正常只有几 KB。
  static const int maxPayloadBytes = 2 * 1024 * 1024;

  final http.Client _http;
  final DateTime Function() _clock;

  Future<WorkdayFetchResult> fetch({String? etag}) async {
    final headers = <String, String>{'accept': 'application/json'};
    if (etag != null && etag.isNotEmpty) {
      headers['if-none-match'] = etag;
    }
    try {
      final response = await _http
          .get(endpoint, headers: headers)
          .timeout(timeout);
      final responseEtag = _normalizeEtag(response.headers['etag']);
      if (response.statusCode == HttpStatus.notModified) {
        return WorkdayFetchResult(
          status: WorkdayPackageStatus.notModified,
          etag: responseEtag ?? etag,
          message: '数据包未更新',
        );
      }
      if (response.statusCode != HttpStatus.ok) {
        return WorkdayFetchResult(
          status: WorkdayPackageStatus.unavailable,
          etag: responseEtag,
          message: 'HTTP ${response.statusCode}',
        );
      }
      if (response.bodyBytes.length > maxPayloadBytes) {
        throw const WorkdayPackageFormatException('数据包超过大小上限');
      }
      final data = await _parse(response.bodyBytes);
      return WorkdayFetchResult(
        status: WorkdayPackageStatus.updated,
        package: WorkdayPackage(
          data: data,
          checksum: _checksumOf(data.toJson()),
        ),
        etag: responseEtag,
      );
    } on TimeoutException {
      return const WorkdayFetchResult(
        status: WorkdayPackageStatus.unavailable,
        message: '请求超时',
      );
    } on WorkdayPackageFormatException catch (error) {
      return WorkdayFetchResult(
        status: WorkdayPackageStatus.unavailable,
        message: error.message,
      );
    } catch (error) {
      return WorkdayFetchResult(
        status: WorkdayPackageStatus.unavailable,
        message: '拉取失败：$error',
      );
    }
  }

  /// 解析并校验数据包；任何不合法字段都抛 [WorkdayPackageFormatException]。
  Future<HolidayDataSet> _parse(Uint8List bytes) async {
    final Object? decoded;
    try {
      decoded = jsonDecode(utf8.decode(bytes));
    } catch (_) {
      throw const WorkdayPackageFormatException('数据包不是合法 JSON');
    }
    if (decoded is! Map) {
      throw const WorkdayPackageFormatException('数据包根节点必须是对象');
    }
    final version = decoded['schemaVersion'];
    if (version != schemaVersion) {
      throw WorkdayPackageFormatException('不支持的数据包 schemaVersion：$version');
    }
    final payload = decoded['payload'];
    if (payload is! Map) {
      throw const WorkdayPackageFormatException('数据包缺少 payload');
    }
    final expected = decoded['checksum'];
    if (expected is! String || expected.isEmpty) {
      throw const WorkdayPackageFormatException('数据包缺少 checksum');
    }
    final actual = _checksumOf(payload);
    if (!_constantTimeEquals(expected.trim().toLowerCase(), actual)) {
      throw const WorkdayPackageFormatException('数据包 checksum 校验失败');
    }
    await _verifySignature(payload, decoded['signature']);

    final parsed = HolidayDataSet.fromJson(payload);
    if (parsed == null) {
      throw const WorkdayPackageFormatException('工作日数据字段不完整');
    }
    final today = beijingDateKey(_clock());
    if (parsed.coverageEnd.compareTo(today) < 0) {
      throw WorkdayPackageFormatException(
        '数据包覆盖期已过期（截至 ${parsed.coverageEnd}）',
      );
    }
    return parsed;
  }

  Future<void> _verifySignature(Object? payload, Object? signature) async {
    final key = publicKeyBase64?.trim();
    if (key == null || key.isEmpty) {
      // 未下发公钥时只做完整性校验；签名字段保留给后续收紧。
      return;
    }
    if (signature is! String || signature.isEmpty) {
      throw const WorkdayPackageFormatException('数据包缺少签名');
    }
    final keyBytes = _decodeBase64(key);
    final signatureBytes = _decodeBase64(signature);
    if (keyBytes == null ||
        keyBytes.length != 32 ||
        signatureBytes == null ||
        signatureBytes.length != 64) {
      throw const WorkdayPackageFormatException('签名或公钥格式不正确');
    }
    final algorithm = Ed25519();
    final publicKey = SimplePublicKey(keyBytes, type: KeyPairType.ed25519);
    final ok = await algorithm.verify(
      utf8.encode(canonicalWorkdayJson(payload)),
      signature: Signature(signatureBytes, publicKey: publicKey),
    );
    if (!ok) {
      throw const WorkdayPackageFormatException('数据包签名校验失败');
    }
  }

  static String? _normalizeEtag(String? raw) {
    final value = raw?.trim();
    if (value == null || value.isEmpty) {
      return null;
    }
    return value;
  }
}

/// 与服务端对齐的规范化 JSON：键排序、无多余空白。
String canonicalWorkdayJson(Object? value) => jsonEncode(_canonical(value));

Object? _canonical(Object? value) {
  if (value is Map) {
    final keys = value.keys.map((key) => key.toString()).toList()..sort();
    return <String, Object?>{
      for (final key in keys) key: _canonical(value[key]),
    };
  }
  if (value is List) {
    return <Object?>[for (final item in value) _canonical(item)];
  }
  return value;
}

/// `sha256:<hex>` 形式的 payload 校验值。
String _checksumOf(Object? payload) {
  final digest = _sha256Digest(utf8.encode(canonicalWorkdayJson(payload)));
  return 'sha256:${_hex(digest)}';
}

String workdayPayloadChecksum(Object? payload) => _checksumOf(payload);

List<int> _sha256Digest(List<int> bytes) =>
    crypto.sha256.convert(bytes).bytes;

String _hex(List<int> bytes) =>
    bytes.map((byte) => byte.toRadixString(16).padLeft(2, '0')).join();

Uint8List? _decodeBase64(String raw) {
  final normalized = raw.trim().replaceAll('-', '+').replaceAll('_', '/');
  final padded = normalized.padRight(
    normalized.length + (4 - normalized.length % 4) % 4,
    '=',
  );
  try {
    return base64.decode(padded);
  } on FormatException {
    return null;
  }
}

bool _constantTimeEquals(String a, String b) {
  if (a.length != b.length) {
    return false;
  }
  var diff = 0;
  for (var index = 0; index < a.length; index++) {
    diff |= a.codeUnitAt(index) ^ b.codeUnitAt(index);
  }
  return diff == 0;
}
