/// 账号应用清单的客户端同步（P3）。
///
/// 只同步“选择 + 版本锁 + 个人定义”，不同步二进制、不同步 InstallState。
/// 写入必须带 baseRevision；服务端 revision 前进时抛 [AppManifestConflictException]，
/// 由调用方用 diffManifests / mergeManifestConflict 处理，不静默覆盖。
library;

import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import 'app_center_exception.dart';
import 'app_manifest_sync.dart';
import 'user_manifest.dart';

/// 一次拉取的结果；[fromCache] 为 true 表示网络不可用，使用的是上次缓存。
class ManifestFetchResult {
  const ManifestFetchResult({
    required this.manifest,
    required this.revision,
    this.fromCache = false,
  });

  final UserManifest manifest;
  final int revision;
  final bool fromCache;
}

class AppManifestService {
  AppManifestService({
    required this.baseUrl,
    required this.httpClient,
    this.bearerToken,
    this.terminalId,
    this.terminalToken,
    this.cacheFilePath,
  });

  final String baseUrl;
  final http.Client httpClient;
  final String? bearerToken;
  final String? terminalId;
  final String? terminalToken;

  /// 传 null 表示不启用本地缓存。
  final String? cacheFilePath;

  Map<String, String> get _headers {
    final headers = <String, String>{
      'accept': 'application/json',
      'user-agent': 'dobuilder-app-manifest/1',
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

  Uri _uri() {
    final base = baseUrl.endsWith('/')
        ? baseUrl.substring(0, baseUrl.length - 1)
        : baseUrl;
    return Uri.parse('$base/api/apps/manifest');
  }

  Object _decode(http.Response response) {
    try {
      return jsonDecode(response.body);
    } catch (_) {
      throw const AppManifestException('服务端返回了非法 JSON');
    }
  }

  /// 拉取账号清单。网络失败时回退本地缓存，并标记 [ManifestFetchResult.fromCache]。
  Future<ManifestFetchResult> fetch() async {
    try {
      final requestHeaders = <String, String>{..._headers};
      final response = await httpClient
          .get(_uri(), headers: requestHeaders)
          .timeout(const Duration(seconds: 30));
      if (response.statusCode != 200) {
        final body = _decode(response);
        final reason = body is Map && body['error'] is String
            ? body['error'] as String
            : 'HTTP ${response.statusCode}';
        throw AppManifestException(reason);
      }
      final body = _decode(response);
      if (body is! Map) {
        throw const AppManifestException('清单响应格式错误');
      }
      final revision = body['revision'] is num
          ? (body['revision'] as num).toInt()
          : 0;
      // 新账号：服务端返回 manifest=null，按空清单处理，不报错。
      final parsed = UserManifest.tryParse(body['manifest']);
      final manifest = UserManifest(
        revision: revision == 0 ? 1 : revision,
        entries: parsed.entries,
        personalDefinitions: parsed.personalDefinitions,
        lock: parsed.lock,
      );
      final result = ManifestFetchResult(
        manifest: manifest,
        revision: revision,
      );
      await writeCache(result.manifest);
      return result;
    } catch (error) {
      final cached = await readCache();
      if (cached != null) {
        return ManifestFetchResult(
          manifest: cached,
          revision: cached.revision,
          fromCache: true,
        );
      }
      if (error is AppManifestException) {
        rethrow;
      }
      throw AppManifestException('无法连接应用中心：$error');
    }
  }

  /// 写入清单；返回服务端确认后的新清单（revision 已更新）。
  Future<UserManifest> save(
    UserManifest manifest, {
    required int baseRevision,
  }) async {
    final clean = stripLocalFromManifest(manifest);
    final requestHeaders = <String, String>{
      ..._headers,
      'content-type': 'application/json; charset=utf-8',
    };
    final response = await httpClient
        .put(
          _uri(),
          headers: requestHeaders,
          body: jsonEncode(<String, dynamic>{
            'baseRevision': baseRevision,
            'manifest': clean.toJson(),
          }),
        )
        .timeout(const Duration(seconds: 30));

    final body = _decode(response);
    if (response.statusCode == 409) {
      final remote = body is Map
          ? UserManifest.tryParse(body['manifest'])
          : const UserManifest();
      final remoteRevision = body is Map && body['revision'] is num
          ? (body['revision'] as num).toInt()
          : 0;
      throw AppManifestConflictException(
        local: clean,
        remote: remote,
        remoteRevision: remoteRevision,
        diff: diffManifests(clean, remote),
      );
    }
    if (response.statusCode != 200) {
      final reason = body is Map && body['error'] is String
          ? body['error'] as String
          : 'HTTP ${response.statusCode}';
      throw AppManifestException(reason);
    }
    if (body is! Map) {
      throw const AppManifestException('写入响应格式错误');
    }
    final revision = body['revision'] is num
        ? (body['revision'] as num).toInt()
        : 0;
    final saved = UserManifest.tryParse(body['manifest']);
    // 保留服务端回传的完整清单（entries / lock / 个人定义），只以响应里的
    // revision 为准；旧实现只取 revision，会让保存后界面看到空清单。
    final confirmed = UserManifest(
      revision: revision == 0 ? saved.revision : revision,
      entries: saved.entries,
      personalDefinitions: saved.personalDefinitions,
      lock: saved.lock,
    );
    await writeCache(confirmed);
    return confirmed;
  }

  Future<UserManifest?> readCache() async {
    final path = cacheFilePath;
    if (path == null || path.isEmpty) {
      return null;
    }
    try {
      final file = File(path);
      if (!await file.exists()) {
        return null;
      }
      final parsed = UserManifest.tryParse(
        jsonDecode(await file.readAsString()),
      );
      return parsed.entries.isEmpty &&
              parsed.personalDefinitions.isEmpty &&
              parsed.revision == 1
          ? null
          : parsed;
    } catch (_) {
      // 缓存损坏等价于没有缓存，不把异常暴露给 UI。
      return null;
    }
  }

  Future<void> writeCache(UserManifest manifest) async {
    final path = cacheFilePath;
    if (path == null || path.isEmpty) {
      return;
    }
    final target = File(path);
    final temp = File('$path.tmp');
    await temp.writeAsString(jsonEncode(manifest.toJson()), flush: true);
    if (await target.exists()) {
      await target.delete();
    }
    await temp.rename(target.path);
  }
}
