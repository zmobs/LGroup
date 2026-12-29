import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import 'errors.dart';
import 'models.dart';

/// 市场管理接口的最小集合；发布编排只依赖它。
abstract interface class MarketApi {
  Future<List<MarketPluginSummary>> list({String query = '', int limit = 50});

  Future<MarketPluginDetail?> detail(String id);

  Future<MarketResolveInfo?> resolve(
    String id, {
    required String platform,
    required String arch,
  });

  /// 返回 `true` 表示新建登记；`false` 表示已登记（409，可继续 sync/publish）。
  Future<bool> register({
    required String id,
    required String name,
    required String description,
    required String repo,
  });

  Future<MarketSyncInfo> sync({
    required String id,
    required String tag,
    String? runId,
  });

  /// 本地打包直传：写入草稿版本的 manifest / ui（不经过 GitHub）。
  Future<void> putVersion({
    required String id,
    required String version,
    required Map<String, Object?> manifest,
    required Map<String, Object?> ui,
  });

  /// 本地打包直传：上传 zip 产物，返回市场登记的产物信息。
  Future<MarketArtifactInfo> putArtifact({
    required String id,
    required String version,
    required String target,
    required String sha256,
    required List<int> bytes,
  });

  Future<void> publish({required String id, required String version});

  Future<void> unpublish({required String id, required String version});

  Future<void> revoke({
    required String id,
    required String version,
    String reason = '',
  });

  /// 管理口令是否可用（`GET /api/market/admin/state`）。
  Future<void> adminState();
}

/// 市场访问凭据的提供者：`force` 表示绕过本地缓存强制刷新。
typedef MarketTokenProvider = Future<String> Function({bool force});

/// 插件市场 Worker 的管理客户端。
///
/// 读接口公开；写接口必须带 owner 账号会话（管理台登录 / `pluginctl login`）
/// 或应急的部署级 `ADMIN_TOKEN`（服务端需显式打开 `MARKET_ALLOW_ADMIN_TOKEN`）。
/// 凭据只放内存，不接受命令行参数。
final class MarketClient implements MarketApi {
  MarketClient({
    required this.serverUrl,
    this.adminToken = '',
    this.tokenProvider,
    http.Client? client,
    this.timeout = const Duration(seconds: 30),
  }) : _client = client ?? http.Client(),
       _ownsClient = client == null;

  final String serverUrl;
  final String adminToken;
  final MarketTokenProvider? tokenProvider;
  final Duration timeout;
  final http.Client _client;
  final bool _ownsClient;

  void close() {
    if (_ownsClient) {
      _client.close();
    }
  }

  @override
  Future<List<MarketPluginSummary>> list({
    String query = '',
    int limit = 50,
  }) async {
    final uri = Uri.parse('$serverUrl/api/market/plugins').replace(
      queryParameters: <String, String>{
        'limit': '${limit.clamp(1, 100)}',
        if (query.trim().isNotEmpty) 'q': query.trim(),
      },
    );
    final response = await _send('GET', uri);
    _ensureSuccess(response, action: '读取插件市场');
    final map = _decodeMap(response);
    final raw = map['plugins'];
    if (raw is! List) {
      throw const MarketException('插件市场返回的 plugins 不是数组', code: 'bad_response');
    }
    final result = <MarketPluginSummary>[];
    for (final item in raw) {
      final value = _asStringMap(item);
      if (value == null) {
        continue;
      }
      final id = _string(value['id']);
      if (id == null || id.isEmpty) {
        continue;
      }
      result.add(
        MarketPluginSummary(
          id: id,
          name: _string(value['name']) ?? id,
          description: _string(value['description']) ?? '',
          repo: _string(value['repo']) ?? '',
          version: _string(value['version']) ?? '',
          changelog: _string(value['changelog']) ?? '',
        ),
      );
    }
    return result;
  }

  @override
  Future<MarketPluginDetail?> detail(String id) async {
    final response = await _send(
      'GET',
      Uri.parse('$serverUrl/api/market/plugins/${Uri.encodeComponent(id)}'),
    );
    if (response.statusCode == 404) {
      return null;
    }
    _ensureSuccess(response, action: '读取插件详情');
    final map = _decodeMap(response);
    final plugin = _asStringMap(map['plugin']);
    final version = _asStringMap(map['version']);
    if (plugin == null || version == null) {
      throw const MarketException(
        '插件详情缺少 plugin / version',
        code: 'bad_response',
      );
    }
    final artifacts = <MarketArtifactInfo>[];
    final rawArtifacts = version['artifacts'];
    if (rawArtifacts is List) {
      for (final raw in rawArtifacts) {
        final item = _asStringMap(raw);
        if (item == null) {
          continue;
        }
        final platform = _string(item['platform']);
        final arch = _string(item['arch']);
        final sha = _string(item['sha256']);
        if (platform == null || arch == null || sha == null) {
          continue;
        }
        artifacts.add(
          MarketArtifactInfo(
            platform: platform,
            arch: arch,
            sha256: sha,
            size: _int(item['size']) ?? 0,
          ),
        );
      }
    }
    return MarketPluginDetail(
      id: _string(plugin['id']) ?? id,
      name: _string(plugin['name']) ?? id,
      repo: _string(plugin['repo']) ?? '',
      version: _string(version['version']) ?? '',
      hostApiVersion: _int(version['hostApiVersion']) ?? 1,
      uiSchemaVersion: _int(version['uiSchemaVersion']) ?? 1,
      publishedAt: _int(version['publishedAt']),
      artifacts: artifacts,
    );
  }

  @override
  Future<MarketResolveInfo?> resolve(
    String id, {
    required String platform,
    required String arch,
  }) async {
    final uri =
        Uri.parse(
          '$serverUrl/api/market/plugins/${Uri.encodeComponent(id)}/resolve',
        ).replace(
          queryParameters: <String, String>{
            'platform': platform,
            'arch': arch,
            'appApi': '1',
            'uiSchema': '1',
          },
        );
    final response = await _send('GET', uri);
    if (response.statusCode == 404) {
      return null;
    }
    _ensureSuccess(response, action: '校验市场版本');
    final map = _decodeMap(response);
    final artifact = _asStringMap(map['artifact']);
    if (artifact == null) {
      throw const MarketException(
        'resolve 结果缺少 artifact',
        code: 'bad_response',
      );
    }
    final resolvedVersion = _string(map['version']) ?? '';
    return MarketResolveInfo(
      pluginId: _string(map['pluginId']) ?? id,
      version: resolvedVersion,
      artifact: MarketArtifactInfo(
        platform: _string(artifact['platform']) ?? platform,
        arch: _string(artifact['arch']) ?? arch,
        sha256: _string(artifact['sha256']) ?? '',
        size: _int(artifact['size']) ?? 0,
      ),
    );
  }

  @override
  Future<bool> register({
    required String id,
    required String name,
    required String description,
    required String repo,
  }) async {
    final response = await _send(
      'POST',
      Uri.parse('$serverUrl/api/market/plugins'),
      body: <String, Object?>{
        'id': id,
        'name': name,
        'description': description,
        'repo': repo,
      },
      auth: true,
    );
    if (response.statusCode == 409) {
      return false;
    }
    _ensureSuccess(response, action: '登记插件');
    return true;
  }

  @override
  Future<MarketSyncInfo> sync({
    required String id,
    required String tag,
    String? runId,
  }) async {
    final response = await _send(
      'POST',
      Uri.parse(
        '$serverUrl/api/market/plugins/${Uri.encodeComponent(id)}/sync',
      ),
      body: <String, Object?>{
        'tag': tag,
        if (runId != null && runId.isNotEmpty) 'runId': runId,
      },
      auth: true,
    );
    _ensureSuccess(response, action: '同步 Release 到市场');
    final map = _decodeMap(response);
    final artifacts = <MarketArtifactInfo>[];
    final raw = map['artifacts'];
    if (raw is List) {
      for (final item in raw) {
        final value = _asStringMap(item);
        if (value == null) {
          continue;
        }
        final platform = _string(value['platform']);
        final arch = _string(value['arch']);
        final sha = _string(value['sha256']);
        if (platform == null || arch == null || sha == null) {
          continue;
        }
        artifacts.add(
          MarketArtifactInfo(
            platform: platform,
            arch: arch,
            sha256: sha,
            size: _int(value['size']) ?? 0,
          ),
        );
      }
    }
    return MarketSyncInfo(
      pluginId: _string(map['pluginId']) ?? id,
      version: _string(map['version']) ?? '',
      tag: _string(map['tag']) ?? tag,
      status: _string(map['status']) ?? 'draft',
      artifacts: artifacts,
    );
  }

  @override
  Future<void> putVersion({
    required String id,
    required String version,
    required Map<String, Object?> manifest,
    required Map<String, Object?> ui,
  }) async {
    final response = await _send(
      'PUT',
      Uri.parse(
        '$serverUrl/api/market/plugins/${Uri.encodeComponent(id)}'
        '/versions/${Uri.encodeComponent(version)}',
      ),
      body: <String, Object?>{'manifest': manifest, 'ui': ui},
      auth: true,
    );
    _ensureSuccess(response, action: '上传插件版本信息');
  }

  @override
  Future<MarketArtifactInfo> putArtifact({
    required String id,
    required String version,
    required String target,
    required String sha256,
    required List<int> bytes,
  }) async {
    final uri = Uri.parse(
      '$serverUrl/api/market/plugins/${Uri.encodeComponent(id)}'
      '/versions/${Uri.encodeComponent(version)}'
      '/artifacts/${Uri.encodeComponent(target)}',
    );
    final response = await _sendAuthenticated(
      () => http.Request('PUT', uri)
        ..headers.addAll(<String, String>{
          'accept': 'application/json',
          'user-agent': 'LGroup-PluginPublish/1.0',
          'content-type': 'application/zip',
          'x-plugin-sha256': sha256,
        })
        ..bodyBytes = bytes,
    );
    _ensureSuccess(response, action: '上传插件产物');
    final map = _decodeMap(response);
    final defaultPlatform = target == 'universal'
        ? 'universal'
        : target.split('-').first;
    final defaultArch = target == 'universal' ? 'any' : target.split('-').last;
    return MarketArtifactInfo(
      platform: _string(map['platform']) ?? defaultPlatform,
      arch: _string(map['arch']) ?? defaultArch,
      sha256: _string(map['sha256']) ?? sha256,
      size: _int(map['size']) ?? bytes.length,
    );
  }

  @override
  Future<void> publish({required String id, required String version}) {
    return _versionAction(id, version, 'publish', action: '上架');
  }

  @override
  Future<void> unpublish({required String id, required String version}) {
    return _versionAction(id, version, 'unpublish', action: '下架');
  }

  @override
  Future<void> revoke({
    required String id,
    required String version,
    String reason = '',
  }) {
    return _versionAction(
      id,
      version,
      'revoke',
      action: '撤销',
      body: <String, Object?>{'reason': reason.trim()},
    );
  }

  @override
  Future<void> adminState() async {
    final response = await _send(
      'GET',
      Uri.parse('$serverUrl/api/market/admin/state'),
      auth: true,
    );
    _ensureSuccess(response, action: '校验市场发布凭据');
  }

  Future<void> _versionAction(
    String id,
    String version,
    String pathAction, {
    required String action,
    Map<String, Object?>? body,
  }) async {
    final response = await _send(
      'POST',
      Uri.parse(
        '$serverUrl/api/market/plugins/${Uri.encodeComponent(id)}'
        '/versions/${Uri.encodeComponent(version)}/$pathAction',
      ),
      body: body,
      auth: true,
    );
    _ensureSuccess(response, action: action);
  }

  Future<http.Response> _send(
    String method,
    Uri uri, {
    Map<String, Object?>? body,
    bool auth = false,
  }) async {
    http.BaseRequest build() {
      final request = http.Request(method, uri)
        ..headers.addAll(<String, String>{
          'accept': 'application/json',
          'user-agent': 'LGroup-PluginPublish/1.0',
          if (body != null) 'content-type': 'application/json',
        });
      if (body != null) {
        request.body = jsonEncode(body);
      }
      return request;
    }

    if (!auth) {
      // 走管理台本机代理时，代理要求所有请求都带 CLI 口令；公开读接口
      // 本身不校验 Authorization，带上即可同时兼容直连与代理两条链路。
      final hasCredential =
          adminToken.trim().isNotEmpty || tokenProvider != null;
      if (!hasCredential) {
        return _sendRaw(build());
      }
    }
    return _sendAuthenticated(build);
  }

  /// 带凭据发送；owner 会话 token 快过期/已失效时强制刷新并重试一次。
  Future<http.Response> _sendAuthenticated(
    http.BaseRequest Function() build,
  ) async {
    var force = false;
    for (var attempt = 0; attempt < 2; attempt++) {
      final request = build();
      request.headers['authorization'] =
          'Bearer ${await _requireToken(force: force)}';
      final response = await _sendRaw(request);
      final retryable =
          response.statusCode == 401 || response.statusCode == 403;
      if (attempt == 0 && retryable && tokenProvider != null) {
        force = true;
        continue;
      }
      return response;
    }
    throw const MarketException('插件市场请求失败：凭据不可用', code: 'auth');
  }

  Future<http.Response> _sendRaw(http.BaseRequest request) async {
    try {
      final streamed = await _client.send(request).timeout(timeout);
      return await http.Response.fromStream(streamed);
    } on TimeoutException {
      throw const MarketException('连接插件市场超时，请检查网络', code: 'network');
    } on SocketException catch (error) {
      throw MarketException('无法连接插件市场：$error', code: 'network');
    } on http.ClientException catch (error) {
      throw MarketException('无法连接插件市场：$error', code: 'network');
    }
  }

  Future<String> _requireToken({bool force = false}) async {
    final provider = tokenProvider;
    if (provider != null) {
      final token = (await provider(force: force)).trim();
      if (token.isNotEmpty) {
        return token;
      }
    }
    final token = adminToken.trim();
    if (token.isNotEmpty) {
      return token;
    }
    throw const MarketException(
      '未登录插件市场：在管理台登录 owner 并在「CLI」分区生成本机 CLI 口令，'
      '或运行 pluginctl login（受限发布权限）；'
      'ADMIN_TOKEN 仅在服务端显式开启应急开关时可用',
      code: 'auth',
    );
  }

  void _ensureSuccess(http.Response response, {required String action}) {
    if (response.statusCode >= 200 && response.statusCode < 300) {
      return;
    }
    final detail = _errorMessage(response);
    final code = switch (response.statusCode) {
      401 || 403 => 'auth',
      404 => 'not_found',
      409 => 'conflict',
      413 => 'too_large',
      _ => 'http_error',
    };
    final hint = switch (response.statusCode) {
      401 => '未登录或登录已失效',
      403 => '登录账号无权发布（需要 owner 会话）',
      404 => '资源不存在',
      409 => '状态冲突',
      413 => '请求或产物过大',
      _ => '市场返回 HTTP ${response.statusCode}',
    };
    throw MarketException(
      '$action 失败：$hint${detail.isEmpty ? '' : '（$detail）'}',
      statusCode: response.statusCode,
      code: code,
    );
  }

  String _errorMessage(http.Response response) {
    try {
      final decoded = jsonDecode(utf8.decode(response.bodyBytes));
      final map = _asStringMap(decoded);
      final error = map == null ? null : _string(map['error']);
      return error?.trim() ?? '';
    } on FormatException {
      return '';
    }
  }

  Map<String, Object?> _decodeMap(http.Response response) {
    try {
      final decoded = jsonDecode(utf8.decode(response.bodyBytes));
      final map = _asStringMap(decoded);
      if (map != null) {
        return map;
      }
    } on FormatException {
      // 下面统一报格式错误。
    }
    throw const MarketException('插件市场返回的不是 JSON 对象', code: 'bad_response');
  }
}

Map<String, Object?>? _asStringMap(Object? value) {
  if (value is! Map) {
    return null;
  }
  final result = <String, Object?>{};
  for (final entry in value.entries) {
    final key = entry.key;
    if (key is String) {
      result[key] = entry.value;
    }
  }
  return result;
}

String? _string(Object? value) => value is String ? value : null;

int? _int(Object? value) {
  if (value is int) {
    return value;
  }
  if (value is num) {
    return value.toInt();
  }
  return null;
}
