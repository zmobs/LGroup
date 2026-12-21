import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

import '../core/app_logger.dart';
import '../models/project_capability.dart';
import 'github_access.dart';
import 'github_app_token_service.dart';
import 'git_status_service.dart';

/// GitHub Actions 构建阶段，供任务中心 / UI 展示进度。
enum GitHubBuildPhase {
  preparing(label: '准备中'),
  dispatching(label: '触发工作流'),
  waiting(label: '等待工作流'),
  downloading(label: '下载产物'),
  done(label: '完成'),
  failed(label: '失败'),
  cancelled(label: '已取消');

  const GitHubBuildPhase({required this.label});
  final String label;
}

/// 一次远程构建的运行信息；用于构建历史与任务详情（不含任何凭据）。
class GitHubRunInfo {
  const GitHubRunInfo({
    this.runId = '',
    this.runUrl = '',
    this.commit = '',
    this.conclusion = '',
  });

  final String runId;
  final String runUrl;
  final String commit;
  final String conclusion;

  Map<String, Object?> toJson() => {
    'runId': runId,
    'runUrl': runUrl,
    'commit': commit,
    'conclusion': conclusion,
  };

  static GitHubRunInfo? fromJson(Object? raw) {
    if (raw is! Map) {
      return null;
    }
    String text(Object? value) => value is String ? value : '';
    return GitHubRunInfo(
      runId: text(raw['runId']),
      runUrl: text(raw['runUrl']),
      commit: text(raw['commit']),
      conclusion: text(raw['conclusion']),
    );
  }
}

/// 远程构建失败。message 已经过脱敏，不含 token。
class GitHubBuildException implements Exception {
  const GitHubBuildException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// GitHub Actions 构建执行器。
///
/// 只做四件事：触发 workflow → 轮询 run → 下载 artifact → 解压落盘。
/// 业务逻辑（构建、上传什么）都在工程自己的 workflow 里；本服务不生成脚手架。
///
/// 凭据按本机链解析，绝不写入清单、日志或任务输出：
///   1. 环境变量 `DOBUILDER_GITHUB_TOKEN`
///   2. 保险箱里的 GitHub App（私钥签 JWT 换 1 小时安装令牌，见
///      `github_app_token_service.dart`；保险箱锁着时自动跳过）
///   3. `~/.config/dobuilder/github_token`
///   4. `git credential fill`（复用系统 Git 凭据）
class GitHubActionsService {
  GitHubActionsService({
    http.Client? client,
    GitProcessRunner? git,
    Map<String, String>? environment,
    Directory? homeDirectory,
    GitHubAppTokenService? appTokens,
    this.pollInterval = const Duration(seconds: 10),
    this.pollTimeout = const Duration(minutes: 30),
    this.httpTimeout = const Duration(seconds: 20),
  }) : _client = client ?? http.Client(),
       _git = git ?? const SystemGitProcessRunner(),
       _environment = environment ?? Platform.environment,
       _home = homeDirectory ?? defaultGitHubHomeDirectory(),
       _appTokens = appTokens ?? GitHubAppTokenService();

  final http.Client _client;
  final GitProcessRunner _git;
  final Map<String, String> _environment;
  final Directory _home;
  final GitHubAppTokenService _appTokens;
  final Duration pollInterval;
  final Duration pollTimeout;
  final Duration httpTimeout;

  late final GitHubCredentialResolver _credentialResolver =
      GitHubCredentialResolver(
        environment: _environment,
        appTokens: _appTokens,
        homeDirectory: _home,
        timeout: httpTimeout,
      );

  static const String _tag = 'GitHubActions';
  static const String _apiBase = 'https://api.github.com';

  /// 解析仓库标识 `owner/repo`。
  ///
  /// 优先用配置里的 [repo]，否则从 origin 解析（https / ssh 两种写法）。
  Future<String> resolveRepo(String projectPath, String configured) async {
    try {
      return await resolveGitHubRepo(
        git: _git,
        projectPath: projectPath,
        configured: configured,
      );
    } on GitHubRepoException catch (error) {
      throw GitHubBuildException(error.message);
    }
  }

  /// 解析凭据链。找不到时抛异常；返回时 token 只留在内存。
  Future<GitHubCredential> _resolveCredential() async {
    try {
      return await _credentialResolver.resolve();
    } on GitHubCredentialException catch (error) {
      throw GitHubBuildException(error.message);
    }
  }

  Map<String, String> _authHeaders(GitHubCredential credential) =>
      <String, String>{
        'accept': 'application/vnd.github+json',
        'authorization': 'Bearer ${credential.token}',
        'user-agent': 'DoBuilder/1.0',
        'x-github-api-version': '2022-11-28',
      };

  Future<http.Response> _send(
    String method,
    Uri uri,
    GitHubCredential credential, {
    Object? body,
  }) async {
    final headers = _authHeaders(credential);
    if (body != null) {
      headers['content-type'] = 'application/json';
    }
    try {
      final request = http.Request(method, uri)..headers.addAll(headers);
      if (body != null) {
        request.body = jsonEncode(body);
      }
      final response = await _client.send(request).timeout(httpTimeout);
      return await http.Response.fromStream(response);
    } on TimeoutException {
      throw const GitHubBuildException('GitHub API 请求超时，请检查网络。');
    } on SocketException catch (error) {
      throw GitHubBuildException('无法连接 GitHub：$error');
    }
  }

  /// 触发一次 workflow_dispatch。
  Future<void> _dispatch({
    required String repo,
    required GitHubBuildConfig config,
    required String ref,
    required GitHubCredential credential,
  }) async {
    final uri = Uri.parse(
      '$_apiBase/repos/$repo/actions/workflows/${config.workflow}/dispatches',
    );
    final response = await _send(
      'POST',
      uri,
      credential,
      body: <String, Object?>{
        'ref': ref,
        if (config.inputs.isNotEmpty) 'inputs': config.inputs,
      },
    );
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw GitHubBuildException(
        '触发工作流失败（HTTP ${response.statusCode}）：${_safeMessage(response.body)}',
      );
    }
  }

  /// 当前分支名；[configured] 非空时直接用它。
  Future<String> _resolveRef(String projectPath, String configured) async {
    if (configured.trim().isNotEmpty) {
      return configured.trim();
    }
    final result = await _git.run([
      '-C',
      projectPath,
      'rev-parse',
      '--abbrev-ref',
      'HEAD',
    ]);
    if (!result.succeeded || result.stdout.trim().isEmpty) {
      throw const GitHubBuildException('无法确定触发分支，请在清单里配置 ref。');
    }
    return result.stdout.trim();
  }

  /// 读取本地 HEAD commit，作为「这次构建基于哪份源码」的证据。
  Future<String> localHeadCommit(String projectPath) async {
    final result = await _git.run(['-C', projectPath, 'rev-parse', 'HEAD']);
    if (!result.succeeded || result.stdout.trim().isEmpty) {
      throw const GitHubBuildException('当前工程不是 Git 仓库或还没有提交，无法远程构建。');
    }
    return result.stdout.trim();
  }

  /// 找出本次触发的 run。用 `head_sha + ref + 触发时刻` 定位，避免复用旧 run。
  Future<Map<String, dynamic>?> _findRun({
    required String repo,
    required GitHubBuildConfig config,
    required String commit,
    required String ref,
    required DateTime triggeredAt,
    required GitHubCredential credential,
  }) async {
    final uri = Uri.parse(
      '$_apiBase/repos/$repo/actions/workflows/${config.workflow}/runs'
      '?event=workflow_dispatch&per_page=30',
    );
    final response = await _send('GET', uri, credential);
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw GitHubBuildException(
        '查询工作流运行失败（HTTP ${response.statusCode}）：${_safeMessage(response.body)}',
      );
    }
    final decoded = jsonDecode(response.body);
    if (decoded is! Map || decoded['workflow_runs'] is! List) {
      return null;
    }
    Map<String, dynamic>? fallback;
    for (final item in decoded['workflow_runs'] as List) {
      if (item is! Map) {
        continue;
      }
      final itemCommit = '${item['head_sha'] ?? ''}';
      final itemRef = '${item['head_branch'] ?? ''}';
      if (itemCommit != commit || (ref.isNotEmpty && itemRef != ref)) {
        continue;
      }
      fallback ??= Map<String, dynamic>.from(item);
      final createdAt = DateTime.tryParse('${item['created_at'] ?? ''}');
      if (createdAt != null &&
          !createdAt.isBefore(
            triggeredAt.subtract(const Duration(seconds: 30)),
          )) {
        return Map<String, dynamic>.from(item);
      }
    }
    return fallback;
  }

  Future<Map<String, dynamic>> _pollRun({
    required String repo,
    required int runId,
    required GitHubCredential credential,
    required void Function(GitHubBuildPhase phase, String detail) onPhase,
    required Future<bool> Function() shouldCancel,
  }) async {
    final deadline = DateTime.now().add(pollTimeout);
    while (DateTime.now().isBefore(deadline)) {
      if (await shouldCancel()) {
        await _cancelRun(repo: repo, runId: runId, credential: credential);
        throw const GitHubBuildException('远程构建已取消。');
      }
      final uri = Uri.parse('$_apiBase/repos/$repo/actions/runs/$runId');
      final response = await _send('GET', uri, credential);
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw GitHubBuildException(
          '查询构建状态失败（HTTP ${response.statusCode}）：${_safeMessage(response.body)}',
        );
      }
      final decoded = jsonDecode(response.body);
      if (decoded is! Map) {
        throw const GitHubBuildException('构建状态返回格式错误。');
      }
      final status = '${decoded['status'] ?? ''}';
      onPhase(GitHubBuildPhase.waiting, '工作流状态：$status');
      if (status == 'completed') {
        return Map<String, dynamic>.from(decoded);
      }
      await Future<void>.delayed(pollInterval);
    }
    throw const GitHubBuildException('等待远程构建超时。');
  }

  Future<void> _cancelRun({
    required String repo,
    required int runId,
    required GitHubCredential credential,
  }) async {
    final uri = Uri.parse('$_apiBase/repos/$repo/actions/runs/$runId/cancel');
    try {
      await _send('POST', uri, credential);
    } on Object catch (error) {
      AppLogger.instance.warn(_tag, '取消远程构建失败', error: error);
    }
  }

  /// 由任务中心 / UI 主动取消一个正在进行的远程构建。
  Future<void> cancelRemoteRun({
    required String repo,
    required String runId,
  }) async {
    final parsed = int.tryParse(runId);
    if (parsed == null) {
      return;
    }
    try {
      final credential = await _resolveCredential();
      await _cancelRun(repo: repo, runId: parsed, credential: credential);
    } on Object catch (error) {
      AppLogger.instance.warn(_tag, '主动取消远程构建失败', error: error);
    }
  }

  /// 下载指定 artifact 并解压到落点，返回解压出的文件绝对路径列表。
  ///
  /// 解压时逐条校验路径不越出落点，防止恶意 artifact 写入工程外。
  Future<List<String>> _downloadArtifact({
    required String repo,
    required Map<String, dynamic> run,
    required GitHubBuildConfig config,
    required String projectPath,
    required String environment,
    required GitHubCredential credential,
  }) async {
    final runId = '${run['id'] ?? ''}';
    final artifactsUri = Uri.parse(
      '$_apiBase/repos/$repo/actions/runs/$runId/artifacts?per_page=100',
    );
    final listResponse = await _send('GET', artifactsUri, credential);
    if (listResponse.statusCode < 200 || listResponse.statusCode >= 300) {
      throw GitHubBuildException(
        '列出产物失败（HTTP ${listResponse.statusCode}）：${_safeMessage(listResponse.body)}',
      );
    }
    final decoded = jsonDecode(listResponse.body);
    final artifacts = decoded is Map ? decoded['artifacts'] : null;
    Map<String, dynamic>? target;
    if (artifacts is List) {
      for (final item in artifacts) {
        if (item is Map && '${item['name'] ?? ''}' == config.artifact) {
          target = Map<String, dynamic>.from(item);
          break;
        }
      }
    }
    if (target == null) {
      throw GitHubBuildException('未找到名为「${config.artifact}」的产物。');
    }

    final downloadUri = Uri.parse(
      '$_apiBase/repos/$repo/actions/artifacts/${target['id']}/zip',
    );
    final response = await _send('GET', downloadUri, credential);
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw GitHubBuildException(
        '下载产物失败（HTTP ${response.statusCode}）：${_safeMessage(response.body)}',
      );
    }
    final archive = ZipDecoder().decodeBytes(response.bodyBytes);

    final relative = config.artifactPath.trim().isEmpty
        ? p.join('build', 'dobuilder', environment)
        : config.artifactPath.trim();
    final destination = p.normalize(
      p.isAbsolute(relative) ? relative : p.join(projectPath, relative),
    );
    await Directory(destination).create(recursive: true);
    final root = p.normalize(destination);
    final written = <String>[];
    for (final file in archive.files) {
      if (!file.isFile) {
        continue;
      }
      final normalizedName = p.normalize(file.name);
      if (p.isAbsolute(normalizedName) ||
          normalizedName.startsWith('..') ||
          normalizedName.contains('..${p.separator}')) {
        throw const GitHubBuildException('产物包含非法路径，已拒绝解压。');
      }
      final targetPath = p.normalize(p.join(root, normalizedName));
      if (targetPath != root && !targetPath.startsWith('$root${p.separator}')) {
        throw const GitHubBuildException('产物路径越出落点，已拒绝解压。');
      }
      await File(targetPath).create(recursive: true);
      await File(targetPath).writeAsBytes(file.content, flush: true);
      written.add(targetPath);
    }
    if (written.isEmpty) {
      throw const GitHubBuildException('产物压缩包里没有可解压的文件。');
    }
    return written;
  }

  /// 去掉响应体里的 token 等敏感串，只保留可读错误摘要。
  String _safeMessage(String body) {
    var text = body.length > 300 ? body.substring(0, 300) : body;
    text = text.replaceAll(
      // ghp_ 经典 PAT / gho_ OAuth / ghu_ 用户令牌 / ghs_ 安装令牌 / ghr_ 刷新令牌
      RegExp(r'gh[pousr]_[A-Za-z0-9_]+|github_pat_[A-Za-z0-9_]+'),
      '[redacted]',
    );
    return text;
  }

  /// 执行一次完整的远程构建。
  ///
  /// [onPhase] 用于把阶段写进任务输出；[shouldCancel] 每次轮询前检查一次。
  /// 返回运行信息与解压落点；调用方负责写基线 / 历史 / 任务收尾。
  Future<({GitHubRunInfo info, List<String> artifacts})> runBuild({
    required String projectPath,
    required String environment,
    required GitHubBuildConfig config,
    required void Function(GitHubBuildPhase phase, String detail) onPhase,
    required Future<bool> Function() shouldCancel,
  }) async {
    if (!config.isValid) {
      throw const GitHubBuildException('GitHub 构建配置无效：缺少 workflow 或 artifact。');
    }
    final credential = await _resolveCredential();
    onPhase(GitHubBuildPhase.preparing, '解析凭据：${credential.source}');
    final repo = await resolveRepo(projectPath, config.repo);
    final ref = await _resolveRef(projectPath, config.ref);
    final commit = await localHeadCommit(projectPath);

    final triggeredAt = DateTime.now().toUtc();
    onPhase(
      GitHubBuildPhase.dispatching,
      '触发 $repo · ${config.workflow}（$ref）',
    );
    await _dispatch(
      repo: repo,
      config: config,
      ref: ref,
      credential: credential,
    );

    final run = await _findRun(
      repo: repo,
      config: config,
      commit: commit,
      ref: ref,
      triggeredAt: triggeredAt,
      credential: credential,
    );
    if (run == null) {
      throw const GitHubBuildException('未找到刚触发的工作流运行，请到 Actions 页面确认。');
    }
    final runId = int.tryParse('${run['id'] ?? ''}');
    if (runId == null) {
      throw const GitHubBuildException('工作流运行 id 无效。');
    }
    final info = GitHubRunInfo(
      runId: '$runId',
      runUrl: 'https://github.com/$repo/actions/runs/$runId',
      commit: commit,
    );
    onPhase(GitHubBuildPhase.waiting, '工作流已启动：$runId');

    final completed = await _pollRun(
      repo: repo,
      runId: runId,
      credential: credential,
      onPhase: onPhase,
      shouldCancel: shouldCancel,
    );
    final conclusion = '${completed['conclusion'] ?? ''}';
    if (conclusion != 'success') {
      throw GitHubBuildException('远程构建未成功（$conclusion）。日志：$runId');
    }

    onPhase(GitHubBuildPhase.downloading, '下载产物 ${config.artifact}');
    final artifacts = await _downloadArtifact(
      repo: repo,
      run: completed,
      config: config,
      projectPath: projectPath,
      environment: environment,
      credential: credential,
    );
    onPhase(GitHubBuildPhase.done, '产物已解压到 ${artifacts.length} 个文件');
    return (
      info: GitHubRunInfo(
        runId: info.runId,
        runUrl: info.runUrl,
        commit: info.commit,
        conclusion: conclusion,
      ),
      artifacts: artifacts,
    );
  }

  /// 远程构建证据：commit + inputs 的规范化串，作为缓存键。
  static String evidence(String commit, GitHubBuildConfig config) {
    final inputs = config.inputs.entries.toList()
      ..sort((a, b) => a.key.compareTo(b.key));
    final payload = <String>[
      commit.trim().toLowerCase(),
      config.workflow.trim(),
      for (final entry in inputs) '${entry.key}=${entry.value}',
    ].join('\u001f');
    return payload;
  }
}
