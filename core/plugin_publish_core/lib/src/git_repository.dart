import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'errors.dart';

/// 发布流程需要的最小 git 能力；测试可以注入假实现。
abstract interface class GitApi {
  Future<bool> isRepository();

  Future<bool> isClean();

  Future<String> headSha();

  /// `origin` 的原始 URL；没有配置返回 null。
  Future<String?> remoteUrl({String remote = 'origin'});

  /// `origin` 对应的 `owner/repo`，解析不出来返回 null。
  Future<String?> remoteRepo();

  Future<String?> tagCommit(String tag);

  Future<void> createAnnotatedTag(String tag, {required String message});

  Future<void> pushTag(String tag, {String remote = 'origin'});

  /// 在目录里 `git init -b <branch>`。
  Future<void> init({String branch = 'main'});

  Future<void> addAll();

  Future<bool> hasChanges();

  Future<void> commit(String message);

  Future<void> setRemote(String name, String url);

  Future<String> currentBranch();

  Future<void> pushBranch(
    String branch, {
    String remote = 'origin',
    bool setUpstream = true,
  });
}

/// 用本机 `git` 命令操作插件仓库。
///
/// 说明：
/// - 不把令牌拼进命令行或 remote URL，推送沿用系统 git 凭据/SSH；
/// - 所有命令都带 `-C <目录>`，不切换进程工作目录；
/// - 失败时把 git 的 stderr 带进错误消息，但先做一次 token 脱敏。
final class GitRepository implements GitApi {
  GitRepository(
    this.directory, {
    this.executable = 'git',
    this.timeout = const Duration(seconds: 120),
  });

  final Directory directory;
  final String executable;
  final Duration timeout;

  @override
  Future<bool> isRepository() async {
    final result = await _raw(<String>['rev-parse', '--is-inside-work-tree']);
    return result.exitCode == 0 && _stdout(result).trim() == 'true';
  }

  @override
  Future<bool> isClean() async {
    final result = await _throwOnError(<String>['status', '--porcelain']);
    return _stdout(result).trim().isEmpty;
  }

  @override
  Future<String> headSha() async {
    final result = await _throwOnError(<String>['rev-parse', 'HEAD']);
    final sha = _stdout(result).trim();
    if (sha.isEmpty) {
      throw const GitException('读不到当前提交：git rev-parse HEAD 返回空');
    }
    return sha;
  }

  @override
  Future<String?> remoteUrl({String remote = 'origin'}) async {
    final result = await _raw(<String>['remote', 'get-url', remote]);
    if (result.exitCode != 0) {
      return null;
    }
    final url = _stdout(result).trim();
    return url.isEmpty ? null : url;
  }

  @override
  Future<String?> remoteRepo() async {
    return parseRepoFromRemote(await remoteUrl() ?? '');
  }

  @override
  Future<String?> tagCommit(String tag) async {
    final result = await _raw(<String>[
      'rev-list',
      '-n',
      '1',
      'refs/tags/$tag',
    ]);
    if (result.exitCode != 0) {
      return null;
    }
    final sha = _stdout(result).trim();
    return sha.isEmpty ? null : sha;
  }

  @override
  Future<void> createAnnotatedTag(String tag, {required String message}) async {
    await _throwOnError(<String>[
      'tag',
      '-a',
      tag,
      '-m',
      message,
    ], hint: '创建 tag $tag 失败，可能已存在同名 tag；不要复用已发布版本，请升版本号');
  }

  @override
  Future<void> pushTag(String tag, {String remote = 'origin'}) async {
    await _throwOnError(
      <String>['push', remote, 'refs/tags/$tag'],
      hint:
          '推送 tag $tag 失败：检查 git 凭据/SSH 是否可用，或手动执行 '
          '`git push $remote refs/tags/$tag` 后重试（此时可用 --no-push）',
    );
  }

  @override
  Future<void> init({String branch = 'main'}) async {
    await _throwOnError(<String>[
      'init',
      '-b',
      branch,
    ], hint: '初始化 git 仓库失败：确认目录可写，且 git 版本支持 `git init -b`');
  }

  @override
  Future<void> addAll() async {
    await _throwOnError(<String>['add', '-A']);
  }

  @override
  Future<bool> hasChanges() async {
    final result = await _throwOnError(<String>['status', '--porcelain']);
    return _stdout(result).trim().isNotEmpty;
  }

  @override
  Future<void> commit(String message) async {
    await _throwOnError(<String>[
      'commit',
      '-m',
      message,
    ], hint: '提交失败：先配置 git 的 user.name / user.email');
  }

  @override
  Future<void> setRemote(String name, String url) async {
    await _throwOnError(<String>[
      'remote',
      'add',
      name,
      url,
    ], hint: '添加远端 $name 失败');
  }

  @override
  Future<String> currentBranch() async {
    final result = await _throwOnError(<String>[
      'rev-parse',
      '--abbrev-ref',
      'HEAD',
    ]);
    final branch = _stdout(result).trim();
    if (branch.isEmpty || branch == 'HEAD') {
      throw const GitException('当前是 detached HEAD，先切回一个分支再推送');
    }
    return branch;
  }

  @override
  Future<void> pushBranch(
    String branch, {
    String remote = 'origin',
    bool setUpstream = true,
  }) async {
    await _throwOnError(<String>[
      'push',
      if (setUpstream) '-u',
      remote,
      branch,
    ], hint: '推送分支 $branch 失败：检查 git 凭据/SSH，或先在 GitHub 上建好仓库');
  }

  /// `git clone <url> <target>`；目标目录不存在或为空时才允许。
  static Future<void> clone(
    String url,
    Directory target, {
    String executable = 'git',
    Duration timeout = const Duration(seconds: 120),
  }) async {
    if (await target.exists()) {
      if (!await target.exists() ||
          !await FileSystemEntity.isDirectory(target.path)) {
        throw GitException('目标路径不是目录：${target.path}');
      }
      final entries = await target.list().toList();
      if (entries.isNotEmpty) {
        throw GitException('目标目录非空：${target.path}');
      }
    } else {
      await target.parent.create(recursive: true);
    }
    final ProcessResult result;
    try {
      result = await Process.run(
        executable,
        <String>['clone', url, target.path],
        stdoutEncoding: utf8,
        stderrEncoding: utf8,
      ).timeout(timeout);
    } on TimeoutException {
      throw GitException('git clone 超时：$url');
    } on ProcessException catch (error) {
      throw GitException('无法执行 git：${error.message}');
    }
    if (result.exitCode != 0) {
      final detail = _stderr(result).trim();
      throw GitException(
        '克隆 $url 失败${detail.isEmpty ? '' : '：${_redact(detail)}'}',
      );
    }
  }

  /// 从 `origin` URL 里解析 `owner/repo`，支持 HTTPS、`git@` 与 `ssh://`。
  static String? parseRepoFromRemote(String raw) {
    var text = raw.trim();
    if (text.isEmpty) {
      return null;
    }
    text = text.replaceAll(RegExp(r'/+$'), '');
    if (text.endsWith('.git')) {
      text = text.substring(0, text.length - 4);
    }
    final match = RegExp(r'github\.com[:/]([^/]+)/([^/]+)$').firstMatch(text);
    if (match == null) {
      return null;
    }
    final owner = (match.group(1) ?? '').trim();
    final repo = (match.group(2) ?? '').trim();
    if (owner.isEmpty || repo.isEmpty || repo.contains('/')) {
      return null;
    }
    return '$owner/$repo';
  }

  Future<ProcessResult> _throwOnError(List<String> args, {String? hint}) async {
    final result = await _raw(args);
    if (result.exitCode != 0) {
      final stderr = _stderr(result).trim();
      final stdout = _stdout(result).trim();
      final detail = stderr.isNotEmpty ? stderr : stdout;
      throw GitException(
        '${hint ?? 'git ${args.join(' ')} 失败'}'
        '${detail.isEmpty ? '' : '：${_redact(detail)}'}',
      );
    }
    return result;
  }

  Future<ProcessResult> _raw(List<String> args) async {
    try {
      return await Process.run(
        executable,
        <String>['-C', directory.path, ...args],
        stdoutEncoding: utf8,
        stderrEncoding: utf8,
      ).timeout(timeout);
    } on TimeoutException {
      throw GitException('git ${args.join(' ')} 超时');
    } on ProcessException catch (error) {
      throw GitException('无法执行 git：${error.message}；请确认已安装 Git 并在 PATH 里');
    }
  }

  static String _stdout(ProcessResult result) {
    final value = result.stdout;
    return value is String ? value : '';
  }

  static String _stderr(ProcessResult result) {
    final value = result.stderr;
    return value is String ? value : '';
  }

  static String _redact(String text) {
    return text.replaceAll(
      RegExp(r'gh[pousr]_[A-Za-z0-9_]+|github_pat_[A-Za-z0-9_]+'),
      '[redacted]',
    );
  }
}
