import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import 'config.dart';
import 'errors.dart';
import 'models.dart';

/// GitHub 只读/发布接口的最小集合；发布编排只依赖它，测试可以注入假实现。
abstract interface class GitHubApi {
  Future<GitHubRepoInfo?> getRepo(String repo);

  Future<GitHubRepoInfo> createFromTemplate({
    required String owner,
    required String name,
    required String templateRepo,
    bool privateRepo = true,
    String description = '',
  });

  Future<List<WorkflowRunInfo>> listRunsForTag(
    String repo,
    String tag, {
    String? headSha,
    int perPage = 50,
  });

  Future<WorkflowRunInfo> getRun(String repo, int runId);

  Future<GitHubReleaseInfo?> getReleaseByTag(String repo, String tag);

  Future<List<int>> downloadAsset(
    ReleaseAssetInfo asset, {
    int maxBytes = 2 * 1024 * 1024,
  });

  Future<String> currentUserLogin();
}

/// GitHub REST 客户端。
///
/// 只做发布需要的那几个端点：仓库、模板生成、Actions run、Release、资产下载。
/// 令牌不写日志；所有错误消息都经过 [redact]。
final class GitHubClient implements GitHubApi {
  GitHubClient({
    required this.token,
    http.Client? client,
    this.apiBase = defaultGitHubApiBase,
    this.timeout = const Duration(seconds: 30),
  }) : _client = client ?? http.Client(),
       _ownsClient = client == null;

  final String token;
  final String apiBase;
  final Duration timeout;
  final http.Client _client;
  final bool _ownsClient;

  static const String _userAgent = 'DoBuilder-PluginPublish/1.0';

  void close() {
    if (_ownsClient) {
      _client.close();
    }
  }

  @override
  Future<GitHubRepoInfo?> getRepo(String repo) async {
    final response = await _get('/repos/$repo');
    if (response.statusCode == 404) {
      return null;
    }
    _ensureSuccess(response, action: '读取仓库 $repo');
    final map = _decodeMap(response);
    return _repoInfo(map);
  }

  @override
  Future<GitHubRepoInfo> createFromTemplate({
    required String owner,
    required String name,
    required String templateRepo,
    bool privateRepo = true,
    String description = '',
  }) async {
    final template = templateRepo.trim();
    final parts = template.split('/');
    if (parts.length != 2 || parts.any((part) => part.trim().isEmpty)) {
      throw PluginPublishException(
        '模板仓库要写成 owner/name：$template',
        code: 'usage',
        exitCode: 2,
      );
    }
    final response = await _post(
      '/repos/${parts[0].trim()}/${parts[1].trim()}/generate',
      body: <String, Object?>{
        'owner': owner.trim(),
        'name': name.trim(),
        'description': description.trim(),
        'private': privateRepo,
        'include_all_branches': false,
      },
    );
    if (response.statusCode == 404) {
      throw GitHubException(
        '模板仓库不存在或没有标成 Template repository：$template',
        statusCode: 404,
        code: 'template_not_found',
      );
    }
    if (response.statusCode == 422) {
      throw GitHubException(
        '建仓被拒绝：仓库名可能已存在、与保留名冲突或参数不合规'
        '（${_detail(response)}）',
        statusCode: 422,
        code: 'repo_invalid',
      );
    }
    _ensureSuccess(response, action: '从模板创建仓库');
    return _repoInfo(_decodeMap(response));
  }

  @override
  Future<List<WorkflowRunInfo>> listRunsForTag(
    String repo,
    String tag, {
    String? headSha,
    int perPage = 50,
  }) async {
    final uri = Uri.parse('$apiBase/repos/$repo/actions/runs').replace(
      queryParameters: <String, String>{
        'event': 'push',
        'per_page': '${perPage.clamp(1, 100)}',
      },
    );
    final response = await _getUri(uri);
    _ensureSuccess(response, action: '读取 Actions runs');
    final map = _decodeMap(response);
    final rawRuns = map['workflow_runs'];
    if (rawRuns is! List) {
      return const <WorkflowRunInfo>[];
    }
    final result = <WorkflowRunInfo>[];
    for (final raw in rawRuns) {
      final item = _asStringMap(raw);
      if (item == null) {
        continue;
      }
      final branch = _string(item['head_branch']) ?? '';
      final sha = _string(item['head_sha']) ?? '';
      if (branch != tag && (headSha == null || sha != headSha)) {
        continue;
      }
      if (headSha != null && sha != headSha) {
        continue;
      }
      final run = _runInfo(item);
      if (run != null) {
        result.add(run);
      }
    }
    result.sort((a, b) {
      final left = a.createdAt?.millisecondsSinceEpoch ?? 0;
      final right = b.createdAt?.millisecondsSinceEpoch ?? 0;
      return right.compareTo(left);
    });
    return result;
  }

  @override
  Future<WorkflowRunInfo> getRun(String repo, int runId) async {
    final response = await _get('/repos/$repo/actions/runs/$runId');
    _ensureSuccess(response, action: '读取 Actions run $runId');
    final run = _runInfo(_decodeMap(response));
    if (run == null) {
      throw GitHubException('Actions run $runId 返回格式异常', code: 'bad_response');
    }
    return run;
  }

  @override
  Future<GitHubReleaseInfo?> getReleaseByTag(String repo, String tag) async {
    final response = await _get(
      '/repos/$repo/releases/tags/${Uri.encodeComponent(tag)}',
    );
    if (response.statusCode == 404) {
      return null;
    }
    _ensureSuccess(response, action: '读取 Release $tag');
    final map = _decodeMap(response);
    final assets = <ReleaseAssetInfo>[];
    final rawAssets = map['assets'];
    if (rawAssets is List) {
      for (final raw in rawAssets) {
        final item = _asStringMap(raw);
        if (item == null) {
          continue;
        }
        final name = _string(item['name']);
        final url = _string(item['url']);
        if (name == null || name.isEmpty || url == null || url.isEmpty) {
          continue;
        }
        assets.add(
          ReleaseAssetInfo(
            name: name,
            size: _int(item['size']) ?? 0,
            apiUrl: url,
            browserUrl: _string(item['browser_download_url']) ?? '',
          ),
        );
      }
    }
    return GitHubReleaseInfo(
      tagName: _string(map['tag_name']) ?? tag,
      htmlUrl: _string(map['html_url']) ?? '',
      assets: assets,
    );
  }

  @override
  Future<List<int>> downloadAsset(
    ReleaseAssetInfo asset, {
    int maxBytes = 2 * 1024 * 1024,
  }) async {
    final response = await _send(
      'GET',
      Uri.parse(asset.apiUrl),
      accept: 'application/octet-stream',
    );
    _ensureSuccess(response, action: '下载资产 ${asset.name}');
    if (response.bodyBytes.length > maxBytes) {
      throw GitHubException(
        '资产 ${asset.name} 超过大小上限（${maxBytes ~/ 1024} KB）',
        code: 'asset_too_large',
      );
    }
    return response.bodyBytes;
  }

  @override
  Future<String> currentUserLogin() async {
    final response = await _get('/user');
    _ensureSuccess(response, action: '读取 GitHub 账号');
    final login = _string(_decodeMap(response)['login']);
    if (login == null || login.isEmpty) {
      throw const GitHubException('GitHub /user 返回格式异常', code: 'bad_response');
    }
    return login;
  }

  Future<http.Response> _get(String path) =>
      _send('GET', Uri.parse('$apiBase$path'));

  Future<http.Response> _getUri(Uri uri) => _send('GET', uri);

  Future<http.Response> _post(
    String path, {
    required Map<String, Object?> body,
  }) => _send('POST', Uri.parse('$apiBase$path'), body: jsonEncode(body));

  Future<http.Response> _send(
    String method,
    Uri uri, {
    String? body,
    String accept = 'application/vnd.github+json',
  }) async {
    final request = http.Request(method, uri)
      ..headers.addAll(<String, String>{
        'accept': accept,
        if (token.trim().isNotEmpty) 'authorization': 'Bearer ${token.trim()}',
        'user-agent': _userAgent,
        'x-github-api-version': '2022-11-28',
        if (body != null) 'content-type': 'application/json',
      });
    if (body != null) {
      request.body = body;
    }
    try {
      final streamed = await _client.send(request).timeout(timeout);
      return await http.Response.fromStream(streamed);
    } on TimeoutException {
      throw const GitHubException('连接 GitHub 超时，请检查网络', code: 'network');
    } on SocketException catch (error) {
      throw GitHubException('无法连接 GitHub：${redact('$error')}', code: 'network');
    } on http.ClientException catch (error) {
      throw GitHubException('无法连接 GitHub：${redact('$error')}', code: 'network');
    }
  }

  void _ensureSuccess(http.Response response, {required String action}) {
    if (response.statusCode >= 200 && response.statusCode < 300) {
      return;
    }
    final detail = _detail(response);
    final code = switch (response.statusCode) {
      401 => 'auth',
      403 => 'forbidden',
      404 => 'not_found',
      409 => 'conflict',
      422 => 'invalid',
      429 => 'rate_limited',
      _ => 'http_error',
    };
    final hint = switch (response.statusCode) {
      401 => 'GitHub 令牌无效或已过期',
      403 => 'GitHub 权限不足或触发限流',
      404 => 'GitHub 资源不存在',
      422 => 'GitHub 拒绝了请求参数',
      _ => 'GitHub 返回 HTTP ${response.statusCode}',
    };
    throw GitHubException(
      '$action 失败：$hint${detail.isEmpty ? '' : '（$detail）'}',
      statusCode: response.statusCode,
      code: code,
    );
  }

  String _detail(http.Response response) {
    final text = _tryDecodeText(response);
    if (text == null) {
      return '';
    }
    final map = _asStringMap(text);
    final message = map == null ? null : _string(map['message']);
    return redact(message ?? '').trim();
  }

  Map<String, Object?> _decodeMap(http.Response response) {
    final decoded = _tryDecode(response);
    final map = _asStringMap(decoded);
    if (map == null) {
      throw const GitHubException('GitHub 返回的不是 JSON 对象', code: 'bad_response');
    }
    return map;
  }

  Object? _tryDecode(http.Response response) {
    try {
      return jsonDecode(utf8.decode(response.bodyBytes));
    } on FormatException {
      return null;
    }
  }

  Object? _tryDecodeText(http.Response response) {
    try {
      return jsonDecode(utf8.decode(response.bodyBytes));
    } on FormatException {
      return null;
    }
  }

  /// 令牌与常见 PAT 形态不进错误消息。
  static String redact(String text) {
    var result = text;
    final tokenPattern = RegExp(
      r'gh[pousr]_[A-Za-z0-9_]+|github_pat_[A-Za-z0-9_]+',
    );
    result = result.replaceAll(tokenPattern, '[redacted]');
    return result;
  }

  GitHubRepoInfo _repoInfo(Map<String, Object?> map) {
    final fullName = _string(map['full_name']);
    if (fullName == null || fullName.isEmpty) {
      throw const GitHubException(
        'GitHub 仓库返回缺少 full_name',
        code: 'bad_response',
      );
    }
    return GitHubRepoInfo(
      fullName: fullName,
      htmlUrl: _string(map['html_url']) ?? '',
      defaultBranch: _string(map['default_branch']) ?? 'main',
      private: map['private'] == true,
    );
  }

  WorkflowRunInfo? _runInfo(Map<String, Object?> map) {
    final id = _int(map['id']);
    if (id == null) {
      return null;
    }
    return WorkflowRunInfo(
      id: id,
      name: _string(map['name']) ?? '',
      status: _string(map['status']) ?? 'unknown',
      conclusion: _string(map['conclusion']),
      headBranch: _string(map['head_branch']) ?? '',
      headSha: _string(map['head_sha']) ?? '',
      htmlUrl: _string(map['html_url']) ?? '',
      createdAt: _dateTime(map['created_at']),
    );
  }
}

DateTime? _dateTime(Object? value) {
  if (value is! String || value.trim().isEmpty) {
    return null;
  }
  return DateTime.tryParse(value);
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
