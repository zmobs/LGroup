import 'dart:async';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../core/app_logger.dart';
import '../core/artifact_resolver.dart';
import '../core/build_paths.dart';
import '../core/internal_reminder_api.dart';
import '../core/process_tree.dart';
import '../data/build_history_store.dart';
import '../data/project_capabilities_manifest.dart';
import '../data/project_repository.dart';
import '../models/build_record.dart';
import '../models/project_capability.dart';
import '../models/serve_runner.dart';
import '../models/project_readiness.dart';
import '../models/project_record.dart';
import '../models/quick_tool.dart';

import 'package:lgroup_reminder_core/lgroup_reminder_core.dart'
    show ReminderSeverity;
import 'package:lgroup_task_core/lgroup_task_core.dart';

import '../models/task_record.dart';
import '../modules/task/runtime/task_manager.dart';
import '../modules/task/runtime/task_submission.dart';
import 'github_actions_service.dart';
import 'quick_tools_service.dart';
import 'script_runner.dart';
import 'shell_service.dart';
import 'source_fingerprint_service.dart';
import 'static_file_server.dart';

export '../models/project_readiness.dart';

/// 源码未变化、产物仍在时跳过重复构建。
class CapabilitySkipped implements Exception {
  const CapabilitySkipped(
    this.capability,
    this.fingerprint, {
    this.remote = false,
  });

  final ProjectCapability capability;

  /// 本地构建的源码指纹；远程构建时为空。
  final SourceFingerprint? fingerprint;

  /// 远程构建命中缓存（commit + inputs 未变）。
  final bool remote;

  @override
  String toString() => '${capability.title}：${remote ? '远程构建依据未变化' : '源码未变化'}';
}

/// 工程能力编排：读取 `.dobuilder/capabilities.json`，执行构建 / 运行 /
/// 本地调试 / 打开 / 发布，并按源码指纹缓存构建结果。
class ProjectCapabilityService extends ChangeNotifier {
  ProjectCapabilityService({
    required this.repository,
    QuickToolsService? quickTools,
    SourceFingerprintService? fingerprints,
    ShellService? shell,
    BuildHistoryStore? history,
    GitHubActionsService? github,
    TaskManager? taskCenter,
    InternalReminderApi? reminders,
  }) : _quickTools = quickTools ?? QuickToolsService.instance,
       _fingerprints = fingerprints ?? SourceFingerprintService(),
       _shell = shell ?? const ShellService(),
       _history = history ?? BuildHistoryStore(repository.dataDirectory),
       _github = github ?? GitHubActionsService(),
       _taskCenter = taskCenter ?? TaskManager.instance,
       // 命名参数不能直接写成 this._reminders，只能显式赋值。
       // ignore: prefer_initializing_formals
       _reminders = reminders;

  final ProjectRepository repository;
  final QuickToolsService _quickTools;
  final SourceFingerprintService _fingerprints;
  final ShellService _shell;
  final BuildHistoryStore _history;
  final GitHubActionsService _github;
  final TaskManager _taskCenter;

  /// 内部提醒 API；为空时在构建结束时回退到进程级 [InternalReminders.current]。
  final InternalReminderApi? _reminders;

  /// 任务中心：工程构建、发布与推送等动作共用同一份记录存储。
  TaskManager get taskCenter => _taskCenter;

  /// 已启动的内置静态服务器，按 toolId 索引，便于停止与避免重复启动。
  final Map<String, StaticFileServer> _staticServers = {};

  /// 计算产物 sha256 的上限；超过只留大小 + mtime，避免每次构建都读几百 MB。
  static const int _maxHashBytes = 64 * 1024 * 1024;

  static String toolIdFor(String projectPath, String capabilityId) =>
      'project_${pathKey(projectPath)}_$capabilityId';

  /// 构建能力的执行状态 key，统一到 `build.<env>`。
  ///
  /// - v2：清单合成的构建能力 id 本身即为 `build.<env>`，规范 key 直接用它。
  /// - v1：构建能力 id 是环境名（如 `pack`），规范到 `build.pack`。
  ///
  /// 同时返回 `legacyKey`（重构前直接按能力 id 存储时用的 key），供
  /// [ProjectRecord.buildState] 回退读取旧指纹基线。
  static ({String stateKey, String legacyKey}) buildStateKeys(
    ProjectCapability capability,
  ) {
    final id = capability.id;
    if (id.startsWith('build.')) {
      return (stateKey: id, legacyKey: id.substring('build.'.length));
    }
    return (stateKey: 'build.$id', legacyKey: id);
  }

  Future<ProjectCapabilities> loadCapabilities(String projectPath) =>
      ProjectCapabilitiesManifest.read(projectPath);

  Future<SourceFingerprint> readFingerprint(
    ProjectRecord project, {
    ProjectCapabilities? capabilities,
  }) => _fingerprints.read(
    project.path,
    excludePrefixes: artifactPrefixes(project.path, capabilities),
  );

  /// 读指纹失败（非 Git 仓库等）时返回 null，调用方按「不可缓存」处理。
  Future<SourceFingerprint?> tryFingerprint(
    ProjectRecord project, {
    ProjectCapabilities? capabilities,
  }) async {
    try {
      return await readFingerprint(project, capabilities: capabilities);
    } on Object catch (error) {
      AppLogger.instance.warn(
        'Capability',
        '读取源码指纹失败，本次不启用缓存：${project.path}',
        error: error,
      );
      return null;
    }
  }

  /// 产物路径前缀：未跟踪文件里的构建产物不参与源码指纹。
  ///
  /// 每次构建都会改写产物，若把它们算进指纹，构建完成的那一刻就会被判成
  /// 「源码又变了」。含通配符时取第一个通配符之前的目录，写死路径时取文件
  /// 本身。
  List<String> artifactPrefixes(
    String projectPath,
    ProjectCapabilities? capabilities,
  ) {
    if (capabilities == null) {
      return const <String>[];
    }
    final prefixes = <String>{};
    for (final capability in capabilities.items) {
      for (final pattern in capability.artifacts) {
        final prefix = _artifactPrefix(projectPath, pattern);
        if (prefix != null) {
          prefixes.add(prefix);
        }
      }
    }
    return prefixes.toList(growable: false);
  }

  static String? _artifactPrefix(String projectPath, String pattern) {
    final trimmed = pattern.trim();
    if (trimmed.isEmpty) {
      return null;
    }
    final resolved = p.normalize(resolveBuildPath(projectPath, trimmed));
    if (!ArtifactResolver.hasWildcard(resolved)) {
      return resolved;
    }
    final index = resolved.indexOf(RegExp(r'[*?]'));
    if (index <= 0) {
      return null;
    }
    final head = resolved.substring(0, index);
    final cut = head.lastIndexOf(RegExp(r'[\\/]'));
    return cut <= 0 ? null : head.substring(0, cut);
  }

  /// 远程构建的缓存依据：本地 HEAD commit + workflow inputs（规范化串）。
  ///
  /// 与本地源码指纹不同，远程 Actions 只看已推送的 commit，本地未提交改动
  /// 不会参与远端构建，因此不能把含 dirty 的指纹当依据。
  Future<String?> remoteEvidence(
    String projectPath,
    ProjectCapability capability,
  ) async {
    if (!capability.isRemoteBuild || capability.github == null) {
      return null;
    }
    try {
      final commit = await _github.localHeadCommit(projectPath);
      if (commit.isEmpty) {
        return null;
      }
      return GitHubActionsService.evidence(commit, capability.github!);
    } on Object catch (error) {
      AppLogger.instance.warn(
        'Capability',
        '读取远程构建依据失败，本次不复用缓存：$projectPath',
        error: error,
      );
      return null;
    }
  }

  /// 计算某工程的能力就绪状态：哪些构建已是最新、哪些运行目标可用。
  ///
  /// 只有声明了构建能力才需要读源码指纹（指纹要跑几条 git 命令）；只配了
  /// 运行 / 打开 / 本地调试 / 发布能力、没有构建能力的工程直接跳过，避免列表
  /// 刷新时白跑 git。远程构建只读 HEAD commit，不跑本地指纹。
  Future<CapabilityReadiness> readiness(
    ProjectRecord project,
    ProjectCapabilities capabilities,
  ) async {
    if (capabilities.isEmpty) {
      return CapabilityReadiness.empty;
    }
    final needsFingerprint = capabilities.items.any(
      (item) => item.kind == CapabilityKind.build && !item.isRemoteBuild,
    );
    final fingerprint = needsFingerprint
        ? await tryFingerprint(project, capabilities: capabilities)
        : null;
    final upToDate = <String>{};
    final availableBuilds = <String>{};
    final available = <String>{};
    final buildEnvs = <String, BuildEnvReadiness>{};
    for (final capability in capabilities.items) {
      switch (capability.kind) {
        case CapabilityKind.build:
          final envReadiness = await buildEnvReadiness(
            project,
            capability,
            fingerprint,
          );
          buildEnvs[capability.id] = envReadiness;
          if (envReadiness.upToDate) {
            upToDate.add(capability.id);
          }
          if (await _anyArtifactExists(project.path, capability.artifacts)) {
            availableBuilds.add(capability.id);
          }
        case CapabilityKind.run:
          // 长驻运行入口（开发服务器 / 静态托管）只要有启动方式就能起，
          // 不需要预先存在的产物；打开产物的入口才取决于产物是否存在。
          if (!capability.opensArtifact ||
              await resolveArtifact(project, capabilities, capability) !=
                  null) {
            available.add(capability.id);
          }
        case CapabilityKind.open:
          if (capability.url.trim().isNotEmpty ||
              await resolveArtifact(project, capabilities, capability) !=
                  null) {
            available.add(capability.id);
          }
        case CapabilityKind.publish:
          break;
      }
    }
    return CapabilityReadiness(
      upToDateBuilds: upToDate,
      availableBuilds: availableBuilds,
      availableTargets: available,
      buildEnvs: buildEnvs,
    );
  }

  Future<bool> _anyArtifactExists(
    String projectPath,
    List<String> patterns,
  ) async {
    for (final pattern in patterns) {
      if (await _artifactExists(projectPath, pattern)) {
        return true;
      }
    }
    return false;
  }

  /// 读取单个构建能力的状态明细：是否就绪、是否构建过、上次成功时间。
  Future<BuildEnvReadiness> buildEnvReadiness(
    ProjectRecord project,
    ProjectCapability capability,
    SourceFingerprint? fingerprint,
  ) async {
    final keys = buildStateKeys(capability);
    final state = project.buildState(
      stateKey: keys.stateKey,
      legacyKey: keys.legacyKey,
    );
    final completedAt = state?.completedAt;
    return BuildEnvReadiness(
      upToDate: await isUpToDate(project, capability, fingerprint),
      everBuilt: state != null && state.fingerprint.isNotEmpty,
      completedAt: completedAt == null
          ? null
          : DateTime.fromMillisecondsSinceEpoch(completedAt),
    );
  }

  /// 构建能力是否已有可复用的产物。
  ///
  /// 这里只看「指纹与产物是否对得上」，不看 `cache` 开关：`cache: false` 的
  /// 工程只是「不跳过构建」，它的产物照样有新鲜度，运行入口和构建图标据此
  /// 判断是否过期。
  Future<bool> isUpToDate(
    ProjectRecord project,
    ProjectCapability capability,
    SourceFingerprint? fingerprint,
  ) async {
    if (capability.artifacts.isEmpty) {
      return false;
    }
    // 远程构建用 commit + inputs 作依据，忽略调用方传入的本地指纹。
    final basis = capability.isRemoteBuild
        ? await remoteEvidence(project.path, capability)
        : fingerprint?.value;
    if (basis == null || basis.isEmpty) {
      return false;
    }
    final keys = buildStateKeys(capability);
    final state = project.buildState(
      stateKey: keys.stateKey,
      legacyKey: keys.legacyKey,
    );
    if (state == null ||
        state.fingerprint.isEmpty ||
        state.fingerprint != basis ||
        state.version != SourceFingerprintService.fingerprintVersion ||
        state.buildSignature != capability.buildSignature) {
      return false;
    }
    for (final pattern in capability.artifacts) {
      if (!await _artifactExists(project.path, pattern)) {
        return false;
      }
    }
    return true;
  }

  /// 解析能力的最新产物路径；找不到返回 null。
  ///
  /// run 能力优先使用构建历史里记录的确切产物：同一目录下可能堆着多个环境 /
  /// 多次构建的文件，按 mtime 取最新只能算「碰巧」。
  Future<String?> resolveArtifact(
    ProjectRecord project,
    ProjectCapabilities capabilities,
    ProjectCapability capability,
  ) async {
    if (capability.opensArtifact && capability.artifacts.isEmpty) {
      final build = capabilities.buildFor(capability);
      if (build != null) {
        final record = await _history.latest(
          project.path,
          buildStateKeys(build).stateKey,
        );
        for (final artifact in record?.artifacts ?? const <BuildArtifact>[]) {
          if (await File(artifact.path).exists()) {
            return artifact.path;
          }
        }
      }
    }
    final patterns = effectiveArtifacts(capabilities, capability);
    if (patterns.isEmpty) {
      return null;
    }
    return ArtifactResolver.findLatest(
      resolveBuildPath(project.path, patterns.first),
    );
  }

  /// 某个构建环境最近一条成功构建记录（含确切产物清单）。
  Future<BuildRecord?> latestBuild(
    ProjectRecord project,
    ProjectCapability buildCapability,
  ) => _history.latest(project.path, buildStateKeys(buildCapability).stateKey);

  /// 某个构建环境的全部构建记录（从新到旧）。
  Future<List<BuildRecord>> buildHistory(
    ProjectRecord project,
    ProjectCapability buildCapability,
  ) => _history.history(project.path, buildStateKeys(buildCapability).stateKey);

  /// 列出能力全部历史产物（新的在前）。
  Future<List<ArtifactInfo>> listArtifacts(
    ProjectRecord project,
    ProjectCapabilities capabilities,
    ProjectCapability capability,
  ) async {
    final patterns = effectiveArtifacts(capabilities, capability);
    if (patterns.isEmpty) {
      return const <ArtifactInfo>[];
    }
    return ArtifactResolver.listArtifacts(
      resolveBuildPath(project.path, patterns.first),
    );
  }

  /// run / open 能力自身的产物；没有时回退到它依赖的构建能力。
  List<String> effectiveArtifacts(
    ProjectCapabilities capabilities,
    ProjectCapability capability,
  ) {
    if (capability.artifacts.isNotEmpty) {
      return capability.artifacts;
    }
    final build = capabilities.buildFor(capability);
    return build?.artifacts ?? const <String>[];
  }

  /// 统一入口：构建 / 运行 / 本地调试 / 打开 / 发布。
  ///
  /// 只有构建、本地调试与发布会返回正在运行的进程；运行与打开立即返回 null。
  /// 构建命中缓存时抛 [CapabilitySkipped]，由界面决定是否强制重来。
  Future<ScriptRun?> execute(
    ProjectRecord project,
    ProjectCapabilities capabilities,
    ProjectCapability capability, {
    bool force = false,
  }) {
    return switch (capability.kind) {
      CapabilityKind.build => build(
        project,
        capabilities,
        capability,
        force: force,
      ),
      // 运行按执行形态分派：长驻入口（开发服务器 / 静态托管）走启动服务，
      // 打开产物的入口走「解析产物 + 打开」。
      CapabilityKind.run =>
        capability.isLongRunning
            ? _serve(project, capabilities, capability)
            : _run(project, capabilities, capability),
      CapabilityKind.open => _openTarget(project, capabilities, capability),
      CapabilityKind.publish => _publish(project, capabilities, capability),
    };
  }

  /// 运行入口：普通策略直接打开产物；`stale: "build"` 时先构建依赖环境。
  Future<ScriptRun?> _run(
    ProjectRecord project,
    ProjectCapabilities capabilities,
    ProjectCapability capability,
  ) async {
    if (capability.usesRunner) {
      return _runWithRunner(project, capabilities, capability);
    }
    final buildCapability = capabilities.buildFor(capability);
    if (buildCapability == null || capability.stale != RunStalePolicy.build) {
      await _openTarget(project, capabilities, capability);
      return null;
    }
    final fingerprint = await tryFingerprint(
      project,
      capabilities: capabilities,
    );
    if (await isUpToDate(project, buildCapability, fingerprint)) {
      await _openTarget(project, capabilities, capability);
      return null;
    }
    final completion = Completer<ScriptRun>();
    final run = await build(
      project,
      capabilities,
      buildCapability,
      completion: completion,
    );
    unawaited(() async {
      try {
        final finished = await completion.future;
        if (!finished.succeeded) {
          AppLogger.instance.warn(
            'Capability',
            '「${buildCapability.title}」未成功，跳过运行「${capability.title}」',
          );
          return;
        }
        await _openTarget(project, capabilities, capability);
      } on Object catch (error, stackTrace) {
        AppLogger.instance.error(
          'Capability',
          '构建后运行「${capability.title}」失败',
          error: error,
          stackTrace: stackTrace,
        );
      }
    }());
    return run;
  }

  bool _isRunning(String toolId) =>
      _quickTools.runs.any((run) => run.toolId == toolId && run.isRunning);

  void _ensureNotRunning(String projectPath, ProjectCapability capability) {
    if (_isRunning(toolIdFor(projectPath, capability.id))) {
      throw StateError('「${capability.title}」正在执行，请等待完成');
    }
  }

  Future<ScriptRun> build(
    ProjectRecord project,
    ProjectCapabilities capabilities,
    ProjectCapability capability, {
    bool force = false,
    Completer<ScriptRun>? completion,
  }) async {
    if (capability.kind != CapabilityKind.build) {
      throw StateError('「${capability.title}」不是构建能力');
    }
    if (capability.isRemoteBuild) {
      return _buildRemote(
        project,
        capability,
        force: force,
        completion: completion,
      );
    }
    final script = capability.script;
    if (script == null || !script.isConfigured) {
      throw StateError('「${capability.title}」没有配置脚本');
    }
    _ensureNotRunning(project.path, capability);

    final fingerprint = await tryFingerprint(
      project,
      capabilities: capabilities,
    );
    if (!force &&
        capability.cache &&
        await isUpToDate(project, capability, fingerprint)) {
      throw CapabilitySkipped(capability, fingerprint!);
    }

    final artifactPatterns = <String>[
      for (final pattern in capability.artifacts)
        resolveBuildPath(project.path, pattern),
    ];
    final tool = _toolFor(project, capability);
    return _quickTools.runScript(
      tool,
      source: TaskRecordSource.appBuild,
      projectRoot: project.path,
      audit: TaskAudit(
        fingerprint: fingerprint?.value ?? '',
        commit: fingerprint?.headCommit ?? '',
        dirty: fingerprint?.hasWorkingChanges ?? false,
      ),
      onFinished: (finished) {
        completion?.complete(finished);
        if (finished.succeeded) {
          unawaited(
            _handleScriptSuccess(
              project.path,
              capability,
              fingerprint,
              artifactPatterns,
              finished,
            ),
          );
        }
        unawaited(_notifyBuildFinished(project, capability, finished));
      },
    );
  }

  /// 远程构建：触发 GitHub Actions → 轮询 → 下载产物 → 写基线 / 历史。
  ///
  /// 产物最终落在本地 [ProjectCapability.artifacts] 指向的位置，因此成功后的
  /// 收口逻辑与本地构建共用：run / open / 卡片状态灯全部照旧工作。
  Future<ScriptRun> _buildRemote(
    ProjectRecord project,
    ProjectCapability capability, {
    bool force = false,
    Completer<ScriptRun>? completion,
  }) async {
    final config = capability.github;
    if (config == null || !config.isValid) {
      throw StateError('「${capability.title}」的 GitHub 构建配置无效');
    }
    _ensureNotRunning(project.path, capability);

    final evidence = await remoteEvidence(project.path, capability);
    if (!force && capability.cache && evidence != null) {
      if (await isUpToDate(project, capability, null)) {
        throw CapabilitySkipped(capability, null, remote: true);
      }
    }

    final toolId = toolIdFor(project.path, capability.id);
    final runId = '${DateTime.now().microsecondsSinceEpoch}';
    GitHubRunInfo? currentRun;
    late final ScriptRun run;
    run = ScriptRun(
      id: runId,
      toolId: toolId,
      label: '${project.name} · ${capability.title}',
      scriptPath:
          '${config.repo.isEmpty ? 'origin' : config.repo}/${config.workflow}',
      startedAt: DateTime.now(),
      definition: OneShotTask(id: toolId, name: capability.title),
      onStop: () async {
        final active = currentRun;
        if (active != null && active.runId.isNotEmpty) {
          await _github.cancelRemoteRun(
            repo: await _github.resolveRepo(project.path, config.repo),
            runId: active.runId,
          );
        }
      },
    );
    final handle = await _taskCenter.submit(
      TaskSubmission(
        runId: runId,
        spec: TaskSpec(
          label: run.label,
          sourceId: TaskRecordSource.appBuild.id,
          sourceLabel: TaskRecordSource.appBuild.label,
          definitionId: toolId,
          detail: run.scriptPath,
          priority: TaskPriority.high,
          lane: 'remote',
          timeout: const Duration(hours: 2),
          cancelable: true,
          queuePolicy: TaskQueuePolicy.queue,
        ),
        onCancel: () => run.stop(),
        work: (context) async {
          _quickTools.registerManagedRun(run);
          run.markRunning();
          run.appendOutput('远程构建：${run.scriptPath}\n');
          try {
            final result = await _github.runBuild(
              projectPath: project.path,
              environment: capability.environment,
              config: config,
              onPhase: (phase, detail) {
                run.appendOutput('[${phase.label}] $detail\n');
              },
              shouldCancel: () async => context.isCancelled,
            );
            currentRun = result.info;
            for (final path in result.artifacts.take(3)) {
              context.attachArtifact(path);
            }
            await _recordRemoteState(
              project.path,
              capability,
              evidence: evidence ?? '',
              info: result.info,
            );
            run.appendOutput('运行记录：${result.info.runUrl}\n');
            run.markExited(0);
            return const TaskOutcome.succeeded(detail: '远程构建完成');
          } on GitHubBuildException catch (error) {
            if (context.isCancelled) {
              run.appendOutput('已取消：${error.message}\n');
              run.markCancelled();
              return TaskOutcome.cancelled(detail: error.message);
            }
            run.appendOutput('构建失败：${error.message}\n');
            run.markStartFailed(error);
            return TaskOutcome.failed(detail: error.message);
          } on Object catch (error, stackTrace) {
            AppLogger.instance.error(
              'Capability',
              '远程构建失败：${capability.title}',
              error: error,
              stackTrace: stackTrace,
            );
            run.appendOutput('构建失败：$error\n');
            run.markStartFailed(error);
            return TaskOutcome.failed(detail: '$error');
          } finally {
            _quickTools.unregisterManagedRun(run);
          }
        },
      ),
    );
    unawaited(
      handle.done.then((_) {
        completion?.complete(run);
        unawaited(_notifyBuildFinished(project, capability, run));
      }),
    );
    return run;
  }

  /// 远程构建成功后写本机基线与构建历史。
  Future<void> _recordRemoteState(
    String projectPath,
    ProjectCapability capability, {
    required String evidence,
    required GitHubRunInfo info,
  }) async {
    final keys = buildStateKeys(capability);
    await _recordState(
      projectPath,
      keys.stateKey,
      evidence,
      buildSignature: capability.buildSignature,
    );
    final artifacts = <BuildArtifact>[];
    final seen = <String>{};
    for (final pattern in capability.artifacts) {
      final resolved = resolveBuildPath(projectPath, pattern);
      for (final item in await ArtifactResolver.listArtifacts(resolved)) {
        final path = p.normalize(item.path);
        if (!seen.add(path)) {
          continue;
        }
        var size = 0;
        try {
          size = (await File(path).stat()).size;
        } on Object {
          // 读不到大小不影响记录。
        }
        artifacts.add(
          BuildArtifact(
            path: path,
            size: size,
            modifiedAt: item.modified.millisecondsSinceEpoch,
          ),
        );
      }
    }
    if (artifacts.isEmpty) {
      return;
    }
    try {
      await _history.append(
        BuildRecord(
          projectPath: projectPath,
          capabilityId: keys.stateKey,
          finishedAt: DateTime.now().millisecondsSinceEpoch,
          fingerprint: evidence,
          fingerprintVersion: SourceFingerprintService.fingerprintVersion,
          buildSignature: capability.buildSignature,
          commit: info.commit,
          tree: '',
          dirty: false,
          artifacts: artifacts,
          remote: RemoteBuildRecord(
            runId: info.runId,
            runUrl: info.runUrl,
            commit: info.commit,
            conclusion: info.conclusion,
          ),
        ),
      );
    } on Object catch (error, stackTrace) {
      AppLogger.instance.error(
        'Capability',
        '写入远程构建历史失败',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }

  /// 构建/本地调试/发布共同使用的脚本执行配置。
  QuickTool _toolFor(ProjectRecord project, ProjectCapability capability) {
    final script = capability.script;
    final scriptPath = resolveBuildPath(project.path, script?.path ?? '');
    final working = script?.workingDirectory.trim() ?? '';
    final workingDirectory = working.isEmpty
        ? null
        : resolveBuildPath(project.path, working);
    final artifacts = <String>[
      for (final pattern in capability.artifacts)
        resolveBuildPath(project.path, pattern),
    ];
    return QuickTool(
      id: toolIdFor(project.path, capability.id),
      iconKey: capability.kind.iconKey,
      label: '${project.name} · ${capability.title}',
      kind: QuickToolKind.script,
      scriptPath: scriptPath,
      arguments: script?.arguments ?? const <String>[],
      workingDirectory: workingDirectory,
      runInBackground: true,
      artifactPattern: artifacts.isEmpty ? '' : artifacts.first,
      environment: capability.vars,
    );
  }

  Future<ScriptRun?> _openTarget(
    ProjectRecord project,
    ProjectCapabilities capabilities,
    ProjectCapability capability,
  ) async {
    final url = capability.url.trim();
    if (url.isNotEmpty) {
      await _shell.openUrl(url);
      return null;
    }
    final build = capabilities.buildFor(capability);
    if (build != null) {
      // 构建正在写产物时不要启动它：Windows 会锁住 exe，启动的也可能是半成品。
      if (_isRunning(toolIdFor(project.path, build.id))) {
        throw StateError('「${build.title}」正在构建，完成后再运行「${capability.title}」');
      }
    }
    final path = await resolveArtifact(project, capabilities, capability);
    if (path == null || path.isEmpty) {
      throw StateError('未找到「${capability.title}」的产物，请先构建。');
    }
    await _shell.openPath(path);
    return null;
  }

  /// 本地调试：内置运行器 / 常驻脚本 / 内置静态服务器；配置网址时等就绪再打开浏览器。
  Future<ScriptRun> _serve(
    ProjectRecord project,
    ProjectCapabilities capabilities,
    ProjectCapability capability,
  ) async {
    final url = capability.url.trim();
    if (capability.usesRunner) {
      return _serveWithRunner(project, capabilities, capability);
    }
    if (capability.usesBuiltInServer) {
      return _serveStatic(project, capability, url);
    }
    final script = capability.script;
    if (script == null || !script.isConfigured) {
      throw StateError('「${capability.title}」没有配置脚本或 staticRoot');
    }
    final run = await _quickTools.runScript(
      _toolFor(project, capability),
      source: TaskRecordSource.appBuild,
      projectRoot: project.path,
    );
    if (url.isNotEmpty) {
      unawaited(_openWhenReady(url));
    }
    return run;
  }

  /// 内置运行器（flutter-web / go / java）：检测工具链 → 预检端口 → 起进程。
  Future<ScriptRun> _serveWithRunner(
    ProjectRecord project,
    ProjectCapabilities capabilities,
    ProjectCapability capability,
  ) async {
    final spec = ServeRunnerSpec.find(capability.runnerId);
    if (spec == null) {
      throw StateError(
        '「${capability.title}」使用了未知运行器「${capability.runnerId}」；'
        '可用：${kServeRunnerSpecs.keys.join(' / ')}',
      );
    }
    final toolId = toolIdFor(project.path, capability.id);
    if (_isRunning(toolId)) {
      throw StateError('「${capability.title}」已经在运行');
    }
    await _ensureToolchain(spec);

    int? port;
    if (spec.requiresPort) {
      final fixed = capability.port;
      if (fixed == null) {
        port = await _pickFreePort();
      } else {
        await _assertPortFree(fixed, capability.title);
        port = fixed;
      }
    }

    final artifact = spec.commandTemplate.contains('{artifact}')
        ? (await resolveArtifact(project, capabilities, capability) ?? '')
        : '';
    final command = expandRunnerCommand(
      spec.commandTemplate,
      port: port,
      artifact: artifact,
    );
    final url = resolveRunnerUrl(capability.url, port);
    final run = await _startRunnerProcess(
      project: project,
      capability: capability,
      spec: spec,
      command: command,
      toolId: toolId,
      port: port,
    );
    run.appendOutput('启动命令：$command\n');
    if (url.isNotEmpty) {
      run.appendOutput('访问地址：$url\n');
    }
    AppLogger.instance.info(
      'Capability',
      '${capability.title} 已由运行器 ${spec.id} 启动：$command',
    );
    if (url.isNotEmpty) {
      final health = resolveHealthUrl(url, capability.healthUrl);
      unawaited(_openWhenReady(url, health: health));
    }
    return run;
  }

  /// 运行入口（内置运行器）：先按 `stale` 语义补齐产物，再起进程。
  Future<ScriptRun> _runWithRunner(
    ProjectRecord project,
    ProjectCapabilities capabilities,
    ProjectCapability capability,
  ) async {
    final spec = ServeRunnerSpec.find(capability.runnerId);
    if (spec == null) {
      throw StateError('「${capability.title}」使用了未知运行器「${capability.runnerId}」');
    }
    var artifact = await resolveArtifact(project, capabilities, capability);
    if (artifact == null && capability.stale == RunStalePolicy.build) {
      final buildCapability = capabilities.buildFor(capability);
      if (buildCapability != null) {
        final completion = Completer<ScriptRun>();
        try {
          await build(
            project,
            capabilities,
            buildCapability,
            completion: completion,
          );
        } on CapabilitySkipped {
          // 命中缓存：产物就是最新的，直接用。
          artifact = await resolveArtifact(project, capabilities, capability);
        }
        if (artifact == null) {
          final finished = await completion.future;
          if (!finished.succeeded) {
            throw StateError(
              '「${buildCapability.title}」未成功，无法运行「${capability.title}」',
            );
          }
          artifact = await resolveArtifact(project, capabilities, capability);
        }
      }
    }
    if (artifact == null || artifact.isEmpty) {
      throw StateError('未找到「${capability.title}」的产物，请先构建。');
    }
    final toolId = toolIdFor(project.path, capability.id);
    if (_isRunning(toolId)) {
      throw StateError('「${capability.title}」已经在运行');
    }
    final run = await _startRunnerProcess(
      project: project,
      capability: capability,
      spec: spec,
      command: expandRunnerCommand(spec.commandTemplate, artifact: artifact),
      toolId: toolId,
    );
    run.appendOutput('启动程序：$artifact\n');
    AppLogger.instance.info('Capability', '${capability.title} 已启动：$artifact');
    return run;
  }

  /// 真正起一个运行器进程，并把 stdout / stderr 接到 [ScriptRun] 上。
  Future<ScriptRun> _startRunnerProcess({
    required ProjectRecord project,
    required ProjectCapability capability,
    required ServeRunnerSpec spec,
    required String command,
    required String toolId,
    int? port,
  }) async {
    final workDirectory = _runnerWorkingDirectory(project, capability);
    final environment = Map<String, String>.from(Platform.environment);
    if (port != null) {
      // 约定：不认命令行端口的服务（Go / Spring Boot）读这两个环境变量。
      environment['PORT'] = '$port';
      environment['SERVER_PORT'] = '$port';
    }
    environment.addAll(capability.vars);
    final runId = '${DateTime.now().microsecondsSinceEpoch}';
    final started = Completer<ScriptRun>();
    Process? currentProcess;
    late final ScriptRun run;
    run = ScriptRun(
      id: runId,
      toolId: toolId,
      label: '${project.name} · ${capability.title}',
      scriptPath: command,
      startedAt: DateTime.now(),
      definition: OneShotTask(id: toolId, name: capability.title),
      onStop: () async {
        final process = currentProcess;
        if (process != null) {
          await killProcessTree(process);
        }
      },
    );
    final handle = await _taskCenter.submit(
      TaskSubmission(
        runId: runId,
        spec: TaskSpec(
          label: run.label,
          sourceId: TaskRecordSource.appBuild.id,
          sourceLabel: TaskRecordSource.appBuild.label,
          definitionId: toolId,
          detail: command,
          priority: TaskPriority.normal,
          lane: 'process',
          timeout: Duration.zero,
          cancelable: true,
          queuePolicy: TaskQueuePolicy.skipIfRunning,
        ),
        onCancel: () => run.stop(),
        work: (context) async {
          final Process process;
          try {
            if (spec.directExec) {
              process = await Process.start(
                command.replaceAll('"', ''),
                const [],
                workingDirectory: workDirectory,
                environment: environment,
              );
            } else {
              process = await Process.start(
                command,
                const [],
                workingDirectory: workDirectory,
                environment: environment,
                runInShell: true,
              );
            }
          } on ProcessException catch (error) {
            final failure = StateError(
              '「${capability.title}」启动失败：${error.message}\n${spec.detectHint}',
            );
            if (!started.isCompleted) {
              started.completeError(failure);
            }
            return TaskOutcome.failed(detail: failure.message);
          }
          currentProcess = process;
          process.stdout
              .transform(systemEncoding.decoder)
              .listen(run.appendOutput);
          process.stderr
              .transform(systemEncoding.decoder)
              .listen(run.appendOutput);
          run.markRunning();
          _quickTools.registerManagedRun(run);
          if (!started.isCompleted) {
            started.complete(run);
          }
          try {
            final code = await process.exitCode;
            if (!run.isActive) {
              return context.isCancelled
                  ? const TaskOutcome.cancelled(detail: '已停止')
                  : const TaskOutcome.succeeded(detail: '退出码 0');
            }
            run.markExited(code);
            AppLogger.instance.info('Capability', '${run.label} 已结束，退出码 $code');
            return code == 0
                ? const TaskOutcome.succeeded(detail: '退出码 0')
                : TaskOutcome.failed(detail: '退出码 $code');
          } finally {
            _quickTools.unregisterManagedRun(run);
          }
        },
      ),
    );
    unawaited(handle.done);
    final ScriptRun startedRun;
    try {
      startedRun = await started.future;
    } catch (error) {
      await handle.done;
      rethrow;
    }
    return startedRun;
  }

  /// 检测工具链：任一检测命令成功即视为可用，否则按运行器的指引报错。
  Future<void> _ensureToolchain(ServeRunnerSpec spec) async {
    for (final command in spec.detectCommands) {
      try {
        final result = await Process.run(
          command.first,
          command.sublist(1),
          runInShell: true,
        );
        if (result.exitCode == 0) {
          return;
        }
      } on Object {
        continue;
      }
    }
    throw StateError(
      spec.detectHint.isEmpty ? '没有找到「${spec.label}」需要的工具链' : spec.detectHint,
    );
  }

  String _runnerWorkingDirectory(
    ProjectRecord project,
    ProjectCapability capability,
  ) {
    final configured = capability.workingDirectory.trim();
    if (configured.isEmpty) {
      return project.path;
    }
    return resolveBuildPath(project.path, configured);
  }

  /// 让系统分配一个空闲端口。
  ///
  /// 绑定后立即释放，存在极小的被抢窗口；子进程起不来时预检信息会兜底说明。
  Future<int> _pickFreePort() async {
    final socket = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final port = socket.port;
    await socket.close();
    return port;
  }

  /// 启动前预检端口，被占时直接报出占用进程，避免子进程只能报模糊的 10048。
  Future<void> _assertPortFree(int port, String title) async {
    final owner = await _portOwner(port);
    if (owner == null) {
      return;
    }
    throw StateError(
      '「$title」需要端口 $port，但它已被 PID ${owner.pid}（${owner.name}）占用——'
      '先停止该进程，或把 port 改成 "auto" 让 LGroup 自动分配',
    );
  }

  Future<({int pid, String name})?> _portOwner(int port) async {
    try {
      if (Platform.isWindows) {
        final result = await Process.run('netstat', ['-ano', '-p', 'TCP']);
        if (result.exitCode != 0) {
          return null;
        }
        final pid = tcpListenerPid('${result.stdout}', port);
        return pid == null ? null : (pid: pid, name: await _processName(pid));
      }
      final result = await Process.run('lsof', [
        '-nP',
        '-iTCP:$port',
        '-sTCP:LISTEN',
        '-t',
      ]);
      if (result.exitCode != 0) {
        return null;
      }
      final pid = lsofListenerPid('${result.stdout}');
      return pid == null ? null : (pid: pid, name: await _processName(pid));
    } on Object {
      // 预检只负责把报错说清楚；查不到就交给子进程自己报端口冲突。
      return null;
    }
  }

  Future<String> _processName(int pid) async {
    try {
      if (Platform.isWindows) {
        final result = await Process.run('tasklist', [
          '/FI',
          'PID eq $pid',
          '/FO',
          'CSV',
          '/NH',
        ]);
        final output = '${result.stdout}'.trim();
        if (output.isEmpty || output.startsWith('INFO:')) {
          return '未知进程';
        }
        final name = output
            .split('\n')
            .first
            .split('","')
            .first
            .replaceAll('"', '');
        return name.trim().isEmpty ? '未知进程' : name.trim();
      }
      final result = await Process.run('ps', ['-p', '$pid', '-o', 'comm=']);
      final name = '${result.stdout}'.trim();
      return name.isEmpty ? '未知进程' : name;
    } on Object {
      return '未知进程';
    }
  }

  /// 用内置静态服务器托管 staticRoot，无需 Python / Node 等外部运行时。
  Future<ScriptRun> _serveStatic(
    ProjectRecord project,
    ProjectCapability capability,
    String url,
  ) async {
    final toolId = toolIdFor(project.path, capability.id);
    final existing = _staticServers[toolId];
    if (existing != null && existing.isRunning) {
      throw StateError('「${capability.title}」已经在运行');
    }
    final root = resolveBuildPath(project.path, capability.staticRoot);
    final port = _portFromUrl(url);
    if (port == null) {
      throw StateError('「${capability.title}」的 url 缺少有效端口：$url');
    }
    final server = StaticFileServer(root: root, port: port);
    final runId = '${DateTime.now().microsecondsSinceEpoch}';
    final started = Completer<ScriptRun>();
    final stopped = Completer<void>();
    late final ScriptRun run;
    run = ScriptRun(
      id: runId,
      toolId: toolId,
      label: '${project.name} · ${capability.title}',
      scriptPath: root,
      startedAt: DateTime.now(),
      definition: OneShotTask(id: toolId, name: capability.title),
      onStop: () async {
        await server.stop();
        _staticServers.remove(toolId);
        if (!stopped.isCompleted) {
          stopped.complete();
        }
      },
    );
    final handle = await _taskCenter.submit(
      TaskSubmission(
        runId: runId,
        spec: TaskSpec(
          label: run.label,
          sourceId: TaskRecordSource.appBuild.id,
          sourceLabel: TaskRecordSource.appBuild.label,
          definitionId: toolId,
          detail: root,
          priority: TaskPriority.normal,
          lane: 'device',
          timeout: Duration.zero,
          cancelable: true,
          queuePolicy: TaskQueuePolicy.skipIfRunning,
        ),
        onCancel: () => run.stop(),
        work: (context) async {
          try {
            await server.start();
          } on Object catch (error) {
            final failure = StateError('「${capability.title}」启动静态服务器失败：$error');
            if (!started.isCompleted) {
              started.completeError(failure);
            }
            return TaskOutcome.failed(detail: failure.message);
          }
          _staticServers[toolId] = server;
          run.appendOutput('已托管 $root 到 http://127.0.0.1:$port\n');
          run.markRunning();
          _quickTools.registerManagedRun(run);
          if (!started.isCompleted) {
            started.complete(run);
          }
          try {
            await stopped.future;
            return const TaskOutcome.cancelled(detail: '已停止');
          } finally {
            _quickTools.unregisterManagedRun(run);
          }
        },
      ),
    );
    unawaited(handle.done);
    final ScriptRun startedRun;
    try {
      startedRun = await started.future;
    } catch (error) {
      await handle.done;
      rethrow;
    }
    if (url.isNotEmpty) {
      unawaited(_openWhenReady(url));
    }
    AppLogger.instance.info('Capability', '${capability.title} 静态服务器已启动：$root');
    return startedRun;
  }

  /// 从 url 解析端口；无显式端口时按 scheme 取 80 / 443。
  static int? _portFromUrl(String url) {
    final uri = Uri.tryParse(url);
    if (uri == null || uri.host.isEmpty) {
      return null;
    }
    if (uri.hasPort) {
      return uri.port;
    }
    return uri.scheme == 'https' ? 443 : 80;
  }

  /// 发布：发布脚本自带构建与上传逻辑，LGroup 只负责启动并记录时间。
  Future<ScriptRun> _publish(
    ProjectRecord project,
    ProjectCapabilities capabilities,
    ProjectCapability capability, {
    Completer<ScriptRun>? completion,
  }) async {
    final script = capability.script;
    if (script == null || !script.isConfigured) {
      throw StateError('「${capability.title}」没有配置脚本');
    }
    final fingerprint = await tryFingerprint(
      project,
      capabilities: capabilities,
    );
    return _quickTools.runScript(
      _toolFor(project, capability),
      source: TaskRecordSource.appBuild,
      projectRoot: project.path,
      audit: TaskAudit(
        fingerprint: fingerprint?.value ?? '',
        commit: fingerprint?.headCommit ?? '',
        dirty: fingerprint?.hasWorkingChanges ?? false,
      ),
      onFinished: (finished) {
        completion?.complete(finished);
        if (!finished.succeeded) {
          return;
        }
        unawaited(
          _recordState(
            project.path,
            capability.id,
            fingerprint?.value ?? '',
            buildSignature: capability.buildSignature,
          ),
        );
      },
    );
  }

  Future<void> cancel(ScriptRun run) => _quickTools.cancelRun(run);

  /// 等服务就绪后再打开浏览器。
  ///
  /// [health] 非空时按 HTTP 健康检查判定（端口通但接口报错不算就绪）；
  /// 为空时退回 TCP 端口探测。
  Future<void> _openWhenReady(String url, {String health = ''}) async {
    final uri = Uri.tryParse(url);
    final host = uri?.host ?? '';
    if (host.isEmpty) {
      await Future<void>.delayed(const Duration(seconds: 3));
      await _shell.openUrl(url);
      return;
    }
    final port = uri!.hasPort ? uri.port : (uri.scheme == 'https' ? 443 : 80);
    final deadline = DateTime.now().add(const Duration(seconds: 120));
    while (DateTime.now().isBefore(deadline)) {
      try {
        if (health.isNotEmpty) {
          if (!await _httpHealthy(health)) {
            throw StateError('健康检查未通过');
          }
        } else {
          final socket = await Socket.connect(
            host,
            port,
            timeout: const Duration(milliseconds: 800),
          );
          socket.destroy();
        }
        await _shell.openUrl(url);
        return;
      } on Object {
        await Future<void>.delayed(const Duration(milliseconds: 800));
      }
    }
    AppLogger.instance.warn('Capability', '本地服务 $url 在 120s 内未就绪，跳过自动打开');
  }

  /// 健康检查：2xx / 3xx 视为就绪，其余（含连接失败）返回 false。
  Future<bool> _httpHealthy(String url) async {
    final uri = Uri.tryParse(url);
    if (uri == null || uri.host.isEmpty) {
      return true;
    }
    final client = HttpClient()
      ..connectionTimeout = const Duration(milliseconds: 800);
    try {
      final request = await client.getUrl(uri);
      final response = await request.close().timeout(
        const Duration(seconds: 2),
      );
      await response.drain<void>();
      return response.statusCode >= 200 && response.statusCode < 400;
    } on Object {
      return false;
    } finally {
      client.close(force: true);
    }
  }

  /// 构建结束（成功或失败）后向提醒中心投递一条待确认通知。
  ///
  /// 取消的构建不发提醒；没有绑定任何提醒实现时静默跳过。
  Future<void> _notifyBuildFinished(
    ProjectRecord project,
    ProjectCapability capability,
    ScriptRun run,
  ) async {
    final reminders = _reminders ?? InternalReminders.current;
    if (reminders == null || run.status == TaskStatus.cancelled) {
      return;
    }
    final succeeded = run.succeeded;
    final title =
        '「${project.name} · ${capability.title}」${succeeded ? '构建完成' : '构建失败'}';
    final lines = <String>[
      if (succeeded)
        '产物已生成，可以继续运行或发布。'
      else if (run.error != null)
        '${run.error}'
      else if (run.exitCode != null)
        '退出码 ${run.exitCode}'
      else if (run.detail.trim().isNotEmpty)
        run.detail.trim()
      else
        '请打开任务中心查看日志。',
      '工程：${project.name}',
      '目录：${project.path}',
    ];
    try {
      await reminders.postNotice(
        InternalReminderNotice(
          title: title,
          body: lines.join('\n'),
          source: 'projects',
          severity: succeeded ? ReminderSeverity.info : ReminderSeverity.error,
        ),
      );
    } on Object catch (error, stackTrace) {
      AppLogger.instance.error(
        'Capability',
        '发送构建结果提醒失败：${capability.title}',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }

  Future<void> _handleScriptSuccess(
    String projectPath,
    ProjectCapability capability,
    SourceFingerprint? fingerprint,
    List<String> artifactPatterns,
    ScriptRun run,
  ) async {
    if (artifactPatterns.isNotEmpty) {
      for (final pattern in artifactPatterns) {
        final latest = await ArtifactResolver.findLatest(pattern);
        if (latest == null || latest.isEmpty) {
          AppLogger.instance.warn(
            'Capability',
            '${capability.title} 退出码 0，但没有匹配到产物（$pattern），已跳过状态更新',
          );
          return;
        }
      }
      if (artifactPatterns.isNotEmpty) {
        try {
          final latest = await ArtifactResolver.findLatest(
            artifactPatterns.first,
          );
          if (latest != null) {
            final modified = await File(latest).lastModified();
            if (modified.isBefore(
              run.startedAt.subtract(const Duration(seconds: 2)),
            )) {
              AppLogger.instance.warn(
                'Capability',
                '${capability.title} 退出码 0，但产物 $latest 未在本次运行中更新，仍按成功处理',
              );
            }
          }
        } catch (_) {
          // 读不到时间戳不影响状态写入。
        }
      }
    }
    await _recordState(
      projectPath,
      buildStateKeys(capability).stateKey,
      fingerprint?.value ?? '',
      buildSignature: capability.buildSignature,
    );
    await _recordBuildHistory(
      projectPath,
      capability,
      fingerprint,
      artifactPatterns,
    );
  }

  /// 构建成功后把确切产物清单写进构建历史；失败只记日志，不影响主流程。
  Future<void> _recordBuildHistory(
    String projectPath,
    ProjectCapability capability,
    SourceFingerprint? fingerprint,
    List<String> artifactPatterns,
  ) async {
    final artifacts = <BuildArtifact>[];
    final seen = <String>{};
    for (final pattern in artifactPatterns) {
      final infos = await ArtifactResolver.listArtifacts(pattern);
      for (final info in infos.take(10)) {
        final path = p.normalize(info.path);
        if (!seen.add(path)) {
          continue;
        }
        var size = 0;
        var hash = '';
        try {
          final stat = await File(path).stat();
          size = stat.size;
          if (size <= _maxHashBytes) {
            hash = (await sha256.bind(File(path).openRead()).first).toString();
          }
        } on Object {
          // 读不到大小 / 哈希时只留路径，不影响运行。
        }
        artifacts.add(
          BuildArtifact(
            path: path,
            size: size,
            modifiedAt: info.modified.millisecondsSinceEpoch,
            sha256: hash,
          ),
        );
      }
    }
    if (artifacts.isEmpty) {
      return;
    }
    try {
      await _history.append(
        BuildRecord(
          projectPath: projectPath,
          capabilityId: buildStateKeys(capability).stateKey,
          finishedAt: DateTime.now().millisecondsSinceEpoch,
          fingerprint: fingerprint?.value ?? '',
          fingerprintVersion: SourceFingerprintService.fingerprintVersion,
          buildSignature: capability.buildSignature,
          commit: fingerprint?.headCommit ?? '',
          tree: fingerprint?.treeHash ?? '',
          dirty: fingerprint?.hasWorkingChanges ?? false,
          artifacts: artifacts,
        ),
      );
    } on Object catch (error, stackTrace) {
      AppLogger.instance.error(
        'Capability',
        '写入构建历史失败',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }

  Future<void> _recordState(
    String projectPath,
    String capabilityId,
    String fingerprint, {
    String buildSignature = '',
  }) async {
    try {
      final updated = await repository.updateCapabilityState(
        projectPath,
        capabilityId,
        CapabilityState(
          fingerprint: fingerprint,
          completedAt: DateTime.now().millisecondsSinceEpoch,
          version: SourceFingerprintService.fingerprintVersion,
          buildSignature: buildSignature,
        ),
      );
      if (updated == null) {
        return;
      }
      AppLogger.instance.info(
        'Capability',
        '${updated.name} · $capabilityId 已更新执行状态',
      );
      notifyListeners();
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Capability',
        '写回能力执行状态失败',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }

  Future<bool> _artifactExists(String projectPath, String pattern) async {
    final resolved = resolveBuildPath(projectPath, pattern);
    if (resolved.isEmpty) {
      return false;
    }
    final latest = await ArtifactResolver.findLatest(resolved);
    return latest != null && latest.isNotEmpty;
  }

  static String pathKey(String path) =>
      p.basename(p.normalize(path)).replaceAll(RegExp(r'[^A-Za-z0-9]'), '_');
}
