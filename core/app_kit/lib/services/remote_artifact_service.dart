import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import '../core/app_logger.dart';
import '../models/project_artifact_status.dart';
import '../models/project_capability.dart';
import 'github_access.dart';
import 'git_status_service.dart';

/// 检查 GitHub 产物失败（网络、鉴权、限流、返回格式等），消息已脱敏。
class RemoteArtifactException implements Exception {
  const RemoteArtifactException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// 只读查询「本地 HEAD 在 GitHub Actions 上有没有对应产物」。
///
/// 不触发构建、不下载产物、不做任何 Git 写操作。与远程构建共用凭据链
/// （[GitHubCredentialResolver]）；来源与预期平台由工程清单声明。
class RemoteArtifactService {
  RemoteArtifactService({
    http.Client? client,
    GitProcessRunner? git,
    GitHubCredentialResolver? credentials,
    this.timeout = const Duration(seconds: 15),
    this.apiBase = 'https://api.github.com',
  }) : _client = client ?? http.Client(),
       _git = git ?? const SystemGitProcessRunner(),
       _credentials = credentials ?? GitHubCredentialResolver();

  final http.Client _client;
  final GitProcessRunner _git;
  final GitHubCredentialResolver _credentials;
  final Duration timeout;
  final String apiBase;

  static const String _tag = 'RemoteArtifact';

  /// 执行一次检查：本地 HEAD → workflow 最新运行 → 运行产物 / 平台齐全度。
  Future<RemoteArtifactCheck> check(
    String projectPath,
    ArtifactsLifecycle source,
  ) async {
    final result = await _runCheck(projectPath, source);
    AppLogger.instance.debug(
      _tag,
      '检查远端产物 ${source.workflow} → ${result.state.name}'
      '（${result.repo.isEmpty ? '未解析仓库' : result.repo}）',
    );
    return result;
  }

  Future<RemoteArtifactCheck> _runCheck(
    String projectPath,
    ArtifactsLifecycle source,
  ) async {
    final sourceKey = source.cacheKey;
    var headCommit = '';
    var repo = '';
    try {
      final head = await _git.run([
        '-C',
        projectPath,
        'rev-parse',
        '--verify',
        'HEAD',
      ]);
      if (!head.succeeded || head.stdout.trim().isEmpty) {
        return RemoteArtifactCheck.failure(
          error: '当前工程不是 Git 仓库或还没有提交，无法检查 GitHub 产物。',
          sourceKey: sourceKey,
          workflow: source.workflow,
        );
      }
      headCommit = head.stdout.trim().toLowerCase();
      repo = await resolveGitHubRepo(
        git: _git,
        projectPath: projectPath,
        configured: source.repo,
      );
      final credential = await _credentials.resolve();
      final workflow = _workflowFileName(source.workflow);
      final run = await _latestRun(
        repo: repo,
        workflow: workflow,
        commit: headCommit,
        ref: source.ref,
        credential: credential,
      );
      if (run == null) {
        return RemoteArtifactCheck.success(
          sourceKey: sourceKey,
          headCommit: headCommit,
          repo: repo,
          workflow: workflow,
          targets: [
            for (final target in source.targets)
              RemoteArtifactTargetResult(
                platform: target.platform,
                artifact: target.artifact,
                state: RemoteArtifactTargetState.noRun,
              ),
          ],
        );
      }
      final info = RemoteArtifactRun(
        id: run.id,
        url: run.url,
        status: run.status,
        conclusion: run.conclusion,
        event: run.event,
        branch: run.branch,
        createdAt: run.createdAt,
      );
      if (!info.isCompleted) {
        return RemoteArtifactCheck.success(
          sourceKey: sourceKey,
          headCommit: headCommit,
          repo: repo,
          workflow: workflow,
          run: info,
          targets: [
            for (final target in source.targets)
              RemoteArtifactTargetResult(
                platform: target.platform,
                artifact: target.artifact,
                state: RemoteArtifactTargetState.building,
              ),
          ],
        );
      }
      if (info.conclusion != 'success') {
        return RemoteArtifactCheck.success(
          sourceKey: sourceKey,
          headCommit: headCommit,
          repo: repo,
          workflow: workflow,
          run: info,
          targets: [
            for (final target in source.targets)
              RemoteArtifactTargetResult(
                platform: target.platform,
                artifact: target.artifact,
                state: RemoteArtifactTargetState.failed,
              ),
          ],
        );
      }
      final artifacts = await _listArtifacts(
        repo: repo,
        runId: info.id,
        credential: credential,
      );
      final byName = <String, _ArtifactInfo>{
        for (final artifact in artifacts) artifact.name: artifact,
      };
      return RemoteArtifactCheck.success(
        sourceKey: sourceKey,
        headCommit: headCommit,
        repo: repo,
        workflow: workflow,
        run: info,
        targets: [
          for (final target in source.targets)
            _targetResult(target, byName[target.artifact]),
        ],
      );
    } on GitHubRepoException catch (error) {
      return RemoteArtifactCheck.failure(
        error: error.message,
        sourceKey: sourceKey,
        headCommit: headCommit,
        repo: repo,
        workflow: source.workflow,
      );
    } on GitHubCredentialException catch (error) {
      return RemoteArtifactCheck.failure(
        error: error.message,
        sourceKey: sourceKey,
        headCommit: headCommit,
        repo: repo,
        workflow: source.workflow,
      );
    } on RemoteArtifactException catch (error) {
      return RemoteArtifactCheck.failure(
        error: error.message,
        sourceKey: sourceKey,
        headCommit: headCommit,
        repo: repo,
        workflow: source.workflow,
      );
    } on Object catch (error, stackTrace) {
      AppLogger.instance.error(
        _tag,
        '检查 GitHub 产物失败：$projectPath',
        error: error,
        stackTrace: stackTrace,
      );
      return RemoteArtifactCheck.failure(
        error: '检查 GitHub 产物失败：${_safeMessage('$error')}',
        sourceKey: sourceKey,
        headCommit: headCommit,
        repo: repo,
        workflow: source.workflow,
      );
    }
  }

  RemoteArtifactTargetResult _targetResult(
    ArtifactTarget target,
    _ArtifactInfo? artifact,
  ) {
    if (artifact == null) {
      return RemoteArtifactTargetResult(
        platform: target.platform,
        artifact: target.artifact,
        state: RemoteArtifactTargetState.missing,
      );
    }
    return RemoteArtifactTargetResult(
      platform: target.platform,
      artifact: target.artifact,
      state: artifact.expired
          ? RemoteArtifactTargetState.expired
          : RemoteArtifactTargetState.ready,
      sizeBytes: artifact.sizeBytes,
      createdAt: artifact.createdAt,
    );
  }

  /// 取该提交在该 workflow 上的最新一次运行；没有返回 null。
  Future<_RunInfo?> _latestRun({
    required String repo,
    required String workflow,
    required String commit,
    required String ref,
    required GitHubCredential credential,
  }) async {
    final uri =
        Uri.parse(
          '$apiBase/repos/$repo/actions/workflows/'
          '${Uri.encodeComponent(workflow)}/runs',
        ).replace(
          queryParameters: <String, String>{
            'head_sha': commit,
            'per_page': '30',
          },
        );
    final body = await _getJson(uri, credential, action: '读取工作流运行');
    final rawRuns = body['workflow_runs'];
    if (rawRuns is! List) {
      throw const RemoteArtifactException('读取工作流运行失败：返回格式异常。');
    }
    final desiredRef = _normalizeRef(ref);
    final runs = <_RunInfo>[];
    for (final raw in rawRuns) {
      if (raw is! Map) {
        continue;
      }
      final run = _RunInfo.fromJson(raw);
      if (run == null || run.headSha.toLowerCase() != commit) {
        continue;
      }
      if (desiredRef.isNotEmpty && _normalizeRef(run.branch) != desiredRef) {
        continue;
      }
      runs.add(run);
    }
    if (runs.isEmpty) {
      return null;
    }
    runs.sort((a, b) {
      final byTime = (b.createdAt?.millisecondsSinceEpoch ?? 0).compareTo(
        a.createdAt?.millisecondsSinceEpoch ?? 0,
      );
      if (byTime != 0) {
        return byTime;
      }
      return _compareNumericId(b.id, a.id);
    });
    return runs.first;
  }

  /// 列出一次运行的全部 artifact；超出 100 个时继续翻页（最多 5 页）。
  Future<List<_ArtifactInfo>> _listArtifacts({
    required String repo,
    required String runId,
    required GitHubCredential credential,
  }) async {
    final artifacts = <_ArtifactInfo>[];
    for (var page = 1; page <= 5; page++) {
      final uri =
          Uri.parse('$apiBase/repos/$repo/actions/runs/$runId/artifacts')
              .replace(
                queryParameters: <String, String>{
                  'per_page': '100',
                  'page': '$page',
                },
              );
      final body = await _getJson(uri, credential, action: '读取运行产物');
      final rawArtifacts = body['artifacts'];
      if (rawArtifacts is! List) {
        throw const RemoteArtifactException('读取运行产物失败：返回格式异常。');
      }
      for (final raw in rawArtifacts) {
        if (raw is! Map) {
          continue;
        }
        final artifact = _ArtifactInfo.fromJson(raw);
        if (artifact != null) {
          artifacts.add(artifact);
        }
      }
      if (rawArtifacts.length < 100) {
        break;
      }
    }
    return artifacts;
  }

  Future<Map<String, dynamic>> _getJson(
    Uri uri,
    GitHubCredential credential, {
    required String action,
  }) async {
    http.Response response;
    try {
      response = await _client
          .get(
            uri,
            headers: <String, String>{
              'accept': 'application/vnd.github+json',
              'authorization': 'Bearer ${credential.token}',
              'user-agent': 'DoBuilder/1.0',
              'x-github-api-version': '2022-11-28',
            },
          )
          .timeout(timeout);
    } on TimeoutException {
      throw RemoteArtifactException('$action超时，请检查网络。');
    } on SocketException catch (error) {
      throw RemoteArtifactException('无法连接 GitHub：${error.message}');
    } on http.ClientException catch (error) {
      throw RemoteArtifactException('无法连接 GitHub：${error.message}');
    }
    if (response.statusCode < 200 || response.statusCode >= 300) {
      final detail = _safeMessage(response.body);
      final hint = switch (response.statusCode) {
        401 => 'GitHub 令牌无效或已过期',
        403 => 'GitHub 权限不足或触发限流',
        404 => 'GitHub 仓库、工作流或运行不存在，或没有权限',
        _ => 'GitHub 返回 HTTP ${response.statusCode}',
      };
      throw RemoteArtifactException(
        '$action失败：$hint${detail.isEmpty ? '' : '（$detail）'}',
      );
    }
    try {
      final decoded = jsonDecode(
        utf8.decode(response.bodyBytes, allowMalformed: true),
      );
      if (decoded is! Map) {
        throw const FormatException('not a json object');
      }
      return Map<String, dynamic>.from(decoded);
    } on FormatException {
      throw RemoteArtifactException('$action返回格式异常。');
    }
  }

  String _safeMessage(String body) {
    var text = body.length > 300 ? body.substring(0, 300) : body;
    text = text.replaceAll(
      // ghp_ 经典 PAT / gho_ OAuth / ghu_ 用户令牌 / ghs_ 安装令牌 / ghr_ 刷新令牌
      RegExp(r'gh[pousr]_[A-Za-z0-9_]+|github_pat_[A-Za-z0-9_]+'),
      '[redacted]',
    );
    return text;
  }
}

String _workflowFileName(String workflow) {
  final trimmed = workflow.trim();
  final index = trimmed.lastIndexOf('/');
  return index >= 0 ? trimmed.substring(index + 1) : trimmed;
}

String _normalizeRef(String ref) {
  var value = ref.trim();
  for (final prefix in const ['refs/heads/', 'refs/tags/']) {
    if (value.startsWith(prefix)) {
      value = value.substring(prefix.length);
      break;
    }
  }
  return value.toLowerCase();
}

int _compareNumericId(String a, String b) {
  final left = int.tryParse(a);
  final right = int.tryParse(b);
  if (left != null && right != null) {
    return left.compareTo(right);
  }
  return a.compareTo(b);
}

class _RunInfo {
  const _RunInfo({
    required this.id,
    required this.url,
    required this.status,
    required this.conclusion,
    required this.event,
    required this.branch,
    required this.createdAt,
    required this.headSha,
  });

  final String id;
  final String url;
  final String status;
  final String conclusion;
  final String event;
  final String branch;
  final DateTime? createdAt;
  final String headSha;

  static _RunInfo? fromJson(Map raw) {
    String text(Object? value) =>
        value is String ? value.trim() : '${value ?? ''}'.trim();
    final id = text(raw['id']);
    if (id.isEmpty) {
      return null;
    }
    return _RunInfo(
      id: id,
      url: text(raw['html_url']),
      status: text(raw['status']),
      conclusion: text(raw['conclusion']),
      event: text(raw['event']),
      branch: text(raw['head_branch']),
      createdAt: DateTime.tryParse(text(raw['created_at'])),
      headSha: text(raw['head_sha']),
    );
  }
}

class _ArtifactInfo {
  const _ArtifactInfo({
    required this.name,
    required this.expired,
    required this.sizeBytes,
    required this.createdAt,
  });

  final String name;
  final bool expired;
  final int sizeBytes;
  final DateTime? createdAt;

  static _ArtifactInfo? fromJson(Map raw) {
    final rawName = raw['name'];
    final name = rawName is String ? rawName.trim() : '';
    if (name.isEmpty) {
      return null;
    }
    final rawSize = raw['size_in_bytes'];
    final sizeBytes = rawSize is int ? rawSize : 0;
    final rawCreated = raw['created_at'];
    return _ArtifactInfo(
      name: name,
      expired: raw['expired'] == true,
      sizeBytes: sizeBytes,
      createdAt: rawCreated is String ? DateTime.tryParse(rawCreated) : null,
    );
  }
}
