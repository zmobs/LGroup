import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:lgroup_plugin_core/plugin_core.dart';
import 'package:path/path.dart' as p;

import 'config.dart';
import 'errors.dart';
import 'git_repository.dart';
import 'github_client.dart';
import 'market_client.dart';
import 'models.dart';
import 'plugin_pack.dart';
import 'plugin_package.dart';
import 'plugin_repo_registry.dart';
import 'release_verifier.dart';

/// 一次 `release` 的结果。
final class ReleaseOutcome {
  const ReleaseOutcome({
    required this.pluginId,
    required this.version,
    required this.tag,
    required this.repo,
    required this.verification,
    required this.pushed,
    required this.waited,
    this.run,
    this.release,
  });

  final String pluginId;
  final String version;
  final String tag;
  final String repo;
  final ReleaseVerification verification;
  final bool pushed;
  final bool waited;
  final WorkflowRunInfo? run;
  final GitHubReleaseInfo? release;

  Map<String, Object?> toJson() => <String, Object?>{
    'pluginId': pluginId,
    'version': version,
    'tag': tag,
    'repo': repo,
    'pushed': pushed,
    'waited': waited,
    'run': run?.toJson(),
    'release': release?.toJson(),
    'verification': verification.toJson(),
  };
}

/// 一次 `publish` 的结果。
final class PublishOutcome {
  const PublishOutcome({
    required this.pluginId,
    required this.version,
    required this.tag,
    required this.repo,
    required this.registered,
    required this.sync,
    this.resolved,
  });

  final String pluginId;
  final String version;
  final String tag;
  final String repo;

  /// `true` = 本次新建登记；`false` = 之前已登记。
  final bool registered;
  final MarketSyncInfo sync;
  final MarketResolveInfo? resolved;

  Map<String, Object?> toJson() => <String, Object?>{
    'pluginId': pluginId,
    'version': version,
    'tag': tag,
    'repo': repo,
    'registered': registered,
    'sync': sync.toJson(),
    'resolved': resolved?.toJson(),
  };
}

/// `ship` = `release` + `publish`（GitHub Release 路径，保留给原生构建插件）。
final class ShipOutcome {
  const ShipOutcome({required this.release, required this.publish});

  final ReleaseOutcome release;
  final PublishOutcome publish;

  Map<String, Object?> toJson() => <String, Object?>{
    'release': release.toJson(),
    'publish': publish.toJson(),
  };
}

/// 本地打包直传 `ship` 的结果：不需要 GitHub 仓库、tag 或 Actions。
final class LocalShipOutcome {
  const LocalShipOutcome({
    required this.pluginId,
    required this.version,
    required this.target,
    required this.fileName,
    required this.sha256,
    required this.size,
    required this.registered,
    required this.publish,
  });

  final String pluginId;
  final String version;
  final String target;
  final String fileName;
  final String sha256;
  final int size;
  final bool registered;
  final PublishOutcome publish;

  Map<String, Object?> toJson() => <String, Object?>{
    'mode': 'local',
    'pluginId': pluginId,
    'version': version,
    'target': target,
    'fileName': fileName,
    'sha256': sha256,
    'size': size,
    'registered': registered,
    'publish': publish.toJson(),
  };
}

/// 本地直传（不经过 GitHub）的中间结果。
final class _LocalUpload {
  const _LocalUpload({
    required this.pack,
    required this.registered,
    required this.publish,
  });

  final PluginPackResult pack;
  final bool registered;
  final PublishOutcome publish;
}

/// `status` 一行：本地台账 + GitHub Release + 市场版本 + 本机安装态。
final class PluginStatus {
  const PluginStatus({
    required this.id,
    required this.repo,
    required this.latestTag,
    required this.marketVersion,
    required this.marketStatus,
    required this.localInstalledVersion,
    required this.localEnabled,
    this.releaseAssets = 0,
    this.error = '',
  });

  final String id;
  final String repo;
  final String latestTag;
  final String marketVersion;
  final String marketStatus;
  final String localInstalledVersion;
  final bool localEnabled;
  final int releaseAssets;
  final String error;

  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'repo': repo,
    'latestTag': latestTag,
    'marketVersion': marketVersion,
    'marketStatus': marketStatus,
    'localInstalledVersion': localInstalledVersion,
    'localEnabled': localEnabled,
    'releaseAssets': releaseAssets,
    'error': error,
  };
}

/// 一条自检结果。
final class DoctorCheck {
  const DoctorCheck({
    required this.name,
    required this.ok,
    required this.detail,
  });

  final String name;
  final bool ok;
  final String detail;

  Map<String, Object?> toJson() => <String, Object?>{
    'name': name,
    'ok': ok,
    'detail': detail,
  };
}

/// 自检汇总；有任何失败时 CLI 返回非零。
final class DoctorReport {
  const DoctorReport(this.checks);

  final List<DoctorCheck> checks;

  bool get ok => checks.every((check) => check.ok);

  Map<String, Object?> toJson() => <String, Object?>{
    'ok': ok,
    'checks': <Object?>[for (final check in checks) check.toJson()],
  };
}

/// 发布编排：预检 → tag → 等 Actions → 校验 Release → 市场 register/sync/publish。
final class PluginPublisher {
  PluginPublisher({
    required this.github,
    required this.market,
    required this.registry,
    required this.config,
    GitApi Function(Directory directory)? gitFactory,
    Future<void> Function(Duration duration)? sleeper,
  }) : _gitFactory = gitFactory ?? ((directory) => GitRepository(directory)),
       _sleeper = sleeper ?? _defaultSleep;

  final GitHubApi github;
  final MarketApi market;
  final PluginRepoRegistry registry;
  final PublishConfig config;
  final GitApi Function(Directory directory) _gitFactory;
  final Future<void> Function(Duration duration) _sleeper;

  /// 发布一个版本：校验包 → 建/推 tag → 等 Actions → 校验 Release → 记台账。
  Future<ReleaseOutcome> release({
    required String directory,
    required String version,
    String? repo,
    Set<String> expectedTargets = const <String>{},
    bool pushTag = true,
    bool wait = true,
    bool allowDirty = false,
    bool verifyBytes = false,
    String? workflowName,
  }) async {
    final normalized = _normalizeVersion(version);
    final pluginDir = Directory(directory);
    final package = await loadPluginPackage(pluginDir);
    final manifest = package.manifest;
    if (manifest.version.toString() != normalized) {
      throw PluginPublishException(
        'manifest.version=${manifest.version} 与 --version $normalized 不一致；'
        '发版前先把 manifest 改成 $normalized',
        code: 'version_mismatch',
        exitCode: 8,
      );
    }

    final resolvedRepo = await _resolveRepo(
      explicit: repo,
      pluginId: manifest.id,
      directory: pluginDir,
    );
    final git = _gitFactory(pluginDir);
    final origin = await git.remoteRepo();
    if (origin != null && origin.toLowerCase() != resolvedRepo.toLowerCase()) {
      throw PluginPublishException(
        '--repo $resolvedRepo 与本地 origin $origin 不一致：'
        '推送会落到 origin，校验却查另一个仓库。请改 origin 或去掉 --repo',
        code: 'repo_mismatch',
        exitCode: 5,
      );
    }
    if (!await git.isRepository()) {
      throw PluginPublishException(
        '${pluginDir.path} 不是 git 仓库；插件源码应放在一个独立 GitHub 仓库里',
        code: 'git_missing',
        exitCode: 5,
      );
    }
    if (!allowDirty && !await git.isClean()) {
      throw const PluginPublishException(
        '工作区有未提交改动；先提交，或用 --allow-dirty 明确接受“tag 与源码不一致”',
        code: 'dirty_tree',
        exitCode: 5,
      );
    }
    final head = await git.headSha();
    final tag = _releaseTag(manifest.id, normalized);
    final existingTagCommit = await git.tagCommit(tag);
    if (existingTagCommit != null && existingTagCommit != head) {
      throw PluginPublishException(
        'tag $tag 已存在且指向 $existingTagCommit，但当前 HEAD 是 $head；'
        '已发布版本不要重发，请升版本号',
        code: 'tag_conflict',
        exitCode: 5,
      );
    }
    final createdTag = existingTagCommit == null;
    if (createdTag) {
      await git.createAnnotatedTag(
        tag,
        message: '${manifest.name} $normalized',
      );
    }
    if (pushTag) {
      await git.pushTag(tag);
    } else if (wait) {
      throw const PluginPublishException(
        '--no-push 与等待 Actions 不能同时使用：tag 没推上去就不会有构建',
        code: 'usage',
        exitCode: 2,
      );
    }
    if (!pushTag) {
      return ReleaseOutcome(
        pluginId: manifest.id,
        version: normalized,
        tag: tag,
        repo: resolvedRepo,
        verification: const ReleaseVerification(
          ok: false,
          issues: <String>['未推送 tag，未校验 Release'],
          warnings: <String>[],
          targets: <String>[],
          digests: <String, String>{},
        ),
        pushed: false,
        waited: false,
      );
    }

    WorkflowRunInfo? run;
    if (wait) {
      run = await _waitForRun(
        repo: resolvedRepo,
        tag: tag,
        headSha: head,
        workflowName: workflowName,
      );
    }

    final release = await github.getReleaseByTag(resolvedRepo, tag);
    if (release == null) {
      throw PluginPublishException(
        'Actions 已结束，但 GitHub 上找不到 $tag 的 Release；'
        '检查 workflow 是否创建 Release 并上传 manifest.json / ui.json / zip / .sha256',
        code: 'release_missing',
        exitCode: 6,
      );
    }
    final verification = await verifyRelease(
      release: release,
      fetch: github.downloadAsset,
      pluginId: manifest.id,
      version: normalized,
      expectedTargets: expectedTargets,
      verifyBytes: verifyBytes,
    );
    if (!verification.ok) {
      throw PluginPublishException(
        'Release 资产不合格：${verification.issues.join('；')}',
        code: 'release_invalid',
        exitCode: 6,
      );
    }

    final existing = await registry.find(manifest.id);
    await registry.upsert(
      (existing ?? PluginRepoRecord(id: manifest.id, repo: resolvedRepo))
          .copyWith(
            repo: resolvedRepo,
            name: manifest.name,
            description: manifest.description,
            latestTag: tag,
            marketStatus: 'released',
          ),
    );

    return ReleaseOutcome(
      pluginId: manifest.id,
      version: normalized,
      tag: tag,
      repo: resolvedRepo,
      verification: verification,
      pushed: true,
      waited: wait,
      run: run,
      release: release,
    );
  }

  /// 把已发布的 tag 同步到市场并上架。
  Future<PublishOutcome> publish({
    required String pluginId,
    required String version,
    String? tag,
    String? repo,
    String? name,
    String? description,
    String? directory,
  }) async {
    final normalized = _normalizeVersion(version);
    final record = await registry.find(pluginId);
    PluginManifest? package;
    if (directory != null && directory.trim().isNotEmpty) {
      package = (await loadPluginPackage(Directory(directory.trim()))).manifest;
      if (package.id != pluginId) {
        throw PluginPublishException(
          '目录里的 manifest.id=${package.id} 与 --id $pluginId 不一致',
          code: 'plugin_invalid',
          exitCode: 8,
        );
      }
      if (package.version.toString() != normalized) {
        throw PluginPublishException(
          '目录里的 manifest.version=${package.version} 与 --version $normalized 不一致',
          code: 'version_mismatch',
          exitCode: 8,
        );
      }
    }
    final resolvedRepo = (repo ?? record?.repo ?? '').trim();
    final localDirectory = (directory ?? '').trim();
    if (resolvedRepo.isEmpty && localDirectory.isEmpty) {
      throw const PluginPublishException(
        '不知道插件仓库：本地插件用 pluginctl ship <目录>，'
        '或给 publish 传 --dir <目录> 走本地直传；'
        'GitHub 路径需要 --repo owner/name',
        code: 'usage',
        exitCode: 2,
      );
    }
    final displayName = (name ?? record?.name ?? package?.name ?? pluginId)
        .trim();
    final displayDescription =
        (description ?? record?.description ?? package?.description ?? '')
            .trim();

    // 没有仓库时走纯本地直传：打包 → 登记 → 上传 → 上架，完全不碰 GitHub。
    if (resolvedRepo.isEmpty) {
      final upload = await _uploadLocal(
        pluginId: pluginId,
        directory: Directory(localDirectory),
        version: normalized,
        name: displayName.isEmpty ? pluginId : displayName,
        description: displayDescription,
      );
      return upload.publish;
    }

    final resolvedTag = (tag ?? _releaseTag(pluginId, normalized)).trim();

    final created = await market.register(
      id: pluginId,
      name: displayName.isEmpty ? pluginId : displayName,
      description: displayDescription,
      repo: resolvedRepo,
    );
    final sync = await market.sync(id: pluginId, tag: resolvedTag);
    if (sync.artifacts.isEmpty) {
      throw const PluginPublishException(
        '市场同步成功但没有任何产物；检查 Release 里的 zip 与 .sha256',
        code: 'market_empty',
        exitCode: 7,
      );
    }
    await market.publish(id: pluginId, version: normalized);

    MarketResolveInfo? resolved;
    final target = _currentTarget();
    if (target != null) {
      resolved = await market.resolve(
        pluginId,
        platform: target.$1,
        arch: target.$2,
      );
    }

    await registry.upsert(
      (record ?? PluginRepoRecord(id: pluginId, repo: resolvedRepo)).copyWith(
        repo: resolvedRepo,
        name: displayName.isEmpty ? pluginId : displayName,
        description: displayDescription,
        latestTag: resolvedTag,
        marketVersion: normalized,
        marketStatus: 'published',
      ),
    );

    return PublishOutcome(
      pluginId: pluginId,
      version: normalized,
      tag: resolvedTag,
      repo: resolvedRepo,
      registered: created,
      sync: sync,
      resolved: resolved,
    );
  }

  /// 本地打包（默认 universal zip）→ 市场登记 → 上传 manifest/ui 与 zip → 上架。
  ///
  /// 纯声明式 / QuickJS 插件没有原生编译步骤，日常发布用这条路径即可，不需要
  /// GitHub 仓库、Actions 或 git；`repo` 只作为可选台账信息保留。
  Future<LocalShipOutcome> shipLocal({
    required String directory,
    required String version,
    String? repo,
  }) async {
    final normalized = _normalizeVersion(version);
    final pluginDir = Directory(directory);
    final pack = await packPluginPackage(
      directory: pluginDir,
      version: normalized,
    );
    final manifest = pack.package.manifest;
    final record = await registry.find(manifest.id);
    final upload = await _uploadLocal(
      pluginId: manifest.id,
      directory: pluginDir,
      version: normalized,
      name: manifest.name.trim().isEmpty ? manifest.id : manifest.name,
      description: manifest.description,
      repo: (repo ?? record?.repo ?? '').trim(),
      pack: pack,
    );
    return LocalShipOutcome(
      pluginId: manifest.id,
      version: normalized,
      target: pack.target,
      fileName: pack.fileName,
      sha256: pack.sha256,
      size: pack.size,
      registered: upload.registered,
      publish: upload.publish,
    );
  }

  /// 本地直传的公共实现：打包结果 → 市场登记 → 上传 → 上架 → 写台账。
  ///
  /// 不要求 git、GitHub 或 tag；`repo` 只是可选的台账信息。
  Future<_LocalUpload> _uploadLocal({
    required String pluginId,
    required Directory directory,
    required String version,
    required String name,
    required String description,
    String repo = '',
    PluginPackResult? pack,
  }) async {
    final packed =
        pack ?? await packPluginPackage(directory: directory, version: version);
    if (packed.package.manifest.id != pluginId) {
      throw PluginPublishException(
        '目录里的 manifest.id=${packed.package.manifest.id} '
        '与 $pluginId 不一致',
        code: 'plugin_invalid',
        exitCode: 8,
      );
    }
    final record = await registry.find(pluginId);
    final resolvedRepo = repo.trim();
    final created = await market.register(
      id: pluginId,
      name: name,
      description: description,
      repo: resolvedRepo,
    );
    await market.putVersion(
      id: pluginId,
      version: version,
      manifest: packed.package.manifestJson,
      ui: packed.package.uiJson,
    );
    final artifact = await market.putArtifact(
      id: pluginId,
      version: version,
      target: packed.target,
      sha256: packed.sha256,
      bytes: packed.bytes,
    );
    await market.publish(id: pluginId, version: version);

    MarketResolveInfo? resolved;
    final target = _currentTarget();
    if (target != null) {
      resolved = await market.resolve(
        pluginId,
        platform: target.$1,
        arch: target.$2,
      );
    }
    final sync = MarketSyncInfo(
      pluginId: pluginId,
      version: version,
      tag: 'local',
      status: 'draft',
      artifacts: <MarketArtifactInfo>[artifact],
    );
    final publish = PublishOutcome(
      pluginId: pluginId,
      version: version,
      tag: 'local',
      repo: resolvedRepo,
      registered: created,
      sync: sync,
      resolved: resolved,
    );
    await registry.upsert(
      (record ?? PluginRepoRecord(id: pluginId, repo: resolvedRepo)).copyWith(
        repo: resolvedRepo,
        name: name,
        description: description,
        latestTag: 'local',
        marketVersion: version,
        marketStatus: 'published',
      ),
    );
    return _LocalUpload(pack: packed, registered: created, publish: publish);
  }

  /// `release` + `publish`。Release 成功但上架失败时，保留 release 结果并报错。
  Future<ShipOutcome> ship({
    required String directory,
    required String version,
    String? repo,
    Set<String> expectedTargets = const <String>{},
    bool pushTag = true,
    bool wait = true,
    bool allowDirty = false,
    bool verifyBytes = false,
    String? workflowName,
  }) async {
    final release = await this.release(
      directory: directory,
      version: version,
      repo: repo,
      expectedTargets: expectedTargets,
      pushTag: pushTag,
      wait: wait,
      allowDirty: allowDirty,
      verifyBytes: verifyBytes,
      workflowName: workflowName,
    );
    try {
      final published = await publish(
        pluginId: release.pluginId,
        version: release.version,
        tag: release.tag,
        repo: release.repo,
        directory: directory,
      );
      return ShipOutcome(release: release, publish: published);
    } on PluginPublishException catch (error) {
      throw PluginPublishException(
        'Release ${release.tag} 已成功，但市场上架失败：${error.message}',
        code: error.code,
        exitCode: error.exitCode,
      );
    } on MarketException catch (error) {
      throw PluginPublishException(
        'Release ${release.tag} 已成功，但市场上架失败：$error',
        code: 'market_error',
        exitCode: 7,
      );
    }
  }

  /// 读台账并补上 GitHub Release 资产数、市场版本与本机安装态。
  Future<List<PluginStatus>> status({String? pluginId}) async {
    final records = await registry.load();
    final ids = pluginId == null || pluginId.trim().isEmpty
        ? (records.keys.toList()..sort())
        : <String>[pluginId.trim()];
    if (ids.isNotEmpty &&
        ids.first.isNotEmpty &&
        !records.containsKey(ids.first)) {
      throw PluginPublishException(
        '台账里没有插件 ${ids.first}；先 release 一次，或检查 --data-dir',
        code: 'not_found',
        exitCode: 9,
      );
    }
    final installed = await _installedPlugins();
    final result = <PluginStatus>[];
    for (final id in ids) {
      final record = records[id];
      if (record == null) {
        continue;
      }
      var assets = 0;
      var error = '';
      if (record.repo.isNotEmpty &&
          record.latestTag.isNotEmpty &&
          record.latestTag != 'local') {
        try {
          final release = await github.getReleaseByTag(
            record.repo,
            record.latestTag,
          );
          assets = release?.assets.length ?? 0;
          if (release == null) {
            error = 'GitHub 上找不到 ${record.latestTag} 的 Release';
          }
        } on Object catch (err) {
          error = '$err';
        }
      }
      var marketVersion = record.marketVersion;
      var marketStatus = record.marketStatus;
      try {
        final detail = await market.detail(id);
        if (detail != null) {
          marketVersion = detail.version;
          marketStatus = 'published';
        } else {
          marketVersion = '';
          marketStatus = record.marketStatus == 'revoked'
              ? 'revoked'
              : 'unpublished';
        }
      } on Object catch (err) {
        if (error.isEmpty) {
          error = '$err';
        }
      }
      final local = installed[id];
      result.add(
        PluginStatus(
          id: id,
          repo: record.repo,
          latestTag: record.latestTag,
          marketVersion: marketVersion,
          marketStatus: marketStatus,
          localInstalledVersion: local?.version ?? '',
          localEnabled: local?.enabled ?? false,
          releaseAssets: assets,
          error: error,
        ),
      );
    }
    return result;
  }

  /// 凭据、网络、数据目录、git 五项自检；任一失败 [DoctorReport.ok] 为 false。
  Future<DoctorReport> doctor() async {
    final checks = <DoctorCheck>[];
    checks.add(
      DoctorCheck(
        name: 'github_token',
        ok: true,
        detail: config.hasGitHubToken
            ? '已配置（环境变量 / ~/.config/dobuilder/github_token / git credential）'
            : '未配置（本地打包上传不需要 GitHub；release / publish / ship --github 才需要）',
      ),
    );
    if (config.hasGitHubToken) {
      try {
        final login = await github.currentUserLogin();
        checks.add(
          DoctorCheck(name: 'github_auth', ok: true, detail: '已认证为 $login'),
        );
      } on Object catch (error) {
        checks.add(
          DoctorCheck(name: 'github_auth', ok: false, detail: '$error'),
        );
      }
    }
    try {
      await market.adminState();
      checks.add(
        const DoctorCheck(
          name: 'market_admin',
          ok: true,
          detail: '市场发布凭据可用（owner 会话，或服务端开启的应急口令）',
        ),
      );
    } on Object catch (error) {
      checks.add(
        DoctorCheck(name: 'market_admin', ok: false, detail: '$error'),
      );
    }
    try {
      final plugins = await market.list(limit: 100);
      checks.add(
        DoctorCheck(
          name: 'market_read',
          ok: true,
          detail:
              '市场可达（${config.marketServerUrl}），'
              '当前 published ${plugins.length} 个',
        ),
      );
    } on Object catch (error) {
      checks.add(DoctorCheck(name: 'market_read', ok: false, detail: '$error'));
    }
    try {
      await config.dataDirectory.create(recursive: true);
      final probe = File(
        p.join(
          config.dataDirectory.path,
          '.pluginctl-write-test-${DateTime.now().microsecondsSinceEpoch}',
        ),
      );
      await probe.writeAsString('ok', flush: true);
      await probe.delete();
      checks.add(
        DoctorCheck(
          name: 'data_directory',
          ok: true,
          detail: config.dataDirectory.path,
        ),
      );
    } on Object catch (error) {
      checks.add(
        DoctorCheck(
          name: 'data_directory',
          ok: false,
          detail: '${config.dataDirectory.path}：$error',
        ),
      );
    }
    try {
      final result = await Process.run('git', <String>['--version']);
      final output = result.stdout;
      checks.add(
        DoctorCheck(
          name: 'git',
          ok: result.exitCode == 0,
          detail: output is String ? output.trim() : 'git 不可用',
        ),
      );
    } on Object catch (error) {
      checks.add(
        DoctorCheck(
          name: 'git',
          ok: true,
          detail: '未找到 git（本地打包上传不需要；release / publish 才需要）：$error',
        ),
      );
    }
    return DoctorReport(checks);
  }

  Future<WorkflowRunInfo> _waitForRun({
    required String repo,
    required String tag,
    required String headSha,
    String? workflowName,
  }) async {
    final deadline = DateTime.now().add(config.buildTimeout);
    WorkflowRunInfo? selected;
    while (DateTime.now().isBefore(deadline)) {
      final runs = await github.listRunsForTag(repo, tag, headSha: headSha);
      final filtered = workflowName == null || workflowName.trim().isEmpty
          ? runs
          : <WorkflowRunInfo>[
              for (final run in runs)
                if (run.name.toLowerCase().contains(
                  workflowName.trim().toLowerCase(),
                ))
                  run,
            ];
      selected ??= _pickRun(filtered);
      if (selected != null) {
        final current = await github.getRun(repo, selected.id);
        if (current.completed) {
          if (!current.succeeded) {
            throw PluginPublishException(
              'Actions 构建未成功（${current.conclusion ?? 'unknown'}）：'
              '${current.htmlUrl}',
              code: 'build_failed',
              exitCode: 5,
            );
          }
          return current;
        }
      }
      await _sleeper(config.pollInterval);
    }
    throw PluginPublishException(
      '等待 Actions 超时（${config.buildTimeout.inMinutes} 分钟）；'
      '到 GitHub Actions 页面确认后可用 --no-wait 跳过等待，或加大 --timeout',
      code: 'build_timeout',
      exitCode: 5,
    );
  }

  WorkflowRunInfo? _pickRun(List<WorkflowRunInfo> runs) {
    if (runs.isEmpty) {
      return null;
    }
    if (runs.length == 1) {
      return runs.first;
    }
    for (final run in runs) {
      final name = run.name.toLowerCase();
      if (name.contains('release') || name.contains('plugin')) {
        return run;
      }
    }
    return runs.first;
  }

  /// 一个仓库可以放多个插件，所以 tag 必须带插件 id，避免同版本撞名。
  static String _releaseTag(String pluginId, String version) =>
      '$pluginId-v$version';

  Future<String> _resolveRepo({
    required String? explicit,
    required String pluginId,
    required Directory directory,
  }) async {
    final raw = (explicit ?? '').trim();
    if (raw.isNotEmpty) {
      final normalized = _normalizeRepo(raw);
      if (normalized == null) {
        throw PluginPublishException(
          '--repo 要写成 owner/name：$raw',
          code: 'usage',
          exitCode: 2,
        );
      }
      return normalized;
    }
    final git = _gitFactory(directory);
    final fromGit = await git.remoteRepo();
    if (fromGit != null && fromGit.isNotEmpty) {
      return fromGit;
    }
    final record = await registry.find(pluginId);
    if (record != null && record.repo.isNotEmpty) {
      return record.repo;
    }
    throw const PluginPublishException(
      '无法确定插件仓库：给 --repo owner/name，或给插件目录配好 origin',
      code: 'usage',
      exitCode: 2,
    );
  }

  Future<Map<String, _InstalledPlugin>> _installedPlugins() async {
    final file = File(
      p.join(config.dataDirectory.path, 'plugins', 'installed.json'),
    );
    try {
      if (!await file.exists()) {
        return <String, _InstalledPlugin>{};
      }
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is! Map) {
        return <String, _InstalledPlugin>{};
      }
      final plugins = decoded['plugins'];
      if (plugins is! Map) {
        return <String, _InstalledPlugin>{};
      }
      final result = <String, _InstalledPlugin>{};
      for (final entry in plugins.entries) {
        final id = entry.key;
        final value = entry.value;
        if (id is! String || value is! Map) {
          continue;
        }
        final version = value['version'];
        if (version is! String) {
          continue;
        }
        result[id] = _InstalledPlugin(
          version: version,
          enabled: value['enabled'] != false,
        );
      }
      return result;
    } on FormatException {
      return <String, _InstalledPlugin>{};
    } on FileSystemException {
      return <String, _InstalledPlugin>{};
    }
  }

  static String _normalizeVersion(String raw) {
    var value = raw.trim();
    if (value.startsWith('v') || value.startsWith('V')) {
      value = value.substring(1);
    }
    if (!RegExp(r'^\d+\.\d+\.\d+([-+][0-9A-Za-z.-]+)?$').hasMatch(value)) {
      throw PluginPublishException(
        '版本号要写成 semver，例如 1.0.0：$raw',
        code: 'usage',
        exitCode: 2,
      );
    }
    return value;
  }

  static String? _normalizeRepo(String raw) {
    var value = raw.trim();
    value = value.replaceAll(RegExp(r'/+$'), '');
    if (value.endsWith('.git')) {
      value = value.substring(0, value.length - 4);
    }
    final match = RegExp(r'github\.com[:/]([^/]+)/([^/]+)$').firstMatch(value);
    if (match != null) {
      return '${match.group(1)}/${match.group(2)}';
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

  static (String, String)? _currentTarget() {
    if (Platform.isWindows) {
      return const ('windows', 'x64');
    }
    if (Platform.isMacOS) {
      return Abi.current() == Abi.macosArm64
          ? const ('macos', 'arm64')
          : const ('macos', 'x64');
    }
    return null;
  }
}

final class _InstalledPlugin {
  const _InstalledPlugin({required this.version, required this.enabled});

  final String version;
  final bool enabled;
}

Future<void> _defaultSleep(Duration duration) => Future<void>.delayed(duration);
