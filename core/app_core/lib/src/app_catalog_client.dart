/// 服务端管理员公共应用目录的只读客户端（P2）。
///
/// 职责边界：
/// - 只拉小 JSON（目录、签名定义、产物元数据），二进制由安装器按 URL / 下载接口取；
/// - 验签失败一律拒绝使用，不把内容交给注册表；
/// - 个人定义不走这里，也不发布到服务端。
///
/// 签名正文必须与服务端 `src/apps.ts` 的 `canonicalJson` 完全一致：
/// 递归按 key 排序、无空白、UTF-8。
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:http/http.dart' as http;

import 'app_center_exception.dart' as errors;
import 'app_definition.dart';

/// 与服务端 `canonicalJson()` 对齐的规范化 JSON。
String canonicalAppJson(Object? value) => jsonEncode(_canonical(value));

Object? _canonical(Object? value) {
  if (value is Map) {
    final keys = value.keys.map((key) => key.toString()).toList()..sort();
    return <String, dynamic>{
      for (final key in keys) key: _canonical(value[key]),
    };
  }
  if (value is List) {
    return <dynamic>[for (final item in value) _canonical(item)];
  }
  return value;
}

Uint8List _decodeBase64Url(String value, String field) {
  var raw = value.trim().replaceAll('-', '+').replaceAll('_', '/');
  final remainder = raw.length % 4;
  if (remainder == 1) {
    throw errors.AppCatalogException('$field 不是合法 base64url');
  }
  if (remainder != 0) {
    raw = raw.padRight(raw.length + (4 - remainder), '=');
  }
  try {
    return base64.decode(raw);
  } catch (_) {
    throw errors.AppCatalogException('$field 不是合法 base64url');
  }
}

/// 验证服务端对规范化定义 JSON 的 Ed25519 签名。
Future<bool> verifyAppDefinitionSignature({
  required Object? definition,
  required String signature,
  required String publicKey,
}) async {
  final keyBytes = _decodeBase64Url(publicKey, '验签公钥');
  final signatureBytes = _decodeBase64Url(signature, '定义签名');
  if (keyBytes.length != 32 || signatureBytes.length != 64) {
    return false;
  }
  final algorithm = Ed25519();
  final signer = SimplePublicKey(keyBytes, type: KeyPairType.ed25519);
  return algorithm.verify(
    utf8.encode(canonicalAppJson(definition)),
    signature: Signature(signatureBytes, publicKey: signer),
  );
}

/// 目录里的一条应用摘要。
class AppCatalogEntry {
  const AppCatalogEntry({
    required this.id,
    required this.name,
    required this.description,
    required this.license,
    required this.versions,
    required this.updatedAtMs,
    this.tags = const <String>[],
  });

  final String id;
  final String name;
  final String description;
  final String license;
  final List<String> versions;
  final int updatedAtMs;

  /// 服务端 `app_tags` 表里的标签：只做筛选与分组（例如 `remote-agent`），
  /// 不参与任何准入判断。老服务端不返回该字段时为空列表。
  final List<String> tags;

  static AppCatalogEntry? tryParse(Object? raw) {
    if (raw is! Map) {
      return null;
    }
    final id = raw['id'];
    final name = raw['name'];
    if (id is! String || id.isEmpty || name is! String) {
      return null;
    }
    final versions = raw['versions'];
    final updated = raw['updatedAt'];
    final tags = raw['tags'];
    return AppCatalogEntry(
      id: id,
      name: name,
      description: raw['description'] is String
          ? raw['description'] as String
          : '',
      license: raw['license'] is String ? raw['license'] as String : '',
      versions: versions is List
          ? versions.whereType<String>().toList(growable: false)
          : const <String>[],
      updatedAtMs: updated is num ? updated.toInt() : 0,
      tags: tags is List
          ? tags.whereType<String>().toList(growable: false)
          : const <String>[],
    );
  }
}

/// 服务端已下架的版本；已锁定该版本的用户仍可读取与下载。
class AppRevocation {
  const AppRevocation({
    required this.appId,
    required this.version,
    required this.reason,
    required this.revokedAtMs,
  });

  final String appId;
  final String version;
  final String reason;
  final int revokedAtMs;

  static AppRevocation? tryParse(Object? raw) {
    if (raw is! Map) {
      return null;
    }
    final appId = raw['appId'];
    final version = raw['version'];
    if (appId is! String || version is! String) {
      return null;
    }
    final at = raw['revokedAt'];
    return AppRevocation(
      appId: appId,
      version: version,
      reason: raw['reason'] is String ? raw['reason'] as String : '',
      revokedAtMs: at is num ? at.toInt() : 0,
    );
  }
}

class AppCatalogSnapshot {
  const AppCatalogSnapshot({
    this.apps = const <AppCatalogEntry>[],
    this.revocations = const <AppRevocation>[],
  });

  final List<AppCatalogEntry> apps;
  final List<AppRevocation> revocations;

  bool isRevoked(String appId, String version) =>
      revocations.any((item) => item.appId == appId && item.version == version);
}

/// 单个平台的下载元数据。
class AppArtifactInfo {
  const AppArtifactInfo({
    required this.source,
    required this.sha256,
    required this.size,
    required this.urls,
    required this.downloadUrl,
  });

  final String source;
  final String sha256;
  final int size;

  /// external 产物按此顺序尝试；managed 为空。
  final List<String> urls;

  /// managed 产物下载接口（相对 baseUrl）；external 为空。
  final String downloadUrl;

  bool get isManaged => source == 'managed';

  static AppArtifactInfo? tryParse(Object? raw) {
    if (raw is! Map) {
      return null;
    }
    final source = raw['source'];
    final sha = raw['sha256'];
    if (source is! String || sha is! String) {
      return null;
    }
    final size = raw['size'];
    final urls = raw['urls'];
    final url = raw['downloadUrl'];
    return AppArtifactInfo(
      source: source,
      sha256: sha,
      size: size is num ? size.toInt() : 0,
      urls: urls is List
          ? urls.whereType<String>().toList(growable: false)
          : const [],
      downloadUrl: url is String ? url : '',
    );
  }
}

/// 带服务端签名的定义；验签通过才会构造出来。
class SignedAppDefinition {
  const SignedAppDefinition({
    required this.definition,
    required this.signature,
    required this.revoked,
    required this.revokedReason,
    required this.updatedAtMs,
  });

  final AppDefinition definition;
  final String signature;
  final bool revoked;
  final String revokedReason;
  final int updatedAtMs;
}

/// 公共应用目录客户端。
///
/// [baseUrl] 传 Worker 根地址，例如 `https://chat.laizutuan.com`。
/// 读取接口需要账号会话或终端凭据，二者择一传入。
class AppCatalogClient {
  AppCatalogClient({
    required this.baseUrl,
    required this.httpClient,
    this.bearerToken,
    this.terminalId,
    this.terminalToken,
    String? publicKey,
  }) : _publicKey = publicKey;

  final String baseUrl;
  final http.Client httpClient;
  final String? bearerToken;
  final String? terminalId;
  final String? terminalToken;

  String? _publicKey;

  Map<String, String> get _headers {
    final headers = <String, String>{
      'accept': 'application/json',
      'user-agent': 'dobuilder-app-catalog/1',
    };
    if (bearerToken != null && bearerToken!.isNotEmpty) {
      headers['authorization'] = 'Bearer ${bearerToken!}';
    } else if (terminalId != null &&
        terminalId!.isNotEmpty &&
        terminalToken != null &&
        terminalToken!.isNotEmpty) {
      headers['x-terminal-id'] = terminalId!;
      headers['x-terminal-token'] = terminalToken!;
    }
    return headers;
  }

  Uri _uri(String path, [Map<String, String>? query]) {
    final base = baseUrl.endsWith('/')
        ? baseUrl.substring(0, baseUrl.length - 1)
        : baseUrl;
    return Uri.parse('$base$path')
        .replace(queryParameters: query?.isEmpty ?? true ? null : query);
  }

  Object _decodeJson(http.Response response) {
    if (response.statusCode != 200) {
      String reason = 'HTTP ${response.statusCode}';
      try {
        final body = jsonDecode(response.body);
        if (body is Map && body['error'] is String) {
          reason = body['error'] as String;
        }
      } catch (_) {
        // 非 JSON 错误页保留状态码即可。
      }
      throw errors.AppCatalogException(reason);
    }
    try {
      return jsonDecode(response.body);
    } catch (_) {
      throw errors.AppCatalogException('服务端返回了非法 JSON');
    }
  }

  /// 拉取验签公钥。结果会被缓存，除非显式调用 [refreshPublicKey]。
  Future<String> fetchPublicKey({bool refresh = false}) async {
    if (!refresh && _publicKey != null && _publicKey!.isNotEmpty) {
      return _publicKey!;
    }
    final response = await httpClient.get(
      _uri('/api/apps/public-key'),
      headers: const <String, String>{'accept': 'application/json'},
    );
    final body = _decodeJson(response);
    if (body is! Map || body['publicKey'] is! String) {
      throw errors.AppCatalogException('验签公钥响应格式不正确');
    }
    final key = body['publicKey'] as String;
    if (key.isEmpty) {
      throw errors.AppCatalogException('验签公钥为空');
    }
    _publicKey = key;
    return key;
  }

  Future<AppCatalogSnapshot> fetchCatalog() async {
    final body = _decodeJson(
      await httpClient.get(_uri('/api/apps/catalog'), headers: _headers),
    );
    if (body is! Map) {
      throw errors.AppCatalogException('目录响应格式不正确');
    }
    final rawApps = body['apps'];
    final rawRevocations = body['revocations'];
    return AppCatalogSnapshot(
      apps: rawApps is List
          ? [
              for (final item in rawApps)
                if (AppCatalogEntry.tryParse(item) case final entry?) entry,
            ]
          : const <AppCatalogEntry>[],
      revocations: rawRevocations is List
          ? [
              for (final item in rawRevocations)
                if (AppRevocation.tryParse(item) case final revocation?)
                  revocation,
            ]
          : const <AppRevocation>[],
    );
  }

  /// 拉取签名定义并验签；验签失败抛 [AppCatalogException]，不返回定义。
  Future<SignedAppDefinition> fetchDefinition(
    String appId,
    String version, {
    bool verify = true,
  }) async {
    final body = _decodeJson(
      await httpClient.get(
        _uri(
          '/api/apps/${Uri.encodeComponent(appId)}/${Uri.encodeComponent(version)}',
        ),
        headers: _headers,
      ),
    );
    if (body is! Map) {
      throw errors.AppCatalogException('定义响应格式不正确');
    }
    final rawDefinition = body['definition'];
    final definition = AppDefinition.tryParse(rawDefinition);
    final signature = body['signature'];
    if (definition == null || signature is! String || signature.isEmpty) {
      throw errors.AppCatalogException('定义或签名缺失');
    }
    if (definition.source != AppSource.adminPublic) {
      throw errors.AppCatalogException('公共应用来源标识不正确');
    }
    if (verify) {
      final publicKey = await fetchPublicKey();
      final ok = await verifyAppDefinitionSignature(
        definition: rawDefinition,
        signature: signature,
        publicKey: publicKey,
      );
      if (!ok) {
        throw errors.AppCatalogException('定义签名校验失败，已拒绝使用');
      }
    }
    final revoked = body['revoked'] == true;
    final at = body['revokedAt'];
    return SignedAppDefinition(
      definition: definition,
      signature: signature,
      revoked: revoked,
      revokedReason: body['revokedReason'] is String
          ? body['revokedReason'] as String
          : '',
      updatedAtMs: at is num ? at.toInt() : 0,
    );
  }

  Future<AppArtifactInfo> fetchArtifact(
    String appId,
    String version,
    String platform,
    String arch,
  ) async {
    final path =
        '/api/apps/${Uri.encodeComponent(appId)}/${Uri.encodeComponent(version)}/artifact';
    final body = _decodeJson(
      await httpClient.get(
        _uri(path, <String, String>{'platform': platform, 'arch': arch}),
        headers: _headers,
      ),
    );
    final info = AppArtifactInfo.tryParse(body);
    if (info == null) {
      throw errors.AppCatalogException('产物元数据响应格式不正确');
    }
    return info;
  }

  /// 下载 managed 产物。external 产物请走安装器的多镜像下载链路。
  Future<Uint8List> downloadManagedArtifact(
    String appId,
    String version,
    String platform,
    String arch,
  ) async {
    final info = await fetchArtifact(appId, version, platform, arch);
    if (!info.isManaged || info.downloadUrl.isEmpty) {
      throw errors.AppCatalogException('该产物没有托管下载源');
    }
    final response = await httpClient.get(
      _uri(info.downloadUrl),
      headers: _headers,
    );
    if (response.statusCode != 200) {
      throw errors.AppCatalogException('托管产物下载失败：HTTP ${response.statusCode}');
    }
    return response.bodyBytes;
  }
}
