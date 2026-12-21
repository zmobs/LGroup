import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../core/app_logger.dart';
import 'github_app_token_service.dart';
import 'git_status_service.dart';

/// 解析出的 GitHub 凭据。token 只留在内存，调用方不得写进清单、日志或任务输出。
class GitHubCredential {
  const GitHubCredential(this.token, this.source);

  final String token;

  /// 凭据来源，展示用（如「环境变量」「系统 Git 凭据」）。
  final String source;
}

/// 凭据链上找不到可用令牌，或换取令牌失败。
class GitHubCredentialException implements Exception {
  const GitHubCredentialException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// 无法从清单或 origin 解析出 `owner/repo`。
class GitHubRepoException implements Exception {
  const GitHubRepoException(this.message);

  final String message;

  @override
  String toString() => message;
}

Directory defaultGitHubHomeDirectory() {
  final home =
      Platform.environment['USERPROFILE'] ??
      Platform.environment['HOME'] ??
      Platform.environment['HOMEPATH'] ??
      '';
  return Directory(home);
}

/// 把 `git@host:owner/repo.git`、HTTPS 地址或 `owner/repo.git` 归一成
/// `owner/repo`；无法识别时抛 [GitHubRepoException]。
String normalizeGitHubRepo(String raw) {
  var value = raw.trim();
  final ssh = RegExp(r'^git@[^:]+:(.+)$').firstMatch(value);
  if (ssh != null) {
    value = ssh.group(1) ?? '';
  } else {
    final uri = Uri.tryParse(value);
    if (uri != null && uri.host.isNotEmpty) {
      value = uri.path.replaceFirst(RegExp(r'^/'), '');
    }
  }
  value = value.replaceFirst(RegExp(r'\.git$'), '');
  if (!RegExp(r'^[^/\s]+/[^/\s]+$').hasMatch(value)) {
    throw GitHubRepoException('仓库标识应为 owner/repo：$raw');
  }
  return value;
}

/// 解析仓库标识：显式配置优先，否则读取 origin。
Future<String> resolveGitHubRepo({
  required GitProcessRunner git,
  required String projectPath,
  required String configured,
}) async {
  final explicit = configured.trim();
  if (explicit.isNotEmpty) {
    return normalizeGitHubRepo(explicit);
  }
  final result = await git.run([
    '-C',
    projectPath,
    'remote',
    'get-url',
    'origin',
  ]);
  if (!result.succeeded || result.stdout.trim().isEmpty) {
    throw const GitHubRepoException('未设置 origin，且清单未声明 repo，无法确定仓库。');
  }
  return normalizeGitHubRepo(result.stdout.trim());
}

/// GitHub 凭据解析链的单一实现，远程构建与只读产物查询共用。
///
/// 顺序：`DOBUILDER_GITHUB_TOKEN` → 保险箱里的 GitHub App → 本机令牌文件 →
/// `git credential fill`。找不到时抛 [GitHubCredentialException]。
class GitHubCredentialResolver {
  GitHubCredentialResolver({
    Map<String, String>? environment,
    GitHubAppTokenService? appTokens,
    Directory? homeDirectory,
    this.timeout = const Duration(seconds: 20),
  }) : _environment = environment ?? Platform.environment,
       _appTokens = appTokens ?? GitHubAppTokenService(),
       _home = homeDirectory ?? defaultGitHubHomeDirectory();

  final Map<String, String> _environment;
  final GitHubAppTokenService _appTokens;
  final Directory _home;
  final Duration timeout;

  static const String _tag = 'GitHubAuth';

  Future<GitHubCredential> resolve() async {
    final fromEnv = _environment['DOBUILDER_GITHUB_TOKEN']?.trim() ?? '';
    if (fromEnv.isNotEmpty) {
      return GitHubCredential(fromEnv, '环境变量');
    }
    try {
      final appToken = await _appTokens.tryToken();
      if (appToken != null) {
        return GitHubCredential(appToken.token, '保险箱 GitHub App 安装令牌');
      }
    } on Object catch (error) {
      // App 没配好不该让整条链路不可用，继续往下找。
      AppLogger.instance.warn(_tag, '保险箱里的 GitHub App 令牌不可用', error: error);
    }
    final tokenFile = File(
      p.join(_home.path, '.config', 'dobuilder', 'github_token'),
    );
    try {
      if (await tokenFile.exists()) {
        final fromFile = (await tokenFile.readAsString()).trim();
        if (fromFile.isNotEmpty) {
          return GitHubCredential(fromFile, '本机令牌文件');
        }
      }
    } on Object catch (error) {
      AppLogger.instance.warn(_tag, '读取本机令牌文件失败，继续尝试 Git 凭据', error: error);
    }
    try {
      final process = await Process.start('git', const [
        'credential',
        'fill',
      ], runInShell: false);
      process.stdin.writeln('protocol=https');
      process.stdin.writeln('host=github.com');
      process.stdin.writeln();
      await process.stdin.close();
      final stdout = utf8.decode(
        (await process.stdout.toList()).expand((chunk) => chunk).toList(),
        allowMalformed: true,
      );
      await process.exitCode.timeout(
        timeout,
        onTimeout: () {
          process.kill();
          return -1;
        },
      );
      for (final line in stdout.split(RegExp(r'[\r\n]'))) {
        if (line.startsWith('password=')) {
          final token = line.substring('password='.length).trim();
          if (token.isNotEmpty) {
            return GitHubCredential(token, '系统 Git 凭据');
          }
        }
      }
    } on Object catch (error) {
      AppLogger.instance.warn(_tag, '读取 Git 凭据失败', error: error);
    }
    throw const GitHubCredentialException(
      '未找到 GitHub 凭据。请配置 DOBUILDER_GITHUB_TOKEN、'
      '~/.config/dobuilder/github_token，或系统 Git 凭据。',
    );
  }
}
