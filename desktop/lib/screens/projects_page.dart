import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import 'package:lgroup_app_kit/core/app_confirm.dart';
import 'package:lgroup_app_kit/core/app_feedback.dart';
import 'package:lgroup_app_kit/core/app_logger.dart';
import 'package:lgroup_app_kit/core/app_text_styles.dart';
import 'package:lgroup_app_kit/core/formatters.dart';
import 'package:lgroup_app_kit/core/internal_reminder_api.dart';
import 'package:lgroup_app_kit/core/project_grouping.dart';
import 'package:lgroup_app_kit/core/web_link.dart';
import 'package:lgroup_app_kit/data/app_config.dart';
import 'package:lgroup_app_kit/data/project_groups_store.dart';
import 'package:lgroup_app_kit/data/project_memory_store.dart';
import 'package:lgroup_app_kit/data/project_repository.dart';
import 'package:lgroup_app_kit/models/chat_models.dart'
    show normalizeGitRemoteUrl;
import 'package:lgroup_app_kit/models/git_status.dart';
import 'package:lgroup_app_kit/models/project_artifact_status.dart';
import 'package:lgroup_app_kit/models/project_capability.dart';
import 'package:lgroup_app_kit/models/project_health.dart';
import 'package:lgroup_app_kit/models/project_record.dart';
import 'package:lgroup_task_core/lgroup_task_core.dart';
import 'package:lgroup_app_kit/models/task_record.dart';
import 'package:lgroup_app_kit/modules/task/runtime/task_manager.dart';
import 'package:lgroup_app_kit/modules/task/runtime/task_submission.dart';
import 'package:lgroup_app_kit/services/git_status_service.dart';
import 'package:lgroup_app_kit/services/chat/account_controller.dart';
import 'package:lgroup_app_kit/services/chat/inventory_service.dart'
    show CloudInventory, CloudProject, CloudProjectGroup;
import 'package:lgroup_app_kit/services/git/git_provider_catalog.dart';
import 'package:lgroup_app_kit/services/project_capability_service.dart';
import 'package:lgroup_app_kit/services/project_presence_service.dart';
import 'package:lgroup_app_kit/services/projects/project_extension_sync.dart';
import 'package:lgroup_app_kit/services/projects/project_memory_sync.dart';
import 'package:lgroup_app_kit/services/quick_tools_service.dart';
import 'package:lgroup_app_kit/services/remote_artifact_service.dart';
import 'package:lgroup_app_kit/services/remote_version_service.dart';
import 'package:lgroup_app_kit/services/script_runner.dart';
import 'package:lgroup_app_kit/services/shell_service.dart';
import 'package:lgroup_app_kit/widgets/app_skeleton.dart';
import 'package:lgroup_app_kit/widgets/empty_state.dart';
import 'package:lgroup_app_kit/widgets/cloud_project_card.dart';
import 'package:lgroup_app_kit/widgets/git_fetch_progress_dialog.dart';
import 'package:lgroup_app_kit/widgets/git_push_progress_dialog.dart';
import 'package:lgroup_app_kit/widgets/git_sync_badge.dart';
import 'package:lgroup_app_kit/widgets/missing_projects_dialog.dart';
import 'package:lgroup_app_kit/widgets/project_banners.dart';
import 'package:lgroup_app_kit/widgets/project_alias_dialog.dart';
import 'package:lgroup_app_kit/widgets/project_group_dialogs.dart';
import 'package:lgroup_app_kit/widgets/projects_header.dart';
import 'package:lgroup_app_kit/widgets/project_card.dart';
import 'package:lgroup_app_kit/widgets/remote_artifact_dialog.dart';
import 'package:lgroup_app_kit/widgets/remote_url_dialog.dart';

import 'project_workspace.dart';

import 'package:lgroup_app_kit/core/design_tokens.dart';

/// 展开状态里代表「未分组」的键。
///
/// 未分组在 [ProjectGroupView] 里的名字是空串，这里换成固定串，避免和真实
/// 分组名混淆（真实分组名不允许为空）。
const String _ungroupedGroupKey = '__ungrouped__';

class ProjectsPage extends StatefulWidget {
  const ProjectsPage({
    super.key,
    required this.repository,
    this.onChanged,
    this.gitStatusService,
    this.shellService,
    this.presenceService,
    this.dataDirectory,
    this.isActive = true,
    this.remoteVersionService,
    this.remoteArtifactService,
    this.capabilityService,
    this.quickTools,
    this.reminders,
    this.account,
    this.onOpenAccount,
  });

  final ProjectRepository repository;
  final VoidCallback? onChanged;
  final GitStatusService? gitStatusService;
  final ShellService? shellService;

  /// 检查工程目录是否还在磁盘上；用于发现被外部删除或改名的工程。
  final ProjectPresenceService? presenceService;

  final Directory? dataDirectory;

  /// 当前页面是否处于可见的 Tab，重新可见时会刷新一次 Git 状态。
  final bool isActive;

  /// 线上版本对比服务；测试可注入假实现，为空时按需创建。
  final RemoteVersionService? remoteVersionService;

  /// GitHub 产物只读查询服务；测试可注入假实现，为空时按需创建。
  final RemoteArtifactService? remoteArtifactService;

  /// 能力编排与脚本运行记录服务。
  ///
  /// 主力端不传，按需创建并沿用全局单例；分身端注入指向 agent 目录的实例，
  /// 让构建脚本与任务记录都留在分身自己的数据目录里。
  final ProjectCapabilityService? capabilityService;
  final QuickToolsService? quickTools;

  /// 内部提醒 API；页面自建能力服务时注入，用于构建结束通知。
  final InternalReminderApi? reminders;

  /// 全局账号状态；登录 / 换账号后重拉账号工程目录。
  final AccountController? account;

  /// 未登录时打开登录入口；为空则不显示「去登录」按钮。
  final VoidCallback? onOpenAccount;

  @override
  State<ProjectsPage> createState() => _ProjectsPageState();
}

class _ProjectsPageState extends State<ProjectsPage> {
  late final GitStatusService _gitStatus =
      widget.gitStatusService ?? GitStatusService();
  late final ShellService _shell = widget.shellService ?? const ShellService();
  late final ProjectPresenceService _presence =
      widget.presenceService ?? const ProjectPresenceService();
  late final ProjectCapabilityService _capabilityService =
      widget.capabilityService ??
      ProjectCapabilityService(
        repository: widget.repository,
        reminders: widget.reminders,
      );

  /// 推送进度与结果统一写进任务中心（与工程构建共用同一份存储）。
  TaskManager get _taskCenter => _capabilityService.taskCenter;

  late final ProjectGroupsStore _groupsStore = ProjectGroupsStore(
    widget.repository.dataDirectory,
  );
  late final ProjectExtensionSync _extensionSync = ProjectExtensionSync(
    widget.repository,
    _gitStatus,
  );
  late final ProjectMemoryStore _memoryStore = ProjectMemoryStore(
    rootDirectory: widget.repository.dataDirectory,
  );
  late final ProjectMemorySync _memorySync = ProjectMemorySync(
    _memoryStore,
    widget.repository.dataDirectory,
  );
  final Map<String, GitStatus?> _gitStatuses = {};
  List<ProjectRecord> _records = [];

  /// 账号里的全部工程（含本机已下载的），按账号清单原样保存。
  List<CloudProject> _cloudProjects = const <CloudProject>[];

  /// 账号级分组顺序；登录后以服务端为准，未登录时为空、回退本机顺序。
  List<String> _cloudGroupOrder = const <String>[];

  /// 本机工程路径 → 规范化远程地址；匹配账号工程的身份依据。
  final Map<String, String> _remoteByPath = <String, String>{};

  /// 正在下载的账号工程 id。
  final Set<String> _downloading = <String>{};

  /// 账号里存在、但本机还没下载的工程（按规范化远程地址去重）。
  List<CloudProject> get _cloudOnlyProjects {
    final localRemotes = <String>{
      for (final record in _records)
        if ((_remoteByPath[record.path] ?? '').isNotEmpty)
          _remoteByPath[record.path]!,
    };
    return _cloudProjects
        .where(
          (project) =>
              normalizeGitRemoteUrl(project.remoteUrl).isNotEmpty &&
              !localRemotes.contains(normalizeGitRemoteUrl(project.remoteUrl)),
        )
        .toList(growable: false);
  }

  /// 当前是否登录账号；未登录时不展示任何工程数据。
  ///
  /// 分身端（测试 / agent）不传 account，保持旧行为按本机记录展示。
  bool get _signedIn => widget.account?.signedIn ?? true;

  ProjectRecord? _current;
  bool _loading = true;
  bool _picking = false;
  bool _refreshingGit = false;

  /// 一次「刷新」的完整周期是否仍在进行：Git 读取 + 能力加载 + 线上版本对比。
  /// 刷新按钮的转圈以此为准，确保线上对比跑完前按钮保持「刷新中」。
  bool _refreshingAll = false;
  bool? _gitAvailable;
  int _gitToken = 0;

  /// 正在推送的工程路径（单个推送或批量推送中的工程都记在这里）。
  final Set<String> _pushing = {};

  /// 正在批量推送的批次标识（`all` 或分组 key）；不同分组的批次可并行。
  final Set<String> _batchPushingKeys = {};

  /// 「所有工程」批次的标识。
  static const String _allPushKey = 'all';

  /// 正在「获取远端更新」的工程路径，防止同一工程重复发起 fetch。
  final Set<String> _fetching = {};

  late final QuickToolsService _quickTools =
      widget.quickTools ?? QuickToolsService.instance;

  /// 工程路径 → 工程在 `.dobuilder/capabilities.json` 中声明的能力。
  final Map<String, ProjectCapabilities> _capabilities = {};

  /// 工程路径 → 能力就绪状态（构建是否可复用、运行目标是否存在）。
  final Map<String, CapabilityReadiness> _readiness = {};

  /// 分组名顺序，持久化在 `project_groups.json`。
  List<String> _groupOrder = const [];

  /// 已展开的分组名；首次加载会自动展开第一个分组，其余记住本次会话的开合状态。
  final Set<String> _expandedGroups = {};

  /// 是否已执行过「首次自动展开第一个分组」，避免后续刷新覆盖用户手动收起。
  bool _firstGroupAutoExpanded = false;
  int _capabilityToken = 0;

  /// 工程路径 → 最近一次「线上 vs 本地」对比结果，用于卡片上的部署图标。
  final Map<String, VersionCheck> _remoteChecks = {};

  /// 正在进行的对比请求（路径 → 该次对比的 Future），避免同一工程重复发请求；
  /// 手动刷新（force）时用它来「等待已在途的比完」，让刷新转圈覆盖线上对比。
  final Map<String, Future<void>> _remoteInflight = <String, Future<void>>{};

  RemoteVersionService? _remoteVersionService;

  RemoteVersionService get _remoteVersions => _remoteVersionService ??=
      widget.remoteVersionService ?? RemoteVersionService();

  /// 工程路径 → 最近一次 GitHub 产物检查结果。
  final Map<String, RemoteArtifactCheck> _artifactChecks = {};

  /// 正在进行的检查（路径 → 结果 Future）；同一工程不并发重复查询。
  final Map<String, Future<RemoteArtifactCheck>> _artifactInflight = {};

  /// 构建中运行的后续轮询定时器，工程移出或页面销毁时取消。
  final Map<String, Timer> _artifactPollTimers = {};

  /// 推送 / 触发远程构建后的延迟补查定时器；与构建中轮询分开管理，互不取消。
  final Map<String, Timer> _artifactRecheckTimers = {};

  RemoteArtifactService? _remoteArtifactService;

  RemoteArtifactService get _remoteArtifacts => _remoteArtifactService ??=
      widget.remoteArtifactService ?? RemoteArtifactService();

  /// 检查结果的短缓存：能力状态频繁变化时避免反复打 GitHub API。
  static const Duration _artifactCacheTtl = Duration(seconds: 90);

  /// 构建中的运行多久后重新检查一次。
  static const Duration _artifactPollInterval = Duration(seconds: 20);

  /// 同时进行的 GitHub 产物查询上限。
  static const int _artifactConcurrency = 3;

  final _AsyncSemaphore _artifactGate = _AsyncSemaphore(_artifactConcurrency);

  /// 目录已不存在的工程路径；用于在卡片上标出失效工程。
  final Set<String> _missingPaths = <String>{};

  /// 已经提示过的失效目录，避免每次刷新都重复弹窗。
  final Set<String> _notifiedMissingPaths = <String>{};

  /// 失效工程提示框是否正在显示，防止多个弹窗叠加。
  bool _missingPromptOpen = false;

  /// 当前列表里还有提交待推送的工程。
  List<ProjectRecord> get _pushableRecords => _records
      .where((record) => _gitStatuses[record.path]?.canPush ?? false)
      .toList(growable: false);

  @override
  void initState() {
    super.initState();
    // 能力执行成功后服务会写回指纹基线，这里同步刷新列表里的工程记录。
    _capabilityService.addListener(_handleCapabilityChanged);
    _quickTools.addListener(_handleQuickToolsChanged);
    GitProviderCatalog.instance.addListener(_handleGitProvidersChanged);
    widget.account?.addListener(_handleAccountChanged);
    unawaited(GitProviderCatalog.instance.ensureLoaded());
    unawaited(_loadRecords());
  }

  void _handleGitProvidersChanged() {
    if (mounted) {
      setState(() {});
    }
  }

  /// 工程远程地址对应的 Git 服务商标识名称；无远程地址时返回 null。
  String? _gitProviderLabelFor(String remoteUrl) =>
      GitProviderCatalog.instance.resolve(remoteUrl)?.label;

  void _handleAccountChanged() {
    if (!mounted) {
      return;
    }
    unawaited(_loadCloudProjects());
  }

  void _handleCapabilityChanged() {
    if (!mounted) {
      return;
    }
    unawaited(_reloadRecordsQuietly());
  }

  Future<void> _reloadRecordsQuietly() async {
    final records = await widget.repository.load();
    if (!mounted) {
      return;
    }
    final current = _current;
    final freshCurrent = current == null
        ? null
        : records.where((record) => record.path == current.path).firstOrNull;
    var unchanged = records.length == _records.length;
    if (unchanged) {
      for (final record in records) {
        final old = _records
            .where((item) => item.path == record.path)
            .firstOrNull;
        if (old == null ||
            old.lastOpenedAt != record.lastOpenedAt ||
            old.group != record.group ||
            old.alias != record.alias ||
            !_sameCapabilityStates(
              old.capabilityStates,
              record.capabilityStates,
            )) {
          unchanged = false;
          break;
        }
      }
    }
    if (unchanged) {
      return;
    }
    setState(() {
      _records = records;
      if (freshCurrent != null) {
        _current = freshCurrent;
      }
    });
    unawaited(_refreshCapabilities());
  }

  static bool _sameCapabilityStates(
    Map<String, CapabilityState> a,
    Map<String, CapabilityState> b,
  ) {
    if (a.length != b.length) {
      return false;
    }
    for (final entry in a.entries) {
      final other = b[entry.key];
      if (other == null ||
          other.fingerprint != entry.value.fingerprint ||
          other.completedAt != entry.value.completedAt) {
        return false;
      }
    }
    return true;
  }

  void _handleQuickToolsChanged() {
    if (mounted) {
      setState(() {});
    }
  }

  Set<String> _runningCapabilities(ProjectRecord record) {
    final capabilities = _capabilities[record.path];
    if (capabilities == null || capabilities.isEmpty) {
      return const <String>{};
    }
    final running = <String>{};
    for (final capability in capabilities.items) {
      final toolId = ProjectCapabilityService.toolIdFor(
        record.path,
        capability.id,
      );
      if (_quickTools.runs.any(
        (run) => run.toolId == toolId && run.isRunning,
      )) {
        running.add(capability.id);
      }
    }
    return running;
  }

  /// 读取每个工程的能力清单并计算就绪状态。
  ///
  /// 判定要读清单、跑 git 指纹并扫产物目录，只在列表数据或能力状态变化时
  /// 触发，串行执行并通过 token 丢弃过期结果。清单读完后顺带刷新线上部署
  /// 徽标（有缓存时不会重复请求）。
  Future<void> _refreshCapabilities({
    bool refreshRemoteVersions = false,
  }) async {
    final token = ++_capabilityToken;
    final capabilitiesByPath = <String, ProjectCapabilities>{};
    final readinessByPath = <String, CapabilityReadiness>{};
    for (final record in List<ProjectRecord>.of(_records)) {
      final capabilities = await _capabilityService.loadCapabilities(
        record.path,
      );
      final readiness = await _capabilityService.readiness(
        record,
        capabilities,
      );
      if (!mounted || token != _capabilityToken) {
        return;
      }
      capabilitiesByPath[record.path] = capabilities;
      readinessByPath[record.path] = readiness;
    }
    if (!mounted || token != _capabilityToken) {
      return;
    }
    setState(() {
      _capabilities
        ..clear()
        ..addAll(capabilitiesByPath);
      _readiness
        ..clear()
        ..addAll(readinessByPath);
    });
    //  awaited 而非 unawaited：让调用方（如整刷新一轮）能感知线上对比真正结束。
    //  所有外部调用点均以 unawaited(_refreshCapabilities(...)) 触发，语义不变。
    await _refreshRemoteVersions(force: refreshRemoteVersions);
    await _refreshRemoteArtifacts(force: refreshRemoteVersions);
  }

  /// 后台对比「线上部署版本 vs 本地代码」，结果写到 [_remoteChecks] 供卡片展示。
  ///
  /// 只有声明了 `remoteVersion` 的工程才参与；已有结果时默认不重复请求，
  /// 手动刷新（[force]）才重新取数。对比本身只读，失败只会显示「未部署」或
  /// 「检查失败」徽标。
  Future<void> _refreshRemoteVersions({bool force = false}) async {
    final records = List<ProjectRecord>.of(_records);
    final knownPaths = {for (final record in records) record.path};
    final stale = <String>{
      for (final path in _remoteChecks.keys)
        if (!knownPaths.contains(path)) path,
    };
    final pending = <Future<void>>[];
    for (final record in records) {
      final source = _capabilities[record.path]?.remoteVersion;
      if (source == null || !source.enabled) {
        if (_remoteChecks.containsKey(record.path)) {
          stale.add(record.path);
        }
        continue;
      }
      final inflight = _remoteInflight[record.path];
      if (inflight != null) {
        // 该工程已在对比：force 刷新时等这次跑完，刷新转圈才会覆盖线上对比；
        // 非 force 直接跳过，避免重复请求。
        if (force) {
          pending.add(inflight);
        }
        continue;
      }
      if (!force && _remoteChecks.containsKey(record.path)) {
        continue;
      }
      final future = _runRemoteCheck(record, source);
      _remoteInflight[record.path] = future;
      pending.add(future);
    }

    if (stale.isNotEmpty && mounted) {
      setState(() {
        for (final path in stale) {
          _remoteChecks.remove(path);
          _remoteInflight.removeWhere((key, _) => key == path);
        }
      });
    }
    if (pending.isEmpty) {
      return;
    }
    await Future.wait(pending);
  }

  Future<void> _runRemoteCheck(
    ProjectRecord record,
    RemoteVersion source,
  ) async {
    try {
      final result = await _remoteVersions.check(record.path, source);
      if (!mounted) {
        return;
      }
      // 记录被移除或工程不再声明远端时，不要把过期结果写回列表。
      final stillTracked = _records.any((item) => item.path == record.path);
      final freshSource = _capabilities[record.path]?.remoteVersion;
      if (!stillTracked || freshSource == null || !freshSource.enabled) {
        return;
      }
      setState(() => _remoteChecks[record.path] = result);
    } finally {
      // 摘除在途标记；其返回的 Future 由调用方的 Future.wait 负责等待。
      _remoteInflight.removeWhere((key, _) => key == record.path);
    }
  }

  /// 后台检查「本地 HEAD 在 GitHub Actions 上有没有对应产物」。
  ///
  /// 只有声明了 `lifecycle.artifacts` 的工程参与；检查只读，不触发构建或下载。
  /// 结果有短 TTL 缓存，手动整刷新（[force]）强制重新取数。
  Future<void> _refreshRemoteArtifacts({bool force = false}) async {
    final records = List<ProjectRecord>.of(_records);
    final knownPaths = {for (final record in records) record.path};
    final stale = <String>{
      for (final path in _artifactChecks.keys)
        if (!knownPaths.contains(path)) path,
    };
    final pending = <Future<RemoteArtifactCheck>>[];
    for (final record in records) {
      final source = _capabilities[record.path]?.artifacts;
      if (source == null || !source.isValid) {
        if (_artifactChecks.containsKey(record.path)) {
          stale.add(record.path);
        }
        continue;
      }
      final inflight = _artifactInflight[record.path];
      if (inflight != null) {
        // 该工程已在检查：force 刷新时等这次跑完，非 force 直接跳过。
        if (force) {
          pending.add(inflight);
        }
        continue;
      }
      final existing = _artifactChecks[record.path];
      if (!force &&
          existing != null &&
          existing.sourceKey == source.cacheKey &&
          DateTime.now().difference(existing.checkedAt) < _artifactCacheTtl) {
        continue;
      }
      pending.add(_startRemoteArtifactCheck(record, source));
    }
    if (stale.isNotEmpty && mounted) {
      setState(() {
        for (final path in stale) {
          _artifactChecks.remove(path);
          _artifactInflight.removeWhere((key, _) => key == path);
          _artifactPollTimers.remove(path)?.cancel();
          _artifactRecheckTimers.remove(path)?.cancel();
        }
      });
    }
    if (pending.isEmpty) {
      return;
    }
    await Future.wait(pending);
  }

  /// 启动一次检查并登记在途 Future；同一工程不会并发重复查。
  Future<RemoteArtifactCheck> _startRemoteArtifactCheck(
    ProjectRecord record,
    ArtifactsLifecycle source,
  ) {
    final existing = _artifactInflight[record.path];
    if (existing != null) {
      return existing;
    }
    _artifactPollTimers.remove(record.path)?.cancel();
    _artifactRecheckTimers.remove(record.path)?.cancel();
    late final Future<RemoteArtifactCheck> future;
    future = _runRemoteArtifactCheck(record, source).whenComplete(() {
      if (identical(_artifactInflight[record.path], future)) {
        _artifactInflight.remove(record.path);
      }
    });
    _artifactInflight[record.path] = future;
    return future;
  }

  Future<RemoteArtifactCheck> _runRemoteArtifactCheck(
    ProjectRecord record,
    ArtifactsLifecycle source,
  ) async {
    RemoteArtifactCheck result;
    await _artifactGate.acquire();
    try {
      result = await _remoteArtifacts.check(record.path, source);
    } on Object catch (error, stackTrace) {
      AppLogger.instance.error(
        'Projects',
        '检查 GitHub 产物失败：${record.name}',
        error: error,
        stackTrace: stackTrace,
      );
      result = RemoteArtifactCheck.failure(
        error: '检查 GitHub 产物失败：$error',
        sourceKey: source.cacheKey,
      );
    } finally {
      _artifactGate.release();
    }
    if (!mounted) {
      return result;
    }
    // 记录被移除、或清单里的工作流 / 目标已变化时，不要把过期结果写回列表。
    final stillTracked = _records.any((item) => item.path == record.path);
    final freshSource = _capabilities[record.path]?.artifacts;
    if (!stillTracked ||
        freshSource == null ||
        freshSource.cacheKey != source.cacheKey) {
      return result;
    }
    setState(() => _artifactChecks[record.path] = result);
    _scheduleArtifactFollowUp(record, result);
    return result;
  }

  /// 运行还在进行时安排下一次轮询；跑完 / 失败即停止。
  void _scheduleArtifactFollowUp(
    ProjectRecord record,
    RemoteArtifactCheck check,
  ) {
    _artifactPollTimers.remove(record.path)?.cancel();
    if (!mounted || !check.succeeded || !check.isBuilding) {
      return;
    }
    _artifactPollTimers[record.path] = Timer(_artifactPollInterval, () {
      _artifactPollTimers.remove(record.path);
      if (!mounted) {
        return;
      }
      if (!_records.any((item) => item.path == record.path)) {
        return;
      }
      final source = _capabilities[record.path]?.artifacts;
      if (source == null || !source.isValid) {
        return;
      }
      unawaited(_startRemoteArtifactCheck(record, source));
    });
  }

  /// 强制重查指定工程；已有检查在途时先等它结束，不并发重复请求。
  Future<RemoteArtifactCheck?> _refreshRemoteArtifact(
    ProjectRecord record, {
    ArtifactsLifecycle? source,
  }) async {
    final declared = source ?? _capabilities[record.path]?.artifacts;
    if (declared == null || !declared.isValid) {
      return null;
    }
    final inflight = _artifactInflight[record.path];
    if (inflight != null) {
      return inflight;
    }
    return _startRemoteArtifactCheck(record, declared);
  }

  bool _localHeadUnpushed(GitStatus? status) {
    if (status == null) {
      return false;
    }
    return status.upstream == null || status.ahead > 0;
  }

  /// 打开 GitHub 产物详情；还没有结果或已超过缓存时间时先补查一次。
  Future<void> _showRemoteArtifactDialog(ProjectRecord record) async {
    final source = _capabilities[record.path]?.artifacts;
    if (source == null || !source.isValid) {
      _showMessage('该工程未声明 GitHub 产物。');
      return;
    }
    final cached = _artifactChecks[record.path];
    final stale =
        cached == null ||
        cached.sourceKey != source.cacheKey ||
        DateTime.now().difference(cached.checkedAt) >= _artifactCacheTtl;
    if (stale) {
      await _startRemoteArtifactCheck(record, source);
      if (!mounted) {
        return;
      }
    }
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => RemoteArtifactDialog(
        projectName: record.displayName,
        health: _healthFor(record).artifacts,
        onRefresh: () async {
          final result = await _refreshRemoteArtifact(record);
          if (!mounted) {
            return RemoteArtifactHealth.fromCheck(result, configured: true);
          }
          return _healthFor(record).artifacts;
        },
      ),
    );
  }

  /// 推送后 GitHub 可能稍后才创建运行：延迟重查一两次；若已进入构建中，
  /// 检查层会自动继续轮询直到结束。定时器由 [_artifactRecheckTimers] 管理，
  /// 工程移除或页面销毁时取消。
  void _scheduleRemoteArtifactRecheck(ProjectRecord record, {int attempt = 0}) {
    const delays = [Duration(seconds: 12), Duration(seconds: 40)];
    if (!mounted || attempt >= delays.length) {
      return;
    }
    final source = _capabilities[record.path]?.artifacts;
    if (source == null || !source.isValid) {
      return;
    }
    _artifactRecheckTimers.remove(record.path)?.cancel();
    _artifactRecheckTimers[record.path] = Timer(delays[attempt], () {
      _artifactRecheckTimers.remove(record.path);
      unawaited(_retryRemoteArtifactRecheck(record, attempt));
    });
  }

  Future<void> _retryRemoteArtifactRecheck(
    ProjectRecord record,
    int attempt,
  ) async {
    if (!mounted) {
      return;
    }
    if (!_records.any((item) => item.path == record.path)) {
      return;
    }
    final source = _capabilities[record.path]?.artifacts;
    if (source == null || !source.isValid) {
      return;
    }
    final result = await _refreshRemoteArtifact(record);
    if (result != null && result.succeeded && result.run == null) {
      _scheduleRemoteArtifactRecheck(record, attempt: attempt + 1);
    }
  }

  /// 推送 / 触发远程构建后清掉旧的检查缓存；不直接 setState，由调用方处理。
  void _invalidateRemoteArtifactState(String path) {
    _artifactPollTimers.remove(path)?.cancel();
    _artifactRecheckTimers.remove(path)?.cancel();
    _artifactChecks.remove(path);
  }

  /// 直接打开能力的产物文件，不走构建缓存门禁。
  Future<void> _openArtifact(
    ProjectRecord record,
    ProjectCapability capability,
  ) async {
    final capabilities =
        _capabilities[record.path] ?? ProjectCapabilities.empty;
    String? path;
    try {
      path = await _capabilityService.resolveArtifact(
        record,
        capabilities,
        capability,
      );
    } on Object catch (error, stackTrace) {
      AppLogger.instance.error(
        'Projects',
        '解析「${capability.title}」产物失败',
        error: error,
        stackTrace: stackTrace,
      );
    }
    if (!mounted) {
      return;
    }
    if (path == null || path.isEmpty) {
      context.showAppError('未找到「${capability.title}」的产物，请先构建');
      return;
    }
    try {
      await _shell.openPath(path);
    } on ShellException catch (error) {
      AppLogger.instance.error(
        'Projects',
        '打开「${capability.title}」产物失败',
        error: error,
      );
      if (mounted) {
        context.showAppError(error.message);
      }
    }
  }

  /// 停止正在运行的能力（目前只有「本地调试」这类常驻能力会用到）。
  ///
  /// 进程实例在 [QuickToolsService.runs] 里按 toolId 关联；找不到就说明已经
  /// 结束（或被应用重启丢掉了句柄），这里只提示，不假装停止成功。
  Future<void> _stopCapability(
    ProjectRecord record,
    ProjectCapability capability,
  ) async {
    final toolId = ProjectCapabilityService.toolIdFor(
      record.path,
      capability.id,
    );
    ScriptRun? running;
    for (final run in _quickTools.runs) {
      if (run.toolId == toolId && run.isRunning) {
        running = run;
        break;
      }
    }
    if (running == null) {
      if (mounted) {
        context.showAppMessage('${record.name} · ${capability.title}当前没有在运行');
      }
      return;
    }
    await _capabilityService.cancel(running);
    if (!mounted) {
      return;
    }
    context.showAppMessage('${record.name} · ${capability.title}已停止');
  }

  Future<void> _invokeCapability(
    ProjectRecord record,
    ProjectCapability capability, {
    bool force = false,
  }) async {
    final capabilities =
        _capabilities[record.path] ?? ProjectCapabilities.empty;
    if (capability.isRemoteBuild && capability.github != null && !force) {
      final config = capability.github!;
      final confirmed = await showAppConfirm(
        context,
        title: '触发远程构建',
        message:
            '将向仓库「${config.repo.isEmpty ? 'origin' : config.repo}」'
            '触发工作流 ${config.workflow}，构建在 GitHub Actions 上运行，'
            '完成后自动下载产物回本地。',
        actionLabel: '触发构建',
      );
      if (!confirmed || !mounted) {
        return;
      }
    }
    try {
      await _capabilityService.execute(
        record,
        capabilities,
        capability,
        force: force,
      );
      if (!mounted) {
        return;
      }
      context.showAppMessage(
        force
            ? '${record.name} · ${capability.title}已强制开始，可在「任务」查看进度'
            : '${record.name} · ${capability.title}已开始',
      );
      if (capability.isRemoteBuild) {
        setState(() => _invalidateRemoteArtifactState(record.path));
        _scheduleRemoteArtifactRecheck(record);
      }
    } on CapabilitySkipped catch (skipped) {
      if (!mounted) {
        return;
      }
      final proceed = await showAppConfirm(
        context,
        title: skipped.remote ? '构建依据未变化' : '源码未变化',
        message: skipped.remote
            ? '「${capability.title}」的提交与工作流输入未变化，仍要重新触发远程构建吗？'
            : '「${capability.title}」的源码指纹与上次成功构建一致，通常无需重复构建。仍要强制构建吗？',
        actionLabel: '强制构建',
      );
      if (proceed) {
        await _invokeCapability(record, capability, force: true);
      }
    } on Object catch (error, stackTrace) {
      AppLogger.instance.error(
        'Projects',
        '执行「${capability.title}」失败',
        error: error,
        stackTrace: stackTrace,
      );
      if (!mounted) {
        return;
      }
      context.showAppError('「${capability.title}」执行失败：$error');
    }
  }

  @override
  void dispose() {
    _capabilityService.removeListener(_handleCapabilityChanged);
    _quickTools.removeListener(_handleQuickToolsChanged);
    GitProviderCatalog.instance.removeListener(_handleGitProvidersChanged);
    widget.account?.removeListener(_handleAccountChanged);
    // 只释放本页创建的服务；分身端注入的实例归组合根所有，随进程退出。
    if (widget.capabilityService == null) {
      _capabilityService.dispose();
    }
    _extensionSync.close();
    _memorySync.close();
    for (final timer in _artifactPollTimers.values) {
      timer.cancel();
    }
    _artifactPollTimers.clear();
    for (final timer in _artifactRecheckTimers.values) {
      timer.cancel();
    }
    _artifactRecheckTimers.clear();
    super.dispose();
  }

  @override
  void didUpdateWidget(ProjectsPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(widget.account, oldWidget.account)) {
      oldWidget.account?.removeListener(_handleAccountChanged);
      widget.account?.addListener(_handleAccountChanged);
    }
    // 切回工程 Tab 时刷新一次，避免看到过期的 Git 状态。
    if (widget.isActive && !oldWidget.isActive && _current == null) {
      unawaited(_refreshGitStatuses(force: true));
      unawaited(_refreshCapabilities());
      unawaited(_checkMissingProjects());
      unawaited(_loadCloudProjects());
    }
  }

  Future<void> _loadRecords() async {
    final records = await widget.repository.load();
    final order = await _groupsStore.load();
    // 先用上次同步的账号分组顺序决定首帧，避免本地顺序渲染完又被
    // 云端顺序整体替换，导致列表先闪一下、第一个分组跳到下面。
    final cachedInventory = _signedIn
        ? await _extensionSync.cachedInventory()
        : null;
    if (!mounted) {
      return;
    }
    final cachedCloudOrder = cachedInventory == null
        ? const <String>[]
        : _cloudGroupOrderOf(cachedInventory);
    setState(() {
      _records = records;
      _groupOrder = order;
      if (cachedCloudOrder.isNotEmpty) {
        _cloudGroupOrder = cachedCloudOrder;
      }
      _loading = false;
    });
    _expandFirstGroupIfNeeded();
    unawaited(_refreshGitStatuses());
    unawaited(_refreshCapabilities());
    unawaited(_checkMissingProjects());
    unawaited(_loadCloudProjects());
  }

  /// 把账号清单里的分组按服务端 sort 展开成有序名字列表。
  List<String> _cloudGroupOrderOf(CloudInventory inventory) => <String>[
    for (final group in List<CloudProjectGroup>.of(
      inventory.projectGroups,
    )..sort((a, b) => a.sort.compareTo(b.sort)))
      group.name,
  ];

  /// 默认展开第一个分组，其余保持收起；只在首次加载执行一次。
  ///
  /// 按实际渲染的合并分组计算，确保自动展开的就是用户看到的第一组。
  void _expandFirstGroupIfNeeded() {
    if (_firstGroupAutoExpanded) {
      return;
    }
    final groups = _mergedGroups();
    if (groups.isEmpty) {
      return;
    }
    _firstGroupAutoExpanded = true;
    setState(() => _expandedGroups.add(_groupKey(groups.first.name)));
  }

  /// 拉账号级工程目录，并把云端的分组 / 别名回流到本机绑定。
  ///
  /// 身份只认规范化远程地址：没有 remote 的工程无法跨设备识别，只在本机出现。
  /// 未登录时不保留任何账号清单（界面也不展示工程）。
  Future<void> _loadCloudProjects() async {
    if (!_signedIn) {
      if (mounted &&
          (_cloudProjects.isNotEmpty || _cloudGroupOrder.isNotEmpty)) {
        setState(() {
          _cloudProjects = const <CloudProject>[];
          _cloudGroupOrder = const <String>[];
        });
      }
      return;
    }
    final inventory = await _extensionSync.refresh();
    if (!mounted) {
      return;
    }
    // 即使账号清单不可用（离线 / 旧服务端），也先解析本机工程的远程地址，
    // 保证工程列表上的 Git 服务商标识仍能按本机 remote 展示。
    final remoteByPath = <String, String>{};
    for (final record in List<ProjectRecord>.of(_records)) {
      remoteByPath[record.path] = await _extensionSync.remoteFor(record);
    }
    if (!mounted) {
      return;
    }
    if (inventory == null) {
      setState(() {
        _remoteByPath
          ..clear()
          ..addAll(remoteByPath);
        _cloudProjects = const <CloudProject>[];
        _cloudGroupOrder = const <String>[];
      });
      return;
    }
    final cloudByRemote = <String, CloudProject>{};
    for (final project in inventory.projects) {
      final remote = normalizeGitRemoteUrl(project.remoteUrl);
      if (remote.isNotEmpty) {
        cloudByRemote[remote] = project;
      }
    }
    var records = _records;
    var recordsChanged = false;
    for (final record in List<ProjectRecord>.of(_records)) {
      final cloud = cloudByRemote[remoteByPath[record.path] ?? ''];
      if (cloud == null) {
        // 本机有、账号里还没有：补一条，避免只在本机可见。
        if ((remoteByPath[record.path] ?? '').isNotEmpty) {
          unawaited(_extensionSync.syncRecord(record));
        }
        continue;
      }
      final cloudAlias = cloud.alias.trim();
      final cloudGroup = cloud.group.trim();
      if (cloudAlias.isNotEmpty && cloudAlias != record.alias.trim()) {
        records = await widget.repository.setAlias(record.path, cloudAlias);
        recordsChanged = true;
      }
      if (cloudGroup.isNotEmpty && cloudGroup != record.group.trim()) {
        records = await widget.repository.assignGroup(record.path, cloudGroup);
        recordsChanged = true;
      }
      // 云端还是空分组 / 空别名：说明本机改过但没写上去，补一次上报。
      if (cloudGroup.isEmpty && record.group.trim().isNotEmpty) {
        unawaited(_extensionSync.syncRecord(record));
      }
    }
    if (!mounted) {
      return;
    }
    final groupOrder = _cloudGroupOrderOf(inventory);
    // 把账号顺序与本机已有分组顺序合并后落盘，下次启动首帧就能直接
    // 对齐账号顺序；本机刚建、尚未上云的分组按本机相对顺序排在后面，
    // 不会被塞进按名称排序的「额外分组」里跳位。
    final mergedOrder = normalizeGroupOrder([...groupOrder, ..._groupOrder]);
    if (mergedOrder.isNotEmpty) {
      await _groupsStore.save(mergedOrder);
    }
    if (!mounted) {
      return;
    }
    setState(() {
      _remoteByPath
        ..clear()
        ..addAll(remoteByPath);
      _cloudProjects = inventory.projects;
      _cloudGroupOrder = groupOrder;
      _groupOrder = mergedOrder;
      if (recordsChanged) {
        _records = records;
      }
    });
    _expandFirstGroupIfNeeded();
  }

  /// 工程默认下载根目录：设置里配置的目录，否则用默认工作目录。
  Future<Directory> _workspaceRoot() async {
    final configured = await AppConfig.instance.readWorkspaceDirectory();
    if (configured == null || configured.trim().isEmpty) {
      return AppConfig.instance.defaultWorkspaceDirectory;
    }
    return Directory(configured);
  }

  /// 一键下载账号工程到默认工作目录；目录已存在时改为关联已有目录。
  Future<void> _downloadCloudProject(CloudProject project) async {
    if (_downloading.contains(project.id)) {
      return;
    }
    if (_gitAvailable == false) {
      _showMessage('未检测到 Git，无法下载工程。');
      return;
    }
    if (!project.cloneable || project.remoteUrl.trim().isEmpty) {
      _showMessage('这个工程没有远程地址，请在已下载它的设备上先配置 Git 远程地址。');
      return;
    }
    final root = await _workspaceRoot();
    final target = p.join(root.path, _safeFolderName(project.displayName));
    if (await Directory(target).exists()) {
      _showMessage('默认目录里已经有「${p.basename(target)}」，将按已有目录关联。');
      await _bindCloudProject(project, initialPath: target);
      return;
    }
    setState(() => _downloading.add(project.id));
    try {
      await root.create(recursive: true);
      final result = await Process.run('git', <String>[
        'clone',
        project.remoteUrl,
        target,
      ], runInShell: true);
      if (result.exitCode != 0) {
        final message = '${result.stderr}'.trim();
        _showMessage(message.isEmpty ? '下载失败' : '下载失败：$message');
        return;
      }
      await _bindRecord(project, target);
      if (mounted) {
        _showMessage('已下载「${project.displayName}」到 ${root.path}');
      }
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Projects',
        '下载账号工程失败：${project.remoteUrl}',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        _showMessage('下载失败：$error');
      }
    } finally {
      if (mounted) {
        setState(() => _downloading.remove(project.id));
      }
    }
  }

  /// 把账号工程关联到一个已经存在的本地目录。
  Future<void> _bindCloudProject(
    CloudProject project, {
    String? initialPath,
  }) async {
    if (!project.cloneable || project.remoteUrl.trim().isEmpty) {
      _showMessage('这个工程没有远程地址，无法在其它设备关联。');
      return;
    }
    var path = initialPath;
    if (path == null) {
      path = await FilePicker.platform.getDirectoryPath(
        dialogTitle: '选择「${project.displayName}」所在的本地目录',
      );
      if (!mounted || path == null) {
        return;
      }
    }
    if (!await Directory(path).exists()) {
      _showMessage('目录不存在：$path');
      return;
    }
    final normalized = p.normalize(p.absolute(path));
    final other = _records
        .where((record) => p.equals(record.path, normalized))
        .firstOrNull;
    if (other != null) {
      _showMessage('这个目录已经关联了「${other.displayName}」。');
      return;
    }
    final actual = normalizeGitRemoteUrl(
      (await _gitStatus.readRemoteUrl(normalized)) ?? '',
    );
    final expected = normalizeGitRemoteUrl(project.remoteUrl);
    if (!mounted) {
      return;
    }
    if (actual.isNotEmpty && expected.isNotEmpty && actual != expected) {
      final confirmed = await showAppConfirm(
        context,
        title: '远程地址不一致',
        message:
            '目录的 Git 远程地址是「$actual」，账号里记录的是「$expected」。'
            '强行关联后，打开、推送等操作都会作用于这个目录。',
        actionLabel: '仍然关联',
      );
      if (!mounted || !confirmed) {
        return;
      }
    }
    await _bindRecord(project, normalized);
    if (mounted) {
      _showMessage('已关联「${project.displayName}」');
    }
  }

  /// 写入本机绑定并刷新界面；分组 / 别名沿用账号清单。
  Future<void> _bindRecord(CloudProject project, String path) async {
    final records = await widget.repository.bind(
      path: path,
      name: project.name,
      group: project.group,
      alias: project.alias,
    );
    if (!mounted) {
      return;
    }
    setState(() {
      _records = records;
      _remoteByPath[p.normalize(p.absolute(path))] = normalizeGitRemoteUrl(
        project.remoteUrl,
      );
    });
    widget.onChanged?.call();
    unawaited(_refreshGitStatuses());
    unawaited(_refreshCapabilities());
    unawaited(_loadCloudProjects());
  }

  Future<void> _setCloudAlias(CloudProject project) async {
    final alias = await showProjectAliasDialog(
      context,
      projectName: project.name,
      initialAlias: project.alias,
    );
    if (!mounted || alias == null || alias.trim() == project.alias.trim()) {
      return;
    }
    final ok = await _extensionSync.updateProject(project, alias: alias);
    if (!mounted) {
      return;
    }
    if (!ok) {
      _showMessage('别名已在本机生效，但同步到账号失败；稍后会自动重试。');
    }
    await _loadCloudProjects();
  }

  /// [targetGroup] 给出时跳过选择对话框，直接移动到该分组（空串表示未分组）。
  Future<void> _moveCloudToGroup(
    CloudProject project, {
    String? targetGroup,
  }) async {
    final target =
        targetGroup ??
        (await showMoveToGroupDialog(
          context,
          projectName: project.displayName,
          groups: _knownGroups(),
          currentGroup: project.group,
        ));
    if (!mounted || target == null) {
      return;
    }
    final group = target.trim();
    if (group == project.group.trim()) {
      return;
    }
    if (group.isNotEmpty) {
      await _extensionSync.createGroup(group);
    }
    await _extensionSync.updateProject(project, group: group);
    await _loadCloudProjects();
  }

  Future<void> _removeCloudProject(CloudProject project) async {
    final confirmed = await showAppConfirm(
      context,
      title: '从账号移除这个工程？',
      message:
          '「${project.displayName}」会从账号清单里删除，其它设备下次刷新后也看不到它；'
          '已经下载的本地目录不会被删除。',
      actionLabel: '从账号移除',
      destructive: true,
    );
    if (!mounted || !confirmed) {
      return;
    }
    final ok = await _extensionSync.removeProject(project);
    if (!mounted) {
      return;
    }
    if (!ok) {
      _showMessage('移除失败，请检查网络或账号状态。');
      return;
    }
    await _loadCloudProjects();
    if (mounted) {
      _showMessage('已从账号移除「${project.displayName}」');
    }
  }

  /// 用工程显示名生成一个安全的目录名（Windows 不允许的字符全部替换）。
  String _safeFolderName(String raw) {
    final cleaned = raw
        .replaceAll(RegExp(r'[<>:"/\\|?*]'), '_')
        .replaceAll(RegExp(r'[. ]+$'), '')
        .trim();
    return cleaned.isEmpty ? 'project' : cleaned;
  }

  Future<void> _refreshGitStatuses({bool force = false}) async {
    final token = ++_gitToken;
    setState(() => _refreshingGit = true);
    try {
      final available = await _gitStatus.isAvailable();
      if (!mounted || token != _gitToken) {
        return;
      }
      setState(() => _gitAvailable = available);
      if (!available) {
        return;
      }

      final records = List<ProjectRecord>.of(_records);
      for (final record in records) {
        final status = await _gitStatus.read(record.path, force: force);
        if (!mounted || token != _gitToken) {
          return;
        }
        setState(() => _gitStatuses[record.path] = status);
      }
    } finally {
      if (mounted && token == _gitToken) {
        setState(() => _refreshingGit = false);
      }
    }
  }

  void _refreshNow() {
    if (_refreshingAll) {
      return;
    }
    unawaited(_runFullRefresh());
  }

  /// 一次完整刷新：Git 状态 + 能力/构建 + 线上版本对比全部结束后才复位按钮转圈。
  /// 缺目录检查保持后台进行，不占用刷新按钮的进度。
  Future<void> _runFullRefresh() async {
    setState(() => _refreshingAll = true);
    try {
      await Future.wait([
        _refreshGitStatuses(force: true),
        _refreshCapabilities(refreshRemoteVersions: true),
      ]);
      // 服务商目录在后台刷新，不拖住刷新按钮的转圈（网络不可用时有超时）。
      unawaited(GitProviderCatalog.instance.refresh());
    } finally {
      if (mounted) {
        setState(() => _refreshingAll = false);
      }
    }
    unawaited(_checkMissingProjects());
  }

  void _recheckGit() {
    _gitStatus.resetAvailability();
    setState(() {
      _gitAvailable = null;
      _gitStatuses.clear();
    });
    unawaited(_refreshGitStatuses(force: true));
  }

  /// [group] 非空时表示从某个分组的入口打开工程：选中的目录会直接归入该分组，
  /// 传 null 时保留顶部「打开工程」的旧行为（不改动已有分组）。
  Future<void> _pickProject({String? group}) async {
    if (_picking) {
      return;
    }
    setState(() => _picking = true);

    String? path;
    try {
      path = await FilePicker.platform.getDirectoryPath(dialogTitle: '选择工程目录');
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Projects',
        '打开目录选择器失败',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        context.showAppError('打开目录选择器失败：$error');
      }
    }

    if (!mounted) {
      return;
    }
    setState(() => _picking = false);
    if (path == null) {
      return;
    }
    await _enterProject(path, group: group);
  }

  Future<void> _openRecord(ProjectRecord record) async {
    if (!await Directory(record.path).exists()) {
      // 目录没了就把记录悄悄删掉是最省事也最容易误伤的做法，
      // 这里改成提示用户，由用户决定是清理记录还是先找回目录。
      await _handleMissingProject(record);
      return;
    }
    await _enterProject(record.path);
  }

  /// 打开 / 登记一个工程。
  ///
  /// [group] 传 null 时保留工程原有分组；传空串表示归入「未分组」，传具体
  /// 分组名时把工程直接加进该分组（包括刚从目录选择器打开的新工程）。
  Future<void> _enterProject(String path, {String? group}) async {
    if (!await Directory(path).exists()) {
      if (!mounted) {
        return;
      }
      _showMessage('目录不存在或已被移动：$path');
      return;
    }

    try {
      var records = await widget.repository.touch(path);
      if (!mounted) {
        return;
      }
      var current = records.isNotEmpty
          ? records.first
          : ProjectRecord(
              path: p.normalize(p.absolute(path)),
              name: p.basename(path),
              lastOpenedAt: DateTime.now(),
            );
      final targetGroup = group?.trim();
      if (targetGroup != null && current.group.trim() != targetGroup) {
        records = await widget.repository.assignGroup(
          current.path,
          targetGroup,
        );
        if (!mounted) {
          return;
        }
        final moved = records
            .where((item) => item.path == current.path)
            .firstOrNull;
        if (moved != null) {
          current = moved;
        }
        // 新分组先落进本机顺序表，避免出现「工程进组了但组名没显示」。
        if (targetGroup.isNotEmpty && !_groupOrder.contains(targetGroup)) {
          await _saveGroupOrder([..._groupOrder, targetGroup]);
        }
      }
      setState(() {
        _records = records;
        _current = current;
      });
      // 打开即入库：账号里还没有这个工程时补一条，别的设备才能看到。
      if (_signedIn) {
        if (targetGroup != null && targetGroup.isNotEmpty) {
          unawaited(_extensionSync.createGroup(targetGroup));
          if (!_cloudGroupOrder.contains(targetGroup)) {
            setState(
              () => _cloudGroupOrder = [..._cloudGroupOrder, targetGroup],
            );
          }
        }
        unawaited(_extensionSync.syncRecord(current, group: targetGroup));
      }
      widget.onChanged?.call();
      unawaited(_refreshCapabilities());
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Projects',
        '打开工程失败：$path',
        error: error,
        stackTrace: stackTrace,
      );
      if (!mounted) {
        return;
      }
      context.showAppError('打开工程失败：$error');
    }
  }

  /// 从本机移除一个工程的绑定：只删本机记录，不动磁盘文件，也不删账号条目。
  ///
  /// 账号里的工程仍会以「未下载」状态出现，其它设备不受影响；要彻底删除
  /// 账号条目，用未下载卡片上的「从账号移除」。
  Future<void> _removeRecord(ProjectRecord record) async {
    final confirmed = await showAppConfirm(
      context,
      title: '从本机移除这个工程？',
      message:
          '只会解除「${record.displayName}」与本机目录的绑定，磁盘上的文件不会被删除。'
          '账号里的工程会保留，之后可以重新下载或关联目录。',
      actionLabel: '移除',
      destructive: true,
    );
    if (!confirmed || !mounted) {
      return;
    }
    await _removeRecords([record]);
    if (mounted) {
      _showMessage('已解除「${record.displayName}」的本地关联');
    }
  }

  /// 移除若干条本机工程绑定，并清掉它们留在界面上的缓存状态。
  Future<void> _removeRecords(List<ProjectRecord> records) async {
    if (records.isEmpty) {
      return;
    }
    var remaining = _records;
    for (final record in records) {
      remaining = await widget.repository.remove(record.path);
    }
    if (!mounted) {
      return;
    }
    setState(() {
      _records = remaining;
      for (final record in records) {
        _remoteByPath.remove(record.path);
        _gitStatuses.remove(record.path);
        _capabilities.remove(record.path);
        _readiness.remove(record.path);
        _missingPaths.remove(record.path);
        _notifiedMissingPaths.remove(record.path);
        _remoteChecks.remove(record.path);
        _remoteInflight.removeWhere((key, _) => key == record.path);
        _artifactChecks.remove(record.path);
        _artifactInflight.removeWhere((key, _) => key == record.path);
        _artifactPollTimers.remove(record.path)?.cancel();
        _artifactRecheckTimers.remove(record.path)?.cancel();
      }
    });
    widget.onChanged?.call();
  }

  /// 检查工程目录是否还在磁盘上，并提示用户清理失效的记录。
  ///
  /// 目录可能被用户在资源管理器里删除或改名，应用收不到任何通知，
  /// 只能在加载、刷新时主动检查。
  Future<void> _checkMissingProjects() async {
    final records = List<ProjectRecord>.of(_records);
    if (records.isEmpty) {
      if (mounted && _missingPaths.isNotEmpty) {
        setState(() => _missingPaths.clear());
      }
      return;
    }
    final missing = await _presence.findMissing(records);
    if (!mounted) {
      return;
    }
    final missingPaths = {for (final record in missing) record.path};
    // 目录恢复后重新允许提示，目录再次消失时会再问一次。
    final restored = _notifiedMissingPaths.difference(missingPaths);
    final fresh = missingPaths.difference(_notifiedMissingPaths);
    setState(() {
      _missingPaths
        ..clear()
        ..addAll(missingPaths);
      _notifiedMissingPaths
        ..removeAll(restored)
        ..addAll(fresh);
    });
    if (fresh.isEmpty) {
      return;
    }
    await _promptMissingProjects(
      missing.where((record) => fresh.contains(record.path)).toList(),
    );
  }

  /// 弹出清理确认框；用户确认后移除这些失效记录。
  Future<void> _promptMissingProjects(List<ProjectRecord> missing) async {
    if (missing.isEmpty || _missingPromptOpen || !mounted) {
      return;
    }
    _missingPromptOpen = true;
    final shouldClean = await showMissingProjectsDialog(
      context,
      projects: missing,
    );
    _missingPromptOpen = false;
    if (!mounted || !shouldClean) {
      return;
    }
    await _removeRecords(missing);
    _showMessage('已移除 ${missing.length} 条失效的工程记录。');
  }

  /// 工程目录已不存在时的统一处理：提示用户清理，而不是悄悄丢掉记录。
  Future<void> _handleMissingProject(ProjectRecord record) async {
    await _promptMissingProjects([record]);
  }

  /// 当前生效的分组顺序：登录后以账号级顺序为准，本机顺序作为离线缓存。
  List<String> get _effectiveGroupOrder {
    if (!_signedIn || _cloudGroupOrder.isEmpty) {
      return _groupOrder;
    }
    // 账号顺序优先；本机独有分组按本机顺序补在后面，而不是落到按名称
    // 排序的额外分组里改变位置。
    final merged = <String>[..._cloudGroupOrder];
    for (final name in _groupOrder) {
      if (!merged.contains(name)) {
        merged.add(name);
      }
    }
    return merged;
  }

  List<String> _knownGroups() {
    final names = <String>[..._effectiveGroupOrder];
    final referenced = <String>[
      ...referencedGroupNames(_records),
      for (final project in _cloudOnlyProjects) project.group.trim(),
    ];
    for (final name in referenced) {
      if (name.isNotEmpty && !names.contains(name)) {
        names.add(name);
      }
    }
    return names;
  }

  Future<void> _saveGroupOrder(List<String> order) async {
    final normalized = normalizeGroupOrder(order);
    await _groupsStore.save(normalized);
    if (mounted) {
      setState(() => _groupOrder = normalized);
    }
  }

  /// 分组改名 / 删除后把组内成员的账号配置写回；失败只写日志，不阻塞界面。
  void _syncGroupMembers(List<ProjectRecord> records, {required String to}) {
    for (final record in records) {
      unawaited(_extensionSync.syncRecord(record, group: to));
    }
  }

  /// [targetGroup] 给出时跳过选择对话框，直接移动到该分组（空串表示未分组）。
  Future<void> _moveToGroup(ProjectRecord record, {String? targetGroup}) async {
    final target =
        targetGroup ??
        (await showMoveToGroupDialog(
          context,
          projectName: record.name,
          groups: _knownGroups(),
          currentGroup: record.group,
        ));
    if (!mounted || target == null) {
      return;
    }
    final group = target.trim();
    if (group == record.group) {
      return;
    }
    final records = await widget.repository.assignGroup(record.path, group);
    if (!mounted) {
      return;
    }
    setState(() {
      _records = records;
      if (_current?.path == record.path) {
        _current = records
            .where((item) => item.path == record.path)
            .firstOrNull;
      }
    });
    if (group.isNotEmpty && !_groupOrder.contains(group)) {
      await _saveGroupOrder([..._groupOrder, group]);
    }
    if (group.isNotEmpty) {
      unawaited(_extensionSync.createGroup(group));
      if (mounted && !_cloudGroupOrder.contains(group)) {
        setState(() => _cloudGroupOrder = [..._cloudGroupOrder, group]);
      }
    }
    final updated = records
        .where((item) => item.path == record.path)
        .firstOrNull;
    if (updated != null) {
      unawaited(_extensionSync.syncRecord(updated, group: group));
    }
    widget.onChanged?.call();
  }

  /// 设置工程别名；别名只影响本机展示，不改磁盘上的目录。
  Future<void> _setAlias(ProjectRecord record) async {
    final alias = await showProjectAliasDialog(
      context,
      projectName: record.name,
      initialAlias: record.alias,
    );
    if (!mounted || alias == null) {
      return;
    }
    if (alias == record.alias.trim()) {
      return;
    }
    final records = await widget.repository.setAlias(record.path, alias);
    if (!mounted) {
      return;
    }
    setState(() {
      _records = records;
      if (_current?.path == record.path) {
        _current = records
            .where((item) => item.path == record.path)
            .firstOrNull;
      }
    });
    final updated = records
        .where((item) => item.path == record.path)
        .firstOrNull;
    if (updated != null) {
      unawaited(_extensionSync.syncRecord(updated));
    }
    widget.onChanged?.call();
  }

  Future<void> _createGroup() async {
    final name = await showGroupNameDialog(context, title: '新建分组');
    if (!mounted || name == null) {
      return;
    }
    final group = name.trim();
    if (_groupOrder.contains(group) || _knownGroups().contains(group)) {
      _showMessage('分组「$group」已存在。');
      return;
    }
    await _saveGroupOrder([..._groupOrder, group]);
    if (mounted) {
      setState(() => _cloudGroupOrder = [..._cloudGroupOrder, group]);
    }
    unawaited(_extensionSync.createGroup(group));
  }

  Future<void> _renameGroup(String name) async {
    final next = await showGroupNameDialog(
      context,
      title: '重命名分组',
      initial: name,
    );
    if (!mounted || next == null) {
      return;
    }
    final target = next.trim();
    if (target == name) {
      return;
    }
    if (_knownGroups().contains(target)) {
      _showMessage('分组「$target」已存在。');
      return;
    }
    final before = _records
        .where((item) => item.group.trim() == name.trim())
        .toList(growable: false);
    final records = await widget.repository.renameGroup(name, target);
    final order = [
      for (final item in _groupOrder)
        if (item == name) target else item,
    ];
    if (!mounted) {
      return;
    }
    setState(() {
      _records = records;
      // 展开状态按分组名记住，重命名后要让新名字接着原来的展开态。
      if (_expandedGroups.remove(_groupKey(name))) {
        _expandedGroups.add(_groupKey(target));
      }
    });
    await _saveGroupOrder(order);
    _syncGroupMembers(before, to: target);
    unawaited(_extensionSync.renameGroup(name, target));
    if (mounted) {
      setState(() {
        _cloudGroupOrder = [
          for (final item in _cloudGroupOrder)
            if (item == name) target else item,
        ];
      });
    }
    unawaited(_loadCloudProjects());
    widget.onChanged?.call();
  }

  Future<void> _deleteGroup(String name, int count) async {
    if (name.trim().isEmpty) {
      return;
    }
    final confirmed = await showDeleteGroupConfirm(
      context,
      group: name,
      count: count,
    );
    if (!mounted || !confirmed) {
      return;
    }
    final before = _records
        .where((item) => item.group.trim() == name.trim())
        .toList(growable: false);
    final records = await widget.repository.clearGroup(name);
    final order = _groupOrder.where((item) => item != name).toList();
    if (!mounted) {
      return;
    }
    setState(() {
      _records = records;
      _expandedGroups.remove(_groupKey(name));
    });
    await _saveGroupOrder(order);
    _syncGroupMembers(before, to: '');
    unawaited(_extensionSync.deleteGroup(name));
    if (mounted) {
      setState(() {
        _cloudGroupOrder = _cloudGroupOrder
            .where((item) => item != name)
            .toList();
      });
    }
    unawaited(_loadCloudProjects());
    widget.onChanged?.call();
  }

  Future<void> _editRemote(ProjectRecord record) async {
    final current = await _gitStatus.readRemoteUrl(record.path);
    if (!mounted) {
      return;
    }

    final url = await showDialog<String>(
      context: context,
      builder: (_) => RemoteUrlDialog(initialUrl: current ?? ''),
    );
    if (url == null || !mounted) {
      return;
    }

    final result = await _gitStatus.setRemoteUrl(record.path, url);
    if (!mounted) {
      return;
    }
    _showMessage(result.message);
  }

  Future<void> _checkRemoteVersion(ProjectRecord record) async {
    final caps = _capabilities[record.path];
    final source = caps?.remoteVersion;
    if (source == null || !source.enabled) {
      _showMessage('该工程未启用线上版本对比。');
      return;
    }
    final result = await _remoteVersions.check(record.path, source);
    if (!mounted) {
      return;
    }
    // 顺手更新列表徽标，避免关闭弹窗后还显示上一次的结论。
    setState(() => _remoteChecks[record.path] = result);
    await _showRemoteVersionDialog(record, result, source);
  }

  /// 线上版本详情弹窗；「远端 commit 不在本地」时里面直接给「获取远端更新」。
  Future<void> _showRemoteVersionDialog(
    ProjectRecord record,
    VersionCheck result,
    RemoteVersion source,
  ) {
    return showDialog<void>(
      context: context,
      builder: (dialogContext) => _RemoteVersionDialog(
        projectName: record.displayName,
        result: result,
        sourceUrl: source.url,
        manualUrl: source.manualUrl,
        onFetchRemote: result.status == VersionStatus.remoteNotInLocal
            ? () {
                Navigator.of(dialogContext).pop();
                unawaited(_fetchRemote(record, reopenRemoteVersion: true));
              }
            : null,
      ),
    );
  }

  /// 推送成功后延迟重对比一次线上版本。
  ///
  /// git hook 部署有延迟，推送刚结束就取会读到旧结果；这里只读，不触发
  /// 任何构建或发布。
  void _scheduleRemoteRecheck(ProjectRecord record) {
    final source = _capabilities[record.path]?.remoteVersion;
    if (source == null || !source.enabled) {
      return;
    }
    Future<void>.delayed(const Duration(seconds: 20), () {
      if (!mounted) {
        return;
      }
      if (!_records.any((item) => item.path == record.path)) {
        return;
      }
      unawaited(_refreshRemoteVersions(force: true));
    });
  }

  Future<void> _push(ProjectRecord record) async {
    if (_pushing.contains(record.path)) {
      _showMessage('正在推送「${record.name}」，请稍候。');
      return;
    }
    final status = _gitStatuses[record.path];
    if (status == null) {
      _showMessage('${record.name} 不是 Git 仓库，无法推送。');
      return;
    }

    final remote = await _gitStatus.readRemoteUrl(record.path);
    if (!mounted) {
      return;
    }
    if (remote == null) {
      _showMessage('尚未设置远程仓库地址，请先设置。');
      await _editRemote(record);
      return;
    }

    if (status.isDirty) {
      final proceed = await showAppConfirm(
        context,
        title: '工作区有未提交的更改',
        message:
            '${record.name} 还有 ${status.changedCount} 处更改不会被推送。确定继续推送已提交的内容吗？',
        actionLabel: '继续推送',
      );
      if (proceed != true || !mounted) {
        return;
      }
    }

    setState(() => _pushing.add(record.path));

    final progress = ValueNotifier<GitPushProgress>(
      const GitPushProgress(stage: '正在连接远程仓库…'),
    );
    var dialogOpen = true;
    unawaited(
      showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (_) =>
            GitPushProgressDialog(projectName: record.name, progress: progress),
      ).whenComplete(() => dialogOpen = false),
    );

    GitOperationResult? pushResult;
    Object? pushError;
    StackTrace? pushStack;
    final handle = await _taskCenter.submit(
      TaskSubmission(
        spec: TaskSpec(
          label: '推送 ${record.name}',
          sourceId: TaskRecordSource.push.id,
          sourceLabel: TaskRecordSource.push.label,
          definitionId: 'push:${record.path}',
          detail: '正在连接远程仓库…',
          priority: TaskPriority.normal,
          lane: 'network',
          timeout: const Duration(minutes: 15),
          cancelable: false,
          queuePolicy: TaskQueuePolicy.skipIfRunning,
        ),
        work: (_) async {
          try {
            final result = await _gitStatus.push(
              record.path,
              onProgress: (value) => progress.value = value,
            );
            pushResult = result;
            return result.succeeded
                ? TaskOutcome.succeeded(detail: result.message)
                : TaskOutcome.failed(detail: result.message);
          } catch (error, stackTrace) {
            pushError = error;
            pushStack = stackTrace;
            return TaskOutcome.failed(detail: '推送失败：$error');
          }
        },
      ),
    );
    try {
      await handle.done;
      final result = pushResult;
      final error = pushError;
      if (error != null) {
        AppLogger.instance.error(
          'Projects',
          '推送失败：${record.name}',
          error: error,
          stackTrace: pushStack,
        );
        if (mounted) {
          context.showAppError('推送失败：$error');
        }
      } else if (result != null) {
        if (!mounted) {
          return;
        }
        _showMessage(result.message);
        if (result.succeeded) {
          final fresh = await _gitStatus.read(record.path, force: true);
          if (!mounted) {
            return;
          }
          setState(() {
            _gitStatuses[record.path] = fresh;
            _invalidateRemoteArtifactState(record.path);
          });
          // 部署多由 git hook 自动完成，这里只延迟重读一次线上版本，
          // 不构建、不发布，让部署状态自己追上来。
          _scheduleRemoteRecheck(record);
          _scheduleRemoteArtifactRecheck(record);
        }
      }
    } finally {
      if (mounted && dialogOpen) {
        Navigator.of(context, rootNavigator: true).pop();
      }
      progress.dispose();
      if (mounted) {
        setState(() => _pushing.remove(record.path));
      }
    }
  }

  /// 获取远端更新（`git fetch`）：独立入口，不挂在刷新按钮上。
  ///
  /// 只更新本地的远端分支引用，不改工作区、不合并，所以没有二次确认；网络和
  /// 凭据的代价由用户显式点击这一次承担。完成后局部刷新该工程的 Git 状态与
  /// 线上版本对比。[reopenRemoteVersion] 为 true 时（从线上版本弹窗触发）重新
  /// 对比并再弹一次弹窗，让「待 fetch」当场变成新结论。
  Future<void> _fetchRemote(
    ProjectRecord record, {
    bool reopenRemoteVersion = false,
  }) async {
    if (_fetching.contains(record.path)) {
      _showMessage('正在获取「${record.name}」的远端更新，请稍候。');
      return;
    }
    if (_gitStatuses[record.path] == null) {
      _showMessage('${record.name} 不是 Git 仓库，无法获取远端更新。');
      return;
    }

    setState(() => _fetching.add(record.path));

    var dialogOpen = true;
    unawaited(
      showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (_) => GitFetchProgressDialog(projectName: record.displayName),
      ).whenComplete(() => dialogOpen = false),
    );

    GitOperationResult? result;
    try {
      result = await _gitStatus.fetch(record.path);
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Projects',
        '获取远端更新失败：${record.name}',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        context.showAppError('获取远端更新失败：$error');
      }
    } finally {
      if (mounted && dialogOpen) {
        Navigator.of(context, rootNavigator: true).pop();
      }
      if (mounted) {
        setState(() => _fetching.remove(record.path));
      }
    }

    if (!mounted || result == null) {
      return;
    }
    if (result.succeeded) {
      _showMessage(result.message);
    } else {
      _showError(result.message);
      return;
    }

    final fresh = await _gitStatus.read(record.path, force: true);
    if (!mounted) {
      return;
    }
    setState(() => _gitStatuses[record.path] = fresh);

    await _recheckRemoteVersionFor(record);
    if (!mounted || !reopenRemoteVersion) {
      return;
    }
    final check = _remoteChecks[record.path];
    final source = _capabilities[record.path]?.remoteVersion;
    if (check != null && source != null && source.enabled) {
      await _showRemoteVersionDialog(record, check, source);
    }
  }

  /// fetch 完成后只重对比这一个工程：别的工程没有被这次 fetch 影响。
  Future<void> _recheckRemoteVersionFor(ProjectRecord record) async {
    // 已有对比在途时先等它结束，避免两次结果互相覆盖。
    final inflight = _remoteInflight[record.path];
    if (inflight != null) {
      await inflight;
      if (!mounted) {
        return;
      }
    }
    final source = _capabilities[record.path]?.remoteVersion;
    if (source == null || !source.enabled) {
      return;
    }
    final future = _runRemoteCheck(record, source);
    _remoteInflight[record.path] = future;
    await future;
  }

  Future<void> _pushAll() async {
    await _pushRecords(_pushableRecords, scope: '所有工程', batchKey: _allPushKey);
  }

  Future<void> _pushGroup(String name, String displayName) async {
    final key = _groupKey(name);
    if (_batchPushingKeys.contains(key)) {
      _showMessage('分组「$displayName」正在推送中，请稍候。');
      return;
    }
    final pushable = _pushableRecords
        .where((record) => record.group == name)
        .toList(growable: false);
    if (pushable.isEmpty) {
      _showMessage('分组「$displayName」没有需要推送的工程。');
      return;
    }
    await _pushRecords(pushable, scope: '分组「$displayName」', batchKey: key);
  }

  Future<void> _pushRecords(
    List<ProjectRecord> pushable, {
    required String scope,
    required String batchKey,
  }) async {
    if (_batchPushingKeys.contains(batchKey)) {
      return;
    }
    final pending = pushable
        .where((record) => !_pushing.contains(record.path))
        .toList(growable: false);
    if (pending.isEmpty) {
      _showMessage('没有需要推送的工程。');
      return;
    }

    // 先占住批次标识，覆盖等待确认与读取远程地址的阶段，避免重复点击。
    _batchPushingKeys.add(batchKey);
    final ready = <ProjectRecord>[];
    final missingRemote = <String>[];
    final failures = <String>[];
    final pushed = <ProjectRecord>[];
    try {
      final dirtyProjects = pending
          .where((record) => _gitStatuses[record.path]?.isDirty ?? false)
          .toList(growable: false);
      if (dirtyProjects.isNotEmpty) {
        final proceed = await showAppConfirm(
          context,
          title: '部分工程有未提交的更改',
          message:
              '${dirtyProjects.map((record) => record.name).join('、')} '
              '还有未提交的更改，这些更改不会被推送。'
              '确定继续推送$scope已提交的内容吗？',
          actionLabel: '继续推送',
        );
        if (proceed != true || !mounted) {
          return;
        }
      }

      for (final record in pending) {
        final remote = await _gitStatus.readRemoteUrl(record.path);
        if (!mounted) {
          return;
        }
        if (remote == null) {
          missingRemote.add(record.name);
        } else {
          ready.add(record);
        }
      }
      if (ready.isEmpty) {
        _showMessage('待推送的工程都没有设置远程仓库地址，请先设置。');
        return;
      }

      setState(() {
        _pushing.addAll(ready.map((record) => record.path));
      });
      final progress = ValueNotifier<GitBatchPushProgress>(
        GitBatchPushProgress(
          currentIndex: 0,
          totalProjects: ready.length,
          projectName: ready.first.name,
          progress: const GitPushProgress(stage: '正在连接远程仓库…'),
        ),
      );
      var dialogOpen = true;
      unawaited(
        showDialog<void>(
          context: context,
          barrierDismissible: false,
          builder: (_) => GitBatchPushProgressDialog(progress: progress),
        ).whenComplete(() => dialogOpen = false),
      );

      final handle = await _taskCenter.submit(
        TaskSubmission(
          spec: TaskSpec(
            label: '一键推送 · $scope',
            sourceId: TaskRecordSource.push.id,
            sourceLabel: TaskRecordSource.push.label,
            definitionId: 'push:batch:$scope',
            detail: '共 ${ready.length} 个工程',
            priority: TaskPriority.normal,
            lane: 'network',
            timeout: const Duration(minutes: 30),
            cancelable: false,
            queuePolicy: TaskQueuePolicy.skipIfRunning,
          ),
          work: (ctx) async {
            for (var index = 0; index < ready.length; index++) {
              final record = ready[index];
              progress.value = GitBatchPushProgress(
                currentIndex: index,
                totalProjects: ready.length,
                projectName: record.name,
                progress: const GitPushProgress(stage: '正在连接远程仓库…'),
              );
              ctx.reportProgress(
                completed: index,
                total: ready.length,
                detail: '正在推送 ${record.name}…',
              );
              try {
                final result = await _gitStatus.push(
                  record.path,
                  onProgress: (value) {
                    progress.value = GitBatchPushProgress(
                      currentIndex: index,
                      totalProjects: ready.length,
                      projectName: record.name,
                      progress: value,
                    );
                  },
                );
                if (!result.succeeded) {
                  failures.add('${record.name}：${result.message}');
                } else {
                  pushed.add(record);
                }
              } catch (error, stackTrace) {
                AppLogger.instance.error(
                  'Projects',
                  '批量推送失败：${record.name}',
                  error: error,
                  stackTrace: stackTrace,
                );
                failures.add('${record.name}：$error');
              }

              final fresh = await _gitStatus.read(record.path, force: true);
              if (mounted) {
                setState(() => _gitStatuses[record.path] = fresh);
              }
              ctx.reportProgress(
                completed: index + 1,
                total: ready.length,
                detail: '已完成 ${record.name}',
              );
            }
            final succeededCount = pushed.length;
            final skippedCount = missingRemote.isEmpty
                ? ''
                : '，${missingRemote.length} 个未设置远程仓库已跳过';
            if (failures.isEmpty && succeededCount == ready.length) {
              return TaskOutcome.succeeded(
                detail: '已推送 $succeededCount 个工程$skippedCount',
              );
            }
            final reason = failures.isEmpty ? '推送中断' : failures.first;
            return TaskOutcome.failed(
              detail:
                  '$succeededCount 个成功，${ready.length - succeededCount} 个失败$skippedCount。$reason',
            );
          },
        ),
      );
      try {
        await handle.done;
      } finally {
        if (mounted && dialogOpen) {
          Navigator.of(context, rootNavigator: true).pop();
        }
        progress.dispose();
        final pushedPaths = ready.map((record) => record.path).toSet();
        if (mounted) {
          setState(() => _pushing.removeAll(pushedPaths));
        } else {
          _pushing.removeAll(pushedPaths);
        }
      }
    } finally {
      _batchPushingKeys.remove(batchKey);
      if (mounted) {
        setState(() {});
      }
    }

    if (!mounted) {
      return;
    }
    final skipped = missingRemote.isEmpty
        ? ''
        : '，${missingRemote.length} 个未设置远程仓库的工程已跳过';
    final succeeded = ready.length - failures.length;
    if (failures.isEmpty) {
      _showMessage('已推送 $succeeded 个工程$skipped。');
    } else {
      _showMessage(
        '$succeeded 个推送成功，${failures.length} 个失败$skipped。${failures.first}',
      );
    }

    // 推送结束后各自延迟重读一次线上版本，等 git hook 部署追上来。
    if (pushed.isNotEmpty) {
      setState(() {
        for (final record in pushed) {
          _invalidateRemoteArtifactState(record.path);
        }
      });
    }
    for (final record in pushed) {
      _scheduleRemoteRecheck(record);
      _scheduleRemoteArtifactRecheck(record);
    }
  }

  Future<void> _openTerminal(ProjectRecord record) async {
    try {
      await _shell.openTerminal(record.path);
    } on ShellException catch (error) {
      AppLogger.instance.error('Projects', '打开命令行失败', error: error);
      _showError(error.message);
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Projects',
        '打开命令行失败：${record.path}',
        error: error,
        stackTrace: stackTrace,
      );
      _showError('无法打开命令行：$error');
    }
  }

  Future<void> _revealInExplorer(ProjectRecord record) =>
      _openDirectoryPath(record.path);

  Future<void> _openDirectoryPath(String dirPath) async {
    try {
      await _shell.openDirectory(dirPath);
    } on ShellException catch (error) {
      AppLogger.instance.error('Projects', '打开资源管理器失败', error: error);
      _showError(error.message);
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Projects',
        '打开资源管理器失败：$dirPath',
        error: error,
        stackTrace: stackTrace,
      );
      _showError('无法打开资源管理器：$error');
    }
  }

  void _handleProjectUpdated(ProjectRecord updated) {
    setState(() {
      _records = _records
          .map((record) => record.path == updated.path ? updated : record)
          .toList();
      if (_current?.path == updated.path) {
        _current = updated;
      }
    });
    unawaited(_refreshCapabilities());
  }

  void _closeProject() {
    setState(() => _current = null);
    unawaited(_loadRecords());
  }

  void _showMessage(String message) => context.showAppMessage(message);

  /// 失败提示。走包装方法而不是直接用 context，避免跨 await 使用 BuildContext。
  void _showError(String message) => context.showAppError(message);

  /// 顶部不再常驻的说明信息，收进「关于本页」弹窗。
  void _showAbout() {
    showDialog<void>(
      context: context,
      builder: (dialogContext) {
        final scheme = Theme.of(dialogContext).colorScheme;
        return AlertDialog(
          title: const Text('工程'),
          content: SizedBox(
            width: 420,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '打开本地目录作为工程，浏览文件并编辑文本。',
                  style: TextStyle(fontSize: AppTextSizes.body, height: 1.6),
                ),
                const SizedBox(height: 10),
                Text(
                  '工程直接读取本地目录，不会复制或上传文件。移除记录不会删除磁盘上的目录。',
                  style: TextStyle(
                    fontSize: AppTextSizes.small,
                    height: 1.6,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: const Text('知道了'),
            ),
          ],
        );
      },
    );
  }

  /// 本机工程对应的云端工程 id；没有远程地址或未同步到账号时为空。
  String? _cloudProjectIdFor(ProjectRecord record) {
    final remote = _remoteByPath[record.path] ?? '';
    if (remote.isEmpty) {
      return null;
    }
    for (final project in _cloudProjects) {
      if (normalizeGitRemoteUrl(project.remoteUrl) == remote &&
          project.id.isNotEmpty) {
        return project.id;
      }
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final current = _current;
    if (current != null && _signedIn) {
      return ProjectWorkspace(
        key: ValueKey(current.path),
        projectPath: current.path,
        projectName: current.displayName,
        gitStatusService: _gitStatus,
        shellService: _shell,
        isActive: widget.isActive,
        project: current,
        capabilityService: _capabilityService,
        capabilities: _capabilities[current.path] ?? ProjectCapabilities.empty,
        onProjectUpdated: _handleProjectUpdated,
        memoryStore: _memoryStore,
        memorySync: _memorySync,
        cloudProjectId: _cloudProjectIdFor(current),
        localMemoryId: ProjectMemoryStore.localIdFor(current.path),
        onBack: _closeProject,
      );
    }

    final scheme = Theme.of(context).colorScheme;
    final pushableCount = _signedIn ? _pushableRecords.length : 0;

    // 未登录时不渲染工程列表（含顶部工具条），只给登录引导。
    if (!_signedIn) {
      return Padding(
        padding: AppSpacing.pagePadding,
        child: _buildBody(scheme),
      );
    }

    return Padding(
      padding: AppSpacing.pagePadding,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ProjectsHeader(
            refreshing: _refreshingAll || _refreshingGit,
            loading: _loading,
            picking: _picking,
            onRefresh: _refreshNow,
            onPick: () => unawaited(_pickProject()),
            onCreateGroup: () => unawaited(_createGroup()),
            onAbout: _showAbout,
            projectCount: _signedIn
                ? _records.length + _cloudOnlyProjects.length
                : 0,
            pendingCount: pushableCount,
            leading: pushableCount > 0
                ? ProjectPushAllBanner(
                    count: pushableCount,
                    busy: _batchPushingKeys.isNotEmpty || _pushing.isNotEmpty,
                    onPushAll: () => unawaited(_pushAll()),
                  )
                : null,
          ),
          if (_gitAvailable == false) ...[
            const SizedBox(height: 12),
            ProjectGitMissingBanner(onRecheck: _recheckGit),
          ],
          const SizedBox(height: AppSpacing.lg),
          Expanded(child: _buildBody(scheme)),
        ],
      ),
    );
  }

  Widget _buildBody(ColorScheme scheme) {
    if (_loading) {
      return const AppSkeletonList(rows: 5);
    }

    if (!_signedIn) {
      return EmptyState(
        icon: Icons.lock_outline_rounded,
        title: '登录后查看工程',
        message:
            '工程与分组跟随账号保存。登录后可以查看账号里的全部工程，'
            '并在任意设备上一键下载；本机已有的目录会在登录后自动关联。',
        action: widget.onOpenAccount == null
            ? null
            : FilledButton.icon(
                onPressed: widget.onOpenAccount,
                icon: const Icon(Icons.login_rounded, size: 18),
                label: const Text('去登录'),
              ),
      );
    }

    if (_records.isEmpty && _cloudOnlyProjects.isEmpty) {
      return EmptyState(
        icon: Icons.folder_open_outlined,
        title: '还没有工程',
        message: '选择一个本地目录作为工程，之后可以在这里快速打开它，浏览文件并编辑其中的文本内容。',
        action: FilledButton.icon(
          onPressed: _picking ? null : () => unawaited(_pickProject()),
          icon: const Icon(Icons.create_new_folder_outlined, size: 18),
          label: const Text('打开工程'),
        ),
      );
    }

    return ListView(
      padding: const EdgeInsets.only(bottom: AppSpacing.lg),
      children: _buildGroupedCards(scheme),
    );
  }

  /// 本机工程 + 账号里未下载的工程，按同一个分组名合并。
  List<_MergedGroup> _mergedGroups() {
    final localByGroup = <String, List<ProjectRecord>>{};
    for (final record in _records) {
      localByGroup
          .putIfAbsent(record.group.trim(), () => <ProjectRecord>[])
          .add(record);
    }
    final cloudByGroup = <String, List<CloudProject>>{};
    for (final project in _cloudOnlyProjects) {
      cloudByGroup
          .putIfAbsent(project.group.trim(), () => <CloudProject>[])
          .add(project);
    }
    final names = <String>[];
    void addName(String raw) {
      final name = raw.trim();
      if (name.isEmpty || names.contains(name)) {
        return;
      }
      names.add(name);
    }

    for (final name in _effectiveGroupOrder) {
      addName(name);
    }
    final extras = <String>{
      ...localByGroup.keys.where((name) => name.isNotEmpty),
      ...cloudByGroup.keys.where((name) => name.isNotEmpty),
    }.where((name) => !names.contains(name)).toList()..sort();
    for (final name in extras) {
      addName(name);
    }
    final groups = <_MergedGroup>[
      for (final name in names)
        _MergedGroup(
          name: name,
          records: localByGroup[name] ?? const <ProjectRecord>[],
          cloudProjects: cloudByGroup[name] ?? const <CloudProject>[],
        ),
    ];
    final ungroupedRecords = localByGroup[kUngroupedProjects];
    final ungroupedCloud = cloudByGroup[kUngroupedProjects];
    if ((ungroupedRecords?.isNotEmpty ?? false) ||
        (ungroupedCloud?.isNotEmpty ?? false)) {
      groups.add(
        _MergedGroup(
          name: kUngroupedProjects,
          records: ungroupedRecords ?? const <ProjectRecord>[],
          cloudProjects: ungroupedCloud ?? const <CloudProject>[],
        ),
      );
    }
    return groups;
  }

  List<Widget> _buildGroupedCards(ColorScheme scheme) {
    final groups = _mergedGroups();
    if (groups.isEmpty) {
      return const <Widget>[];
    }
    final showHeaders = groups.length > 1 || !groups.first.isUngrouped;
    return [
      for (final group in groups)
        _buildGroupSection(scheme, group, showHeaders: showHeaders),
    ];
  }

  /// 分组标题与组内卡片合在一起作为放置目标：分组收起时拖到标题上也能归入。
  Widget _buildGroupSection(
    ColorScheme scheme,
    _MergedGroup group, {
    required bool showHeaders,
  }) {
    final children = <Widget>[];
    // 空分组也要渲染标题，否则新建的分组在移动工程之前就「消失」了。
    final parentDirectory = group.commonParentDirectory;
    if (parentDirectory != null) {
      children.add(_buildGroupParentBar(scheme, parentDirectory));
    }
    if (showHeaders) {
      children.add(_buildGroupHeader(scheme, group));
    }
    // 分组默认收起，展开后才铺开组内卡片。
    if (!showHeaders || _isGroupExpanded(group.name)) {
      for (final record in group.records) {
        children.add(
          _withProjectDrag(
            _buildCard(record),
            ProjectDragData.local(record),
            scheme,
          ),
        );
        children.add(const SizedBox(height: AppSpacing.md));
      }
      for (final project in group.cloudProjects) {
        children.add(
          _withProjectDrag(
            _buildCloudCard(project),
            ProjectDragData.cloud(project),
            scheme,
          ),
        );
        children.add(const SizedBox(height: AppSpacing.md));
      }
    }
    if (group.isEmpty) {
      children.add(const SizedBox(height: 6));
    }
    return DragTarget<ProjectDragData>(
      onWillAcceptWithDetails: (details) => !details.data.isEmpty,
      onAcceptWithDetails: (details) =>
          unawaited(_dropIntoGroup(details.data, group.name)),
      builder: (context, candidate, rejected) {
        final hovered = candidate.isNotEmpty;
        return AnimatedContainer(
          duration: const Duration(milliseconds: 120),
          margin: const EdgeInsets.symmetric(vertical: 2),
          padding: const EdgeInsets.symmetric(horizontal: 6),
          decoration: BoxDecoration(
            color: hovered ? scheme.primary.withValues(alpha: 0.06) : null,
            borderRadius: BorderRadius.circular(AppRadii.md),
            border: hovered
                ? Border.all(color: scheme.primary.withValues(alpha: 0.55))
                : null,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: children,
          ),
        );
      },
    );
  }

  /// 直接拖动工程卡片即可移动分组；桌面端鼠标按下后移动就起拖，不再要求长按
  /// （长按在鼠标上既难发现，又容易和卡片点击抢手势）。
  Widget _withProjectDrag(
    Widget child,
    ProjectDragData data,
    ColorScheme scheme,
  ) {
    return Draggable<ProjectDragData>(
      data: data,
      dragAnchorStrategy: pointerDragAnchorStrategy,
      feedback: Material(
        elevation: 4,
        color: scheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(AppRadii.pill),
        child: Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.md,
            vertical: AppSpacing.xs,
          ),
          child: Text(data.displayName, style: AppTextStyles.body(scheme)),
        ),
      ),
      childWhenDragging: Opacity(opacity: 0.35, child: child),
      child: child,
    );
  }

  /// 拖放落点：本地工程改本机记录，账号里未下载的工程改云端分组。
  ///
  /// 移动完成后展开目标分组，避免工程落进收起的分组后「看起来消失了」。
  Future<void> _dropIntoGroup(ProjectDragData data, String groupName) async {
    final record = data.record;
    final project = data.project;
    final name = data.displayName;
    if (name.isEmpty) {
      return;
    }
    final target = groupName.trim();
    final current = (record?.group ?? project?.group ?? '').trim();
    if (current == target) {
      return;
    }
    final confirmed = await showAppConfirm(
      context,
      title: '移动工程分组？',
      message:
          '将「$name」从「${_groupDisplayName(current)}」移动到'
          '「${_groupDisplayName(target)}」？',
      actionLabel: '移动',
    );
    if (!mounted || !confirmed) {
      return;
    }
    if (record != null) {
      await _moveToGroup(record, targetGroup: target);
    } else if (project != null) {
      await _moveCloudToGroup(project, targetGroup: target);
    }
    if (!mounted) {
      return;
    }
    setState(() => _expandedGroups.add(_groupKey(target)));
  }

  String _groupDisplayName(String groupName) {
    final trimmed = groupName.trim();
    return trimmed.isEmpty ? '未分组' : trimmed;
  }

  Widget _buildCloudCard(CloudProject project) {
    return CloudProjectCard(
      name: project.displayName,
      remoteUrl: project.remoteUrl,
      downloading: _downloading.contains(project.id),
      canDownload: _gitAvailable != false && project.cloneable,
      presentCount: project.presentTerminals.length,
      gitProviderLabel: _gitProviderLabelFor(project.remoteUrl),
      onDownload: () => unawaited(_downloadCloudProject(project)),
      onBindLocal: () => unawaited(_bindCloudProject(project)),
      onSetAlias: () => unawaited(_setCloudAlias(project)),
      onMoveToGroup: () => unawaited(_moveCloudToGroup(project)),
      onRemoveFromAccount: () => unawaited(_removeCloudProject(project)),
    );
  }

  /// 分组是否已展开；分组默认收起。
  bool _isGroupExpanded(String name) =>
      _expandedGroups.contains(_groupKey(name));

  /// 展开状态用的分组标识。
  ///
  /// 未分组在模型里的名字是空串，这里统一加前缀，避免和真实分组名混淆。
  String _groupKey(String groupName) =>
      groupName.trim().isEmpty ? _ungroupedGroupKey : 'group:$groupName';

  void _toggleGroup(String name) {
    final key = _groupKey(name);
    setState(() {
      if (!_expandedGroups.remove(key)) {
        _expandedGroups.add(key);
      }
    });
  }

  /// 组内本机工程父目录一致时，在分组上方展示父目录并支持一键打开。
  Widget _buildGroupParentBar(ColorScheme scheme, String parentDirectory) {
    return Padding(
      padding: const EdgeInsets.only(
        top: AppSpacing.xs,
        bottom: AppSpacing.xxs,
      ),
      child: Tooltip(
        message: '打开父目录：$parentDirectory',
        child: Material(
          color: scheme.surfaceContainerHighest.withValues(alpha: 0.45),
          borderRadius: BorderRadius.circular(AppRadii.sm),
          child: InkWell(
            onTap: () => unawaited(_openDirectoryPath(parentDirectory)),
            borderRadius: BorderRadius.circular(AppRadii.sm),
            child: Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: AppSpacing.sm,
                vertical: 5,
              ),
              child: Row(
                children: [
                  Icon(
                    Icons.folder_open_outlined,
                    size: 14,
                    color: scheme.onSurfaceVariant,
                  ),
                  const SizedBox(width: AppSpacing.xs),
                  Expanded(
                    child: Text(
                      parentDirectory,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: AppTextSizes.caption,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                  const SizedBox(width: AppSpacing.xs),
                  Icon(
                    Icons.open_in_new_rounded,
                    size: 14,
                    color: scheme.onSurfaceVariant,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildGroupHeader(ColorScheme scheme, _MergedGroup group) {
    final expanded = _isGroupExpanded(group.name);
    final groupPushableCount = _pushableRecords
        .where((record) => record.group == group.name)
        .length;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.only(
            top: AppSpacing.xs,
            bottom: AppSpacing.sm,
          ),
          // 整行都可点击：箭头、图标、分组名、数量都能展开 / 收起组内工程。
          child: Material(
            color: Colors.transparent,
            child: Row(
              children: [
                Expanded(
                  child: Tooltip(
                    message: expanded ? '收起分组' : '展开分组',
                    child: InkWell(
                      onTap: () => _toggleGroup(group.name),
                      borderRadius: BorderRadius.circular(AppRadii.sm),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          vertical: AppSpacing.xs,
                          horizontal: AppSpacing.xxs,
                        ),
                        child: Row(
                          children: [
                            Icon(
                              expanded
                                  ? Icons.expand_more_rounded
                                  : Icons.chevron_right_rounded,
                              size: 18,
                              color: scheme.onSurfaceVariant,
                            ),
                            const SizedBox(width: AppSpacing.xxs),
                            Icon(
                              group.isUngrouped
                                  ? Icons.folder_off_outlined
                                  : Icons.folder_outlined,
                              size: 16,
                              color: scheme.onSurfaceVariant,
                            ),
                            const SizedBox(width: AppSpacing.sm),
                            Flexible(
                              child: Text(
                                group.displayName,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: AppTextSizes.title,
                                  fontWeight: FontWeight.w700,
                                  color: scheme.onSurface,
                                ),
                              ),
                            ),
                            const SizedBox(width: AppSpacing.sm),
                            _buildGroupCountPill(scheme, group.count),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
                if (groupPushableCount > 0)
                  IconButton(
                    onPressed:
                        _batchPushingKeys.contains(_allPushKey) ||
                            _batchPushingKeys.contains(_groupKey(group.name))
                        ? null
                        : () => unawaited(
                            _pushGroup(group.name, group.displayName),
                          ),
                    tooltip: '推送本分组 $groupPushableCount 个工程',
                    icon: Icon(
                      Icons.cloud_upload_outlined,
                      size: 18,
                      color: gitAheadColor(scheme),
                    ),
                    visualDensity: VisualDensity.compact,
                  ),
                IconButton(
                  onPressed: _picking
                      ? null
                      : () => unawaited(_pickProject(group: group.name)),
                  tooltip: '在此分组打开工程',
                  icon: const Icon(Icons.create_new_folder_outlined, size: 18),
                  visualDensity: VisualDensity.compact,
                ),
                if (!group.isUngrouped)
                  PopupMenuButton<_GroupMenuAction>(
                    tooltip: '分组操作',
                    icon: Icon(
                      Icons.more_horiz_rounded,
                      size: 18,
                      color: scheme.onSurfaceVariant,
                    ),
                    onSelected: (action) => switch (action) {
                      _GroupMenuAction.rename => unawaited(
                        _renameGroup(group.name),
                      ),
                      _GroupMenuAction.delete => unawaited(
                        _deleteGroup(group.name, group.count),
                      ),
                    },
                    itemBuilder: (context) => const [
                      PopupMenuItem(
                        value: _GroupMenuAction.rename,
                        child: _GroupMenuItem(
                          icon: Icons.drive_file_rename_outline_rounded,
                          label: '重命名分组',
                        ),
                      ),
                      PopupMenuItem(
                        value: _GroupMenuAction.delete,
                        child: _GroupMenuItem(
                          icon: Icons.delete_outline_rounded,
                          label: '删除分组',
                        ),
                      ),
                    ],
                  ),
              ],
            ),
          ),
        ),
        Divider(
          height: 1,
          thickness: 1,
          color: scheme.outlineVariant.withValues(alpha: 0.45),
        ),
      ],
    );
  }

  /// 分组名后面的工程数胶囊，和卡片上的状态胶囊保持同一套圆角语言。
  Widget _buildGroupCountPill(ColorScheme scheme, int count) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 1),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest.withValues(alpha: 0.7),
        borderRadius: BorderRadius.circular(AppRadii.pill),
      ),
      child: Text(
        '$count',
        style: TextStyle(
          fontSize: AppTextSizes.caption,
          fontWeight: FontWeight.w700,
          color: scheme.onSurfaceVariant.withValues(alpha: 0.85),
        ),
      ),
    );
  }

  /// 把采集到的状态合成卡片用的健康快照。
  ///
  /// 代码是主状态（决定底色与左竖条），构建 / 远端产物 / 部署 / 打开各自独立
  /// 展示，这里只做投影，不做跨维归约。
  ProjectHealth _healthFor(ProjectRecord record) {
    final capabilities =
        _capabilities[record.path] ?? ProjectCapabilities.empty;
    final readiness = _readiness[record.path] ?? CapabilityReadiness.empty;
    final git = _gitStatuses[record.path];
    final running = _runningCapabilities(record);
    final deploySource = capabilities.remoteVersion;
    final artifactSource = capabilities.artifacts;
    final cachedArtifact = _artifactChecks[record.path];
    // 清单变了时旧结果立即失效，避免卡片还展示上一份声明的平台与齐全度。
    final artifactCheck =
        cachedArtifact != null &&
            artifactSource != null &&
            cachedArtifact.sourceKey == artifactSource.cacheKey
        ? cachedArtifact
        : null;
    return ProjectHealth(
      code: git == null ? CodeHealth.unknown : CodeHealth.fromGitStatus(git),
      build: BuildHealth.fromCapabilities(
        capabilities,
        readiness,
        running: running.isNotEmpty,
      ),
      artifacts: RemoteArtifactHealth.fromCheck(
        artifactCheck,
        configured: artifactSource?.isValid ?? false,
        localHeadUnpushed: _localHeadUnpushed(git),
      ),
      deploy: DeployHealth.fromCheck(
        _remoteChecks[record.path],
        enabled: deploySource != null && deploySource.enabled,
      ),
      open: OpenHealth.fromCapabilities(capabilities, readiness),
      missing: _missingPaths.contains(record.path),
      running: running.isNotEmpty,
    );
  }

  Widget _buildCard(ProjectRecord record) {
    final capabilities =
        _capabilities[record.path] ?? ProjectCapabilities.empty;
    return ProjectCard(
      record: record,
      health: _healthFor(record),
      pushing: _pushing.contains(record.path),
      pushDisabled: false,
      onTap: () => unawaited(_openRecord(record)),
      onRemove: () => unawaited(_removeRecord(record)),
      onOpenTerminal: () => unawaited(_openTerminal(record)),
      onReveal: () => unawaited(_revealInExplorer(record)),
      onEditRemote: () => unawaited(_editRemote(record)),
      onPush: () => unawaited(_push(record)),
      capabilities: capabilities,
      readiness: _readiness[record.path] ?? CapabilityReadiness.empty,
      runningCapabilities: _runningCapabilities(record),
      onInvokeCapability: (capability, {force = false}) =>
          unawaited(_invokeCapability(record, capability, force: force)),
      onOpenArtifact: (capability) =>
          unawaited(_openArtifact(record, capability)),
      onStopCapability: (capability) =>
          unawaited(_stopCapability(record, capability)),
      onMoveToGroup: () => unawaited(_moveToGroup(record)),
      onSetAlias: () => unawaited(_setAlias(record)),
      onCheckRemoteVersion:
          capabilities.remoteVersion != null &&
              capabilities.remoteVersion!.enabled
          ? () => unawaited(_checkRemoteVersion(record))
          : null,
      onCheckRemoteArtifacts: capabilities.artifacts?.isValid == true
          ? () => unawaited(_showRemoteArtifactDialog(record))
          : null,
      onFetchRemote: _gitStatuses[record.path] == null
          ? null
          : () => unawaited(_fetchRemote(record)),
      gitProviderLabel: _gitProviderLabelFor(_remoteByPath[record.path] ?? ''),
    );
  }
}

enum _GroupMenuAction { rename, delete }

/// 拖放工程时携带的数据：本机工程与账号里未下载的工程都能作为拖拽源。
class ProjectDragData {
  const ProjectDragData.local(this.record) : project = null;
  const ProjectDragData.cloud(this.project) : record = null;

  final ProjectRecord? record;
  final CloudProject? project;

  String get displayName => record?.displayName ?? project?.displayName ?? '';

  bool get isEmpty => record == null && project == null;
}

/// 一个分组里同时包含「本机已下载的工程」和「账号里未下载的工程」。
class _MergedGroup {
  const _MergedGroup({
    required this.name,
    required this.records,
    required this.cloudProjects,
  });

  final String name;
  final List<ProjectRecord> records;
  final List<CloudProject> cloudProjects;

  bool get isUngrouped => name.trim().isEmpty;

  String get displayName => isUngrouped ? '未分组' : name;

  int get count => records.length + cloudProjects.length;

  bool get isEmpty => records.isEmpty && cloudProjects.isEmpty;

  /// 本机工程是否同属一个父目录；是则返回该父目录，否则返回 null。
  String? get commonParentDirectory {
    if (records.isEmpty) {
      return null;
    }
    final parents = <String>{
      for (final record in records)
        if (record.path.trim().isNotEmpty)
          p.dirname(p.canonicalize(record.path.trim())),
    };
    if (parents.length != 1) {
      return null;
    }
    return parents.first;
  }
}

class _GroupMenuItem extends StatelessWidget {
  const _GroupMenuItem({required this.icon, required this.label});

  final IconData icon;
  final String label;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Row(
      children: [
        Icon(icon, size: 18, color: scheme.onSurfaceVariant),
        const SizedBox(width: 10),
        Text(label),
      ],
    );
  }
}

class _RemoteVersionDialog extends StatelessWidget {
  const _RemoteVersionDialog({
    required this.projectName,
    required this.result,
    required this.sourceUrl,
    this.manualUrl = '',
    this.onFetchRemote,
  });

  final String projectName;
  final VersionCheck result;
  final String sourceUrl;

  /// 手动部署入口网页；为空时不显示「手动部署」按钮。
  final String manualUrl;

  /// 「远端 commit 不在本地仓库」时给出的就地修复入口；为空时不显示。
  final VoidCallback? onFetchRemote;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;

    String statusLine;
    Color statusColor;
    if (!result.succeeded) {
      statusLine = result.error ?? '版本对比失败。';
      statusColor = scheme.error;
    } else {
      final status = result.status ?? VersionStatus.remoteNotInLocal;
      statusColor = switch (status) {
        VersionStatus.synced => scheme.primary,
        VersionStatus.localBehind ||
        VersionStatus.remoteNotInLocal => scheme.error,
        VersionStatus.localAhead || VersionStatus.diverged => scheme.tertiary,
      };
      final summary = result.countSummary;
      statusLine = summary.isEmpty
          ? status.label
          : '${status.label} · $summary';
    }

    final details = <String>[];
    if (result.succeeded) {
      details.add('线上：${_shortCommit(result.remoteCommit)}');
      if (result.branch != null) {
        details.add('分支：${result.branch}');
      }
      if (result.builtAt != null) {
        details.add('构建时间：${formatDateTime(result.builtAt!)}');
      }
      details.add('本地：${_shortCommit(result.localCommit)}');
      if (result.localDirty) {
        details.add('本地有未提交改动');
      }
      if (result.status == VersionStatus.remoteNotInLocal) {
        details.add(
          onFetchRemote == null
              ? '提示：远端提交不在本地仓库，可在外部工具 git fetch 后重试。'
              : '提示：远端提交不在本地仓库，点「获取远端更新」后重试。',
        );
      }
    }

    return AlertDialog(
      title: Text('「$projectName」线上版本'),
      content: SizedBox(
        width: 360,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              statusLine,
              style: TextStyle(
                fontSize: AppTextSizes.body,
                fontWeight: FontWeight.w700,
                color: statusColor,
              ),
            ),
            const SizedBox(height: 12),
            for (final line in details)
              Padding(
                padding: const EdgeInsets.only(bottom: 4),
                child: Text(line, style: AppTextStyles.small(scheme)),
              ),
            const SizedBox(height: 8),
            Text(
              sourceUrl,
              style: TextStyle(
                fontSize: AppTextSizes.caption,
                color: scheme.onSurfaceVariant.withValues(alpha: 0.6),
              ),
            ),
          ],
        ),
      ),
      actions: [
        if (onFetchRemote != null)
          TextButton.icon(
            onPressed: onFetchRemote,
            icon: const Icon(Icons.cloud_download_outlined, size: 16),
            label: const Text('获取远端更新'),
          ),
        if (manualUrl.isNotEmpty)
          Tooltip(
            message: manualUrl,
            child: TextButton.icon(
              onPressed: () => unawaited(_openManualDeploy(context)),
              icon: const Icon(Icons.open_in_new_rounded, size: 16),
              label: const Text('手动部署'),
            ),
          ),
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('关闭'),
        ),
      ],
    );
  }

  /// 打开工程配置的手动部署页面（如 GitHub Actions），由用户自己触发。
  Future<void> _openManualDeploy(BuildContext context) async {
    final opened = await openWebLink(manualUrl);
    if (opened) {
      return;
    }
    AppLogger.instance.error('Projects', '打开手动部署页面失败', error: manualUrl);
    if (context.mounted) {
      context.showAppError('打开手动部署页面失败：$manualUrl');
    }
  }

  static String _shortCommit(String commit) {
    final trimmed = commit.trim();
    return trimmed.length > 7 ? trimmed.substring(0, 7) : trimmed;
  }
}

/// 简单的异步信号量：限制同时进行的 GitHub 产物查询数量。
class _AsyncSemaphore {
  _AsyncSemaphore(this._max);

  final int _max;
  int _active = 0;
  final List<Completer<void>> _waiters = [];

  Future<void> acquire() async {
    if (_active < _max) {
      _active++;
      return;
    }
    final waiter = Completer<void>();
    _waiters.add(waiter);
    await waiter.future;
  }

  void release() {
    if (_waiters.isNotEmpty) {
      _waiters.removeAt(0).complete();
      return;
    }
    if (_active > 0) {
      _active--;
    }
  }
}
