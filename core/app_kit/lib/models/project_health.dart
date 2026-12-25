import 'git_status.dart';
import 'project_artifact_status.dart';
import 'project_capability.dart';
import 'project_readiness.dart';
import 'remote_version.dart';

/// 状态语义分组，具体取色交给 UI 层（需要 ColorScheme）。
///
/// 只表达「要不要处理」，不表达「属于哪个维度」：代码、构建、部署各用各的
/// tone，互不归约。
enum HealthTone {
  /// 一切就绪。
  success,

  /// 可以往前走一步（推送到远端仓库）。
  push,

  /// 需要处理（构建过期 / 线上没跟上 / 有本地改动）。
  attention,

  /// 出问题，需要优先看（冲突 / 目录失效 / 部署失败）。
  error,

  /// 正在执行。
  info,

  /// 状态未知 / 中性 / 未配置。
  neutral,
}

/// 代码维度的结论。卡片左竖条、底色、左下角状态行只由它决定。
enum CodeState {
  clean(label: '工作区干净'),
  unpushed(label: '待推送'),
  dirty(label: '有改动'),
  conflicts(label: '有冲突'),
  noUpstream(label: '未关联远程'),
  unknown(label: '未检测');

  const CodeState({required this.label});

  final String label;
}

/// Git 状态快照的展示投影。
///
/// 优先级固定为「冲突 > 待推送 > 有改动 > 干净」：冲突是唯一需要人工介入的
/// 错误态，不能再被「待推送 / 待构建」这类可以往前走的状态盖住。
class CodeHealth {
  const CodeHealth({
    this.state = CodeState.unknown,
    this.branch = '',
    this.detached = false,
    this.upstream,
    this.ahead = 0,
    this.behind = 0,
    this.changedCount = 0,
    this.conflictedCount = 0,
    this.canPush = false,
  });

  static const CodeHealth unknown = CodeHealth();

  factory CodeHealth.fromGitStatus(GitStatus status) {
    final CodeState state;
    if (status.conflictedCount > 0) {
      state = CodeState.conflicts;
    } else if (status.ahead > 0) {
      state = CodeState.unpushed;
    } else if (status.upstream == null) {
      // 没有上游时无法从 git status 判断差多少个提交，单独成一态，
      // 避免「待推送」在同一批没有远程仓库的工程上永远亮着。
      state = CodeState.noUpstream;
    } else if (status.isDirty) {
      state = CodeState.dirty;
    } else {
      state = CodeState.clean;
    }
    return CodeHealth(
      state: state,
      branch: status.branch,
      detached: status.detached,
      upstream: status.upstream,
      ahead: status.ahead,
      behind: status.behind,
      changedCount: status.changedCount,
      conflictedCount: status.conflictedCount,
      canPush: status.canPush,
    );
  }

  final CodeState state;
  final String branch;
  final bool detached;
  final String? upstream;
  final int ahead;
  final int behind;
  final int changedCount;
  final int conflictedCount;

  /// 当前是否允许推送（含「未关联远程」的首次推送）。
  final bool canPush;

  HealthTone get tone => switch (state) {
    CodeState.conflicts => HealthTone.error,
    CodeState.dirty => HealthTone.attention,
    CodeState.unpushed => HealthTone.push,
    CodeState.clean => HealthTone.success,
    CodeState.noUpstream => HealthTone.neutral,
    CodeState.unknown => HealthTone.neutral,
  };

  /// 左下角那一行的紧凑摘要：分支 · 领先/落后 · 改动数。
  String get summary {
    final parts = <String>[];
    if (branch.isNotEmpty) {
      var label = detached ? 'HEAD（分离）' : branch;
      final sync = <String>[
        if (ahead > 0) '↑$ahead',
        if (behind > 0) '↓$behind',
      ].join();
      if (sync.isNotEmpty) {
        label = '$label $sync';
      }
      parts.add(label);
    }
    switch (state) {
      case CodeState.conflicts:
        parts.add('冲突 $conflictedCount');
      case CodeState.unpushed:
        if (changedCount > 0) {
          parts.add('$changedCount 处更改');
        }
      case CodeState.dirty:
        parts.add('$changedCount 处更改');
      case CodeState.noUpstream:
        parts.add('未关联远程');
      case CodeState.clean:
      case CodeState.unknown:
        break;
    }
    return parts.join('  ·  ');
  }

  /// hover 详情：把 git 状态拆开写清。
  String get detail {
    if (state == CodeState.unknown) {
      return '未读取 Git 状态。';
    }
    final parts = <String>[];
    if (branch.isNotEmpty) {
      parts.add('分支 $branch');
    }
    if (upstream != null) {
      parts.add('跟踪 $upstream');
    } else {
      parts.add('未关联远程');
    }
    if (ahead > 0) {
      parts.add('领先 $ahead 个提交');
    }
    if (behind > 0) {
      parts.add('落后 $behind 个提交');
    }
    if (conflictedCount > 0) {
      parts.add('冲突 $conflictedCount');
    }
    parts.add(changedCount > 0 ? '$changedCount 处未提交更改' : '工作区干净');
    return parts.join('，');
  }
}

/// 单个构建环境的就绪状态。
enum BuildEnvState {
  ready(label: '已就绪'),
  stale(label: '待重新构建'),
  never(label: '未构建'),
  unknown(label: '未检测');

  const BuildEnvState({required this.label});

  final String label;
}

/// 「构建完毕」的判定策略（[BuildCompletion]）定义在能力模型里，
/// 由清单 `lifecycle.build.completion` 配置，这里直接复用。

/// 一个构建环境的展示状态。
class BuildEnvHealth {
  const BuildEnvHealth({
    required this.id,
    required this.label,
    this.state = BuildEnvState.unknown,
    this.completedAt,
  });

  final String id;
  final String label;
  final BuildEnvState state;
  final DateTime? completedAt;
}

/// 构建维度的结论：卡片最右侧图标只由它决定。
class BuildHealth {
  const BuildHealth({
    this.environments = const [],
    this.policy = BuildCompletion.onlyDefault,
    this.defaultEnvironment = '',
    this.running = false,
  });

  static const BuildHealth none = BuildHealth();

  final List<BuildEnvHealth> environments;
  final BuildCompletion policy;
  final String defaultEnvironment;

  /// 当前是否有构建脚本在跑。
  final bool running;

  bool get isConfigured => environments.isNotEmpty;

  /// 参与「是否构建完毕」判定的环境。
  List<BuildEnvHealth> get gated {
    if (!isConfigured) {
      return const <BuildEnvHealth>[];
    }
    if (policy == BuildCompletion.onlyDefault) {
      final preferred = environments
          .where((env) => env.id == defaultEnvironment)
          .toList(growable: false);
      return preferred.isNotEmpty ? preferred : [environments.first];
    }
    return environments;
  }

  int get readyCount =>
      gated.where((env) => env.state == BuildEnvState.ready).length;

  /// 按策略判断「构建是否已完毕」。
  bool get completed {
    if (!isConfigured) {
      return false;
    }
    return switch (policy) {
      BuildCompletion.any => gated.any(
        (env) => env.state == BuildEnvState.ready,
      ),
      BuildCompletion.all => gated.every(
        (env) => env.state == BuildEnvState.ready,
      ),
      BuildCompletion.onlyDefault => readyCount > 0,
    };
  }

  HealthTone get tone {
    if (!isConfigured) {
      return HealthTone.neutral;
    }
    if (running) {
      return HealthTone.info;
    }
    if (completed) {
      return HealthTone.success;
    }
    return HealthTone.attention;
  }

  /// hover 详情：逐个环境列出状态与判定策略。
  String get detail {
    if (!isConfigured) {
      return '未声明构建环境。';
    }
    final policyLabel = switch (policy) {
      BuildCompletion.any => '任一环境构建完毕即算完成',
      BuildCompletion.all => '全部环境构建完毕才算完成',
      BuildCompletion.onlyDefault => '只看默认环境',
    };
    final envs = environments
        .map((env) => '${env.label} ${env.state.label}')
        .join('、');
    return '$envs（$policyLabel）';
  }

  /// 从能力清单与就绪状态合成构建维度。
  factory BuildHealth.fromCapabilities(
    ProjectCapabilities capabilities,
    CapabilityReadiness readiness, {
    bool running = false,
  }) {
    final lifecycle = capabilities.build;
    final policy = lifecycle?.completion ?? BuildCompletion.onlyDefault;
    final defaultEnvironment = lifecycle?.defaultEnv?.id ?? '';
    final environments = <BuildEnvHealth>[];
    for (final capability in capabilities.items) {
      if (capability.kind != CapabilityKind.build) {
        continue;
      }
      final envReadiness = readiness.buildEnvs[capability.id];
      final BuildEnvState state;
      if (envReadiness == null) {
        state = BuildEnvState.unknown;
      } else if (envReadiness.upToDate) {
        state = BuildEnvState.ready;
      } else if (envReadiness.everBuilt) {
        state = BuildEnvState.stale;
      } else {
        state = BuildEnvState.never;
      }
      environments.add(
        BuildEnvHealth(
          id: capability.id,
          label: capability.title,
          state: state,
          completedAt: envReadiness?.completedAt,
        ),
      );
    }
    return BuildHealth(
      environments: environments,
      policy: policy,
      defaultEnvironment: defaultEnvironment,
      running: running,
    );
  }
}

/// 远端产物（GitHub Actions）维度的展示投影。
///
/// 与本地 [BuildHealth] 是两套结论：本机有没有下载过产物、GitHub 上有没有
/// 这个提交对应的产物，可能一个真一个假，不能相互归约。
class RemoteArtifactHealth {
  const RemoteArtifactHealth({
    this.configured = false,
    this.check,
    this.localHeadUnpushed = false,
  });

  static const none = RemoteArtifactHealth();

  final bool configured;
  final RemoteArtifactCheck? check;

  /// 本地 HEAD 可能还没推送到远端。只在没有匹配到运行时用来解释「未构建」，
  /// 不改变检查本身的结论。
  final bool localHeadUnpushed;

  bool get isConfigured => configured;

  RemoteArtifactState get state {
    if (!configured) {
      return RemoteArtifactState.notConfigured;
    }
    return check?.state ?? RemoteArtifactState.checking;
  }

  HealthTone get tone => switch (state) {
    RemoteArtifactState.notConfigured ||
    RemoteArtifactState.unavailable => HealthTone.neutral,
    RemoteArtifactState.checking ||
    RemoteArtifactState.building => HealthTone.info,
    RemoteArtifactState.ready => HealthTone.success,
    RemoteArtifactState.partial ||
    RemoteArtifactState.missing => HealthTone.attention,
    RemoteArtifactState.failed => HealthTone.error,
  };

  /// 卡片徽标上的短标签：齐全度，检查中 / 检查失败时给占位符。
  String get chipLabel {
    if (!configured) {
      return '';
    }
    final result = check;
    if (result == null) {
      return '…';
    }
    if (!result.succeeded) {
      return '!';
    }
    return '${result.readyCount}/${result.totalCount}';
  }

  /// hover 详情：逐个平台列状态，并说明是否还没推送。
  String get detail {
    if (!configured) {
      return '未声明远端产物。';
    }
    final result = check;
    if (result == null) {
      return '正在检查 GitHub 产物…';
    }
    if (!result.succeeded) {
      return result.error ?? '检查 GitHub 产物失败。';
    }
    final segments = <String>[];
    final commit = result.shortHeadCommit;
    if (commit.isNotEmpty) {
      segments.add('本地提交 $commit');
    }
    if (localHeadUnpushed && result.run == null) {
      segments.add('本地分支未跟踪远端或领先远端，可能尚未推送');
    }
    final targets = result.targets
        .map((target) => '${target.platform} ${target.state.label}')
        .join('、');
    if (targets.isNotEmpty) {
      segments.add(targets);
    }
    final run = result.run;
    if (run != null) {
      segments.add('最新运行 ${run.statusLabel}');
    }
    return '${segments.join('；')}。';
  }

  factory RemoteArtifactHealth.fromCheck(
    RemoteArtifactCheck? check, {
    required bool configured,
    bool localHeadUnpushed = false,
  }) {
    return RemoteArtifactHealth(
      configured: configured,
      check: check,
      localHeadUnpushed: localHeadUnpushed,
    );
  }
}

/// 部署维度的结论：标题后图标只由它决定。
class DeployHealth {
  const DeployHealth({
    this.state = RemoteDeployState.notConfigured,
    this.localOnly = 0,
    this.remoteOnly = 0,
    this.error,
    this.checkedAt,
  });

  static const DeployHealth none = DeployHealth();

  final RemoteDeployState state;

  /// 本地独有提交数（线上还没有）。
  final int localOnly;

  /// 远端独有提交数（本地还没有）。
  final int remoteOnly;

  final String? error;
  final DateTime? checkedAt;

  bool get isConfigured => state != RemoteDeployState.notConfigured;

  HealthTone get tone => switch (state) {
    // 未配置部署 = 恒绿，不参与任何提醒。
    RemoteDeployState.notConfigured ||
    RemoteDeployState.synced => HealthTone.success,
    RemoteDeployState.checking => HealthTone.info,
    RemoteDeployState.localAhead ||
    RemoteDeployState.localBehind ||
    RemoteDeployState.notDeployed => HealthTone.attention,
    RemoteDeployState.diverged ||
    RemoteDeployState.remoteNotInLocal ||
    RemoteDeployState.failed => HealthTone.error,
  };

  /// 图标旁的短标签；一致与未配置时不占位。
  String get chipLabel => switch (state) {
    RemoteDeployState.notConfigured => '',
    RemoteDeployState.synced => '',
    RemoteDeployState.checking => '…',
    RemoteDeployState.localAhead => '本地超前 $localOnly',
    RemoteDeployState.localBehind => '线上超前 $remoteOnly',
    RemoteDeployState.diverged => '已分叉',
    RemoteDeployState.remoteNotInLocal => '待 fetch',
    RemoteDeployState.notDeployed => '未部署',
    RemoteDeployState.failed => '检查失败',
  };

  String get detail => switch (state) {
    RemoteDeployState.notConfigured => '未配置部署验证，默认视为已部署一致。',
    RemoteDeployState.checking => '正在对比线上部署…',
    RemoteDeployState.synced => '线上与本地 commit 一致。',
    RemoteDeployState.localAhead => '线上落后本地 $localOnly 个提交。',
    RemoteDeployState.localBehind => '线上领先本地 $remoteOnly 个提交。',
    RemoteDeployState.diverged => '已分叉：线上独有 $remoteOnly，本地独有 $localOnly。',
    RemoteDeployState.remoteNotInLocal =>
      '线上 commit 不在本地仓库，先在工程列表执行「获取远端更新」后重试。',
    RemoteDeployState.notDeployed => '线上没有版本信息（HTTP 404 / 410），可能尚未部署。',
    RemoteDeployState.failed => error ?? '检查线上版本失败。',
  };

  /// 把一次对比结果归约成展示结论；[enabled] 为 false 时恒为未配置。
  ///
  /// 还没有结果时按「检查中」展示：列表加载后会立即发起一次对比。
  factory DeployHealth.fromCheck(VersionCheck? result, {bool enabled = true}) {
    if (!enabled) {
      return const DeployHealth();
    }
    if (result == null) {
      return const DeployHealth(state: RemoteDeployState.checking);
    }
    return DeployHealth(
      state: resolveRemoteDeployState(result),
      localOnly: result.localOnly,
      remoteOnly: result.remoteOnly,
      error: result.error,
      checkedAt: result.checkedAt,
    );
  }
}

/// 「打开软件」的一个入口，按构建环境区分（debug / release …）。
///
/// 运行许可只看「产物在不在」；「产物是不是当前源码构建的」单独放在
/// [fresh] / [stale] 里，由 [stalePolicy] 决定要不要拦截。把两者合成一个
/// `ready` 会让「随手改一行文档」也把运行按钮关掉，代价远大于收益。
class OpenEntry {
  const OpenEntry({
    required this.capabilityId,
    required this.label,
    this.kind = CapabilityKind.run,
    this.environment = '',
    this.longRunning = false,
    this.available = false,
    this.fresh = false,
    this.builtAt,
    this.stalePolicy = RunStalePolicy.warn,
  });

  final String capabilityId;
  final String label;
  final CapabilityKind kind;
  final String environment;

  /// 长驻运行入口（开发服务器 / 静态托管）：点击是「启动服务」而不是「打开产物」。
  final bool longRunning;

  /// 产物已存在或配置了网址。
  final bool available;

  /// 当前源码指纹已经构建过（或没有构建依赖时产物可用）。
  final bool fresh;

  /// 上次成功构建时间；没有构建依赖时为 null。
  final DateTime? builtAt;

  /// 源码变了但没重建时，是否禁止运行。
  final RunStalePolicy stalePolicy;

  /// 严格策略下源码变了但没重建：禁止运行。
  bool get blocked =>
      available && !fresh && stalePolicy == RunStalePolicy.block;

  /// 能否运行：产物存在，且没有被严格策略挡住。
  bool get canRun => available && !blocked;

  /// 产物存在，但它对应的是更早的源码。
  bool get stale => available && !fresh;

  /// 过期时是否「先构建再运行」。
  bool get buildsBeforeRun => stale && stalePolicy == RunStalePolicy.build;

  /// 由构建依赖与就绪状态合成一个入口。
  ///
  /// 有构建依赖时，`fresh` 与 `builtAt` 取自该环境；没有构建依赖时，产物
  /// 存在本身就是「可用」，不参与过期提示。
  factory OpenEntry.fromCapability(
    ProjectCapabilities capabilities,
    CapabilityReadiness readiness,
    ProjectCapability capability,
  ) {
    final buildId = capability.buildId.trim();
    final hasBuildDependency = buildId.isNotEmpty;
    final available =
        readiness.availableTargets.contains(capability.id) ||
        capability.url.trim().isNotEmpty;
    return OpenEntry(
      capabilityId: capability.id,
      label: capability.title,
      kind: capability.kind,
      environment: capability.environment,
      longRunning: capability.isLongRunning,
      available: available,
      fresh: hasBuildDependency
          ? readiness.upToDateBuilds.contains(buildId)
          : available,
      builtAt: hasBuildDependency
          ? readiness.buildEnvs[buildId]?.completedAt
          : null,
      stalePolicy: capability.stale,
    );
  }
}

/// 打开维度：只有入口，没有状态。
class OpenHealth {
  const OpenHealth({this.enabled = true, this.entries = const []});

  static const OpenHealth none = OpenHealth();

  final bool enabled;
  final List<OpenEntry> entries;

  /// 是否需要在卡片上提供打开入口。
  bool get visible => enabled && entries.isNotEmpty;

  factory OpenHealth.fromCapabilities(
    ProjectCapabilities capabilities,
    CapabilityReadiness readiness,
  ) {
    final entries = <OpenEntry>[];
    for (final capability in capabilities.items) {
      if (capability.kind != CapabilityKind.run &&
          capability.kind != CapabilityKind.open) {
        continue;
      }
      entries.add(
        OpenEntry.fromCapability(capabilities, readiness, capability),
      );
    }
    return OpenHealth(enabled: capabilities.openEnabled, entries: entries);
  }
}

/// 一个工程的状态快照。代码、本地构建、远端产物、部署、打开各自独立，
/// 不做跨维归约。
class ProjectHealth {
  const ProjectHealth({
    this.code = CodeHealth.unknown,
    this.build = BuildHealth.none,
    this.artifacts = RemoteArtifactHealth.none,
    this.deploy = DeployHealth.none,
    this.open = OpenHealth.none,
    this.missing = false,
    this.running = false,
  });

  static const ProjectHealth empty = ProjectHealth();

  final CodeHealth code;
  final BuildHealth build;

  /// 远端产物（GitHub Actions）状态；与本地构建分开展示。
  final RemoteArtifactHealth artifacts;

  final DeployHealth deploy;
  final OpenHealth open;

  /// 工程目录已失效；失效时左竖条与底色统一按错误态处理。
  final bool missing;

  /// 有任一能力正在执行。
  final bool running;

  /// 卡片主状态：只由代码维度决定（目录失效压过一切）。
  HealthTone get tone => missing ? HealthTone.error : code.tone;

  /// 是否需要给卡片铺淡背景 / 画左竖条。
  bool get emphasize =>
      tone == HealthTone.error || tone == HealthTone.attention;

  bool get showBar => tone != HealthTone.success && tone != HealthTone.neutral;

  /// hover 详情：三个维度各占一行，不做合并结论。
  String get detailText {
    final lines = <String>[];
    if (missing) {
      lines.add('工程目录不存在，可能已被删除或移动。');
    }
    lines.add('代码：${code.detail}');
    if (build.isConfigured) {
      lines.add('构建：${build.detail}');
    }
    if (artifacts.isConfigured) {
      lines.add('GitHub 产物：${artifacts.detail}');
    }
    lines.add('部署：${deploy.detail}');
    return lines.join('\n');
  }
}
