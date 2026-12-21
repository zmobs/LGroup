import 'dart:io';

import 'errors.dart';
import 'git_repository.dart';
import 'plugin_package.dart';

/// `push` 的结果。
final class PushOutcome {
  const PushOutcome({
    required this.pluginId,
    required this.repo,
    required this.branch,
    required this.commit,
    required this.pushed,
    required this.initialized,
  });

  final String pluginId;
  final String repo;
  final String branch;
  final String commit;
  final bool pushed;
  final bool initialized;

  Map<String, Object?> toJson() => <String, Object?>{
    'pluginId': pluginId,
    'repo': repo,
    'branch': branch,
    'commit': commit,
    'pushed': pushed,
    'initialized': initialized,
  };
}

/// 把本地插件目录提交并推送到 GitHub。
///
/// 目录不是 git 仓库时会先 `git init -b <branch>`；没有 origin 时用 [repo]
/// 拼 `https://github.com/<repo>.git` 添加。已有 origin 与 [repo] 不一致直接拒绝，
/// 避免把内容推到错误的仓库。
Future<PushOutcome> pushPluginDirectory({
  required Directory directory,
  required GitApi Function(Directory directory) gitFactory,
  String? repo,
  String? message,
  String branch = 'main',
}) async {
  final package = await loadPluginPackage(directory);
  final git = gitFactory(directory);
  var initialized = false;
  if (!await git.isRepository()) {
    await git.init(branch: branch);
    initialized = true;
  }

  final explicitRepo = normalizeRepo(repo);
  if ((repo ?? '').trim().isNotEmpty && explicitRepo == null) {
    throw PluginPublishException(
      '--repo 要写成 owner/name：$repo',
      code: 'usage',
      exitCode: 2,
    );
  }

  final originUrl = await git.remoteUrl();
  final originRepo = originUrl == null
      ? null
      : GitRepository.parseRepoFromRemote(originUrl);
  if (explicitRepo != null) {
    if (originRepo != null &&
        originRepo.toLowerCase() != explicitRepo.toLowerCase()) {
      throw PluginPublishException(
        '--repo $explicitRepo 与本地 origin $originRepo 不一致；先改 origin 或去掉 --repo',
        code: 'repo_mismatch',
        exitCode: 5,
      );
    }
    if (originUrl == null) {
      await git.setRemote('origin', 'https://github.com/$explicitRepo.git');
    }
  } else if (originRepo == null) {
    throw const PluginPublishException(
      '不知道推送目标：给 --repo owner/name，或先给目录配好 origin',
      code: 'usage',
      exitCode: 2,
    );
  }

  final resolvedRepo =
      explicitRepo ??
      originRepo ??
      GitRepository.parseRepoFromRemote(originUrl ?? '');
  if (resolvedRepo == null) {
    throw PluginPublishException(
      'origin 不是 GitHub 仓库：${originUrl ?? ''}',
      code: 'usage',
      exitCode: 2,
    );
  }

  await git.addAll();
  final String commit;
  if (await git.hasChanges()) {
    await git.commit(
      (message ?? '').trim().isEmpty
          ? 'feat: ${package.manifest.name} ${package.manifest.version}'
          : message!.trim(),
    );
    commit = await git.headSha();
  } else {
    commit = await git.headSha();
  }
  final current = await git.currentBranch();
  await git.pushBranch(current, setUpstream: true);
  return PushOutcome(
    pluginId: package.manifest.id,
    repo: resolvedRepo,
    branch: current,
    commit: commit,
    pushed: true,
    initialized: initialized,
  );
}

/// 把 `owner/name`、HTTPS、`git@`、`ssh://` 统一成 `owner/name`。
String? normalizeRepo(String? raw) {
  final value = (raw ?? '').trim();
  if (value.isEmpty) {
    return null;
  }
  final fromRemote = GitRepository.parseRepoFromRemote(value);
  if (fromRemote != null) {
    return fromRemote;
  }
  final parts = value.split('/');
  if (parts.length != 2) {
    return null;
  }
  final owner = parts[0].trim();
  final name = parts[1].trim();
  if (owner.isEmpty || name.isEmpty || name.contains('/')) {
    return null;
  }
  return '$owner/$name';
}
