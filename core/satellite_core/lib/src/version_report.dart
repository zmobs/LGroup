import 'artifact.dart';
import 'device.dart';

/// 一台分身与本平台最新产物的对齐结论。
///
/// 只比 commit SHA，不判断「谁更新」：设备可能跑着比产物更新的本地构建，
/// 所以 [mismatch] 的文案只说「产物是哪个」。
enum SatelliteVersionState {
  consistent('一致'),
  mismatch('不一致'),
  ambiguous('产物不唯一'),
  uncomparable('不可比'),
  unknown('未知'),
  noArtifact('无产物');

  const SatelliteVersionState(this.label);

  final String label;
}

/// 某个架构上的最新产物坐标。
class ArtifactCandidate {
  const ArtifactCandidate({
    required this.arch,
    required this.sha,
    required this.builtAt,
  });

  final String arch;
  final String sha;
  final int builtAt;

  String get shortSha => sha.length <= 7 ? sha : sha.substring(0, 7);

  Map<String, Object?> toJson() => <String, Object?>{
    'arch': arch,
    'sha': sha,
    'builtAt': builtAt,
  };
}

/// 一台设备的巡检结果。
class DeviceVersionCheck {
  const DeviceVersionCheck({
    required this.device,
    required this.state,
    required this.runningCommit,
    required this.latestSha,
    required this.candidates,
    this.referenceLabel = '最新产物',
  });

  final SatelliteDevice device;
  final SatelliteVersionState state;

  /// 设备上报的提交号；旧构建为空串。
  final String runningCommit;

  /// 唯一可确定的产物提交号；不可比 / 无产物 / 多架构不一致时为空串。
  final String latestSha;

  /// 该平台全部 agent 产物（按架构），用于展示与排查。
  final List<ArtifactCandidate> candidates;

  /// 参考版本的名字：默认「最新产物」；产物索引为空、退回主终端代码时用「主终端代码」。
  final String referenceLabel;

  String get shortRunning =>
      runningCommit.length <= 7 ? runningCommit : runningCommit.substring(0, 7);

  String get shortLatest =>
      latestSha.length <= 7 ? latestSha : latestSha.substring(0, 7);

  /// 设备构建日期（版本标签里的日期段，UTC）；旧构建没有日期段时为 `-`。
  String get builtAtLabel {
    final date = buildDateOf(device.version);
    if (date == null) {
      return '-';
    }
    String two(int value) => value.toString().padLeft(2, '0');
    return '${date.year}-${two(date.month)}-${two(date.day)}';
  }

  /// 一行结论，CLI 与界面共用，避免两边各写一套文案。
  String get message => switch (state) {
    SatelliteVersionState.consistent => '与$referenceLabel一致（$shortLatest）',
    SatelliteVersionState.mismatch => '$referenceLabel是 $shortLatest',
    SatelliteVersionState.ambiguous =>
      '$referenceLabel不唯一（${candidates.map((c) => '${c.arch} ${c.shortSha}').join(' / ')}）',
    SatelliteVersionState.uncomparable => '不可比（旧构建未带提交号）',
    SatelliteVersionState.unknown => '未知（设备未上报版本）',
    SatelliteVersionState.noArtifact => '未知（没有$referenceLabel）',
  };

  Map<String, Object?> toJson() => <String, Object?>{
    'id': device.id,
    'label': device.displayName,
    'platform': device.platform,
    'online': device.online,
    'status': device.status,
    'isPrimary': device.isPrimary,
    'version': device.version,
    'builtAt': builtAtLabel,
    'runningCommit': runningCommit,
    'state': state.name,
    'stateLabel': state.label,
    'referenceLabel': referenceLabel,
    'latestSha': latestSha,
    'candidates': <Object?>[for (final c in candidates) c.toJson()],
    'message': message,
  };
}

/// 一次巡检的完整报告。
class SatelliteVersionReport {
  const SatelliteVersionReport({
    required this.checkedAt,
    required this.serverUrl,
    required this.devices,
    this.reference = 'artifact',
    this.referenceSha = '',
  });

  final DateTime checkedAt;
  final String serverUrl;
  final List<DeviceVersionCheck> devices;

  /// 参考来源：`artifact`（服务端产物索引）或 `git`（主终端当前提交）。
  final String reference;

  /// 参考提交号；来源是 git 时用于展示。
  final String referenceSha;

  int countOf(SatelliteVersionState state) =>
      devices.where((d) => d.state == state).length;

  int get consistent => countOf(SatelliteVersionState.consistent);
  int get mismatch => countOf(SatelliteVersionState.mismatch);
  int get ambiguous => countOf(SatelliteVersionState.ambiguous);
  int get uncomparable => countOf(SatelliteVersionState.uncomparable);
  int get unknown => countOf(SatelliteVersionState.unknown);
  int get noArtifact => countOf(SatelliteVersionState.noArtifact);

  /// 有明确不一致的设备数量（CLI 据此决定退出码）。
  int get driftCount => mismatch;

  /// 需要提醒的条数：不一致 + 产物不唯一。
  int get attentionCount => mismatch + ambiguous;

  Map<String, Object?> toJson() => <String, Object?>{
    'checkedAt': checkedAt.toIso8601String(),
    'serverUrl': serverUrl,
    'reference': reference,
    'referenceSha': referenceSha,
    'devices': <Object?>[for (final device in devices) device.toJson()],
    'counts': <String, Object?>{
      'total': devices.length,
      'consistent': consistent,
      'mismatch': mismatch,
      'ambiguous': ambiguous,
      'uncomparable': uncomparable,
      'unknown': unknown,
      'noArtifact': noArtifact,
    },
  };
}

/// 一台在场分身的最小输入：平台 + 版本标签。
///
/// 主终端只有 `TerminalSlot`、CLI 只有 `SatelliteDevice`，两边都先投影成这个
/// 记录再汇总，避免为了复用把 UI 模型搬进核心包。
typedef SatelliteVersionEntry = ({String platform, String versionLabel});

/// 一个平台上「在场分身 vs 最新产物」的汇总，供分身网格上方的版本条展示。
class PlatformVersionRollup {
  const PlatformVersionRollup({
    required this.platform,
    required this.slotCount,
    required this.consistent,
    required this.outdated,
    required this.unknown,
    required this.runningCounts,
    required this.latest,
  });

  final String platform;
  final int slotCount;

  /// 与本平台最新产物一致的台数。
  final int consistent;

  /// 明确落后（[SatelliteVersionState.mismatch]）的台数。
  final int outdated;

  /// 未上报 / 不可比 / 无产物的台数。
  final int unknown;

  /// 运行版本（短 SHA，或 `未上报`）→ 台数，按首次出现顺序。
  final Map<String, int> runningCounts;

  /// 该平台最新 agent 产物；读不到索引时为 null。
  final SatelliteArtifact? latest;

  bool get hasDrift => outdated > 0;

  /// `abc1234 · arm64`；没有产物时为空串。
  String get latestLabel =>
      latest == null ? '' : '${latest!.shortSha} · ${latest!.arch}';

  /// 运行版本分布：`2×abc1234 / 1×def5678`。
  String get runningLabel => <String>[
    for (final entry in runningCounts.entries) '${entry.value}×${entry.key}',
  ].join(' / ');
}

/// 按平台汇总分身版本。
///
/// 平台顺序：先按产物顺序（服务端 COMBOS 的稳定顺序），再补只出现在设备里
/// 的平台；调用方可以再按自己的展示顺序排序。
List<PlatformVersionRollup> rollupPlatformVersions({
  required List<SatelliteArtifact> artifacts,
  required List<SatelliteVersionEntry> devices,
}) {
  final platforms = <String>[];
  for (final artifact in artifacts) {
    if (artifact.isAgent && !platforms.contains(artifact.platform)) {
      platforms.add(artifact.platform);
    }
  }
  for (final device in devices) {
    if (device.platform.isNotEmpty && !platforms.contains(device.platform)) {
      platforms.add(device.platform);
    }
  }

  return <PlatformVersionRollup>[
    for (final platform in platforms)
      _rollupPlatform(platform, artifacts, devices),
  ];
}

PlatformVersionRollup _rollupPlatform(
  String platform,
  List<SatelliteArtifact> artifacts,
  List<SatelliteVersionEntry> devices,
) {
  final platformDevices = <SatelliteVersionEntry>[
    for (final device in devices)
      if (device.platform == platform) device,
  ];
  var consistent = 0;
  var outdated = 0;
  var unknown = 0;
  final running = <String, int>{};
  for (final device in platformDevices) {
    final state = resolvePlatformDrift(
      label: '',
      platform: platform,
      versionLabel: device.versionLabel,
      artifacts: artifacts,
    ).state;
    if (state == SatelliteVersionState.consistent) {
      consistent += 1;
    } else if (state == SatelliteVersionState.mismatch) {
      outdated += 1;
    } else {
      unknown += 1;
    }
    final commit = runningCommitOf(device.versionLabel);
    final key = commit.isEmpty
        ? '未上报'
        : (commit.length <= 7 ? commit : commit.substring(0, 7));
    running[key] = (running[key] ?? 0) + 1;
  }
  return PlatformVersionRollup(
    platform: platform,
    slotCount: platformDevices.length,
    consistent: consistent,
    outdated: outdated,
    unknown: unknown,
    runningCounts: running,
    latest: latestArtifactForPlatform(artifacts, platform),
  );
}

/// 该平台最新的一条 agent 产物（按构建时间取最新，缺失时取先出现的一条）。
///
/// 多架构时只用于展示「最新产物」那一行；是否一致仍看 [resolveDeviceDrift]。
SatelliteArtifact? latestArtifactForPlatform(
  List<SatelliteArtifact> artifacts,
  String platform,
) {
  SatelliteArtifact? best;
  for (final artifact in artifacts) {
    if (artifact.platform != platform || !artifact.isAgent) {
      continue;
    }
    if (best == null || artifact.builtAt > best.builtAt) {
      best = artifact;
    }
  }
  return best;
}

/// 纯函数：比较设备上报的提交号与本平台最新产物。
///
/// 规则（用户确认只比 SHA）：
/// - 没有该平台 agent 产物 → [SatelliteVersionState.noArtifact]；
/// - 设备没上报版本 → [SatelliteVersionState.unknown]；
/// - 版本标签没有提交号（旧构建）→ [SatelliteVersionState.uncomparable]；
/// - 任一架构的产物与运行 SHA 前 7 位一致 → [SatelliteVersionState.consistent]；
/// - 所有架构 SHA 一致但不匹配 → [SatelliteVersionState.mismatch]；
/// - 架构之间 SHA 不一致且都不匹配 → [SatelliteVersionState.ambiguous]，
///   不武断判错（席位不上报 arch）。
DeviceVersionCheck resolveDeviceDrift({
  required SatelliteDevice device,
  required List<SatelliteArtifact> artifacts,
  String referenceLabel = '最新产物',
}) {
  final candidates = <ArtifactCandidate>[
    for (final artifact in artifacts)
      if (artifact.platform == device.platform && artifact.isAgent)
        ArtifactCandidate(
          arch: artifact.arch,
          sha: artifact.sha,
          builtAt: artifact.builtAt,
        ),
  ]..sort((a, b) => a.arch.compareTo(b.arch));

  final running = runningCommitOf(device.version);
  final runningShort = running.length <= 7 ? running : running.substring(0, 7);

  if (candidates.isEmpty) {
    return DeviceVersionCheck(
      device: device,
      state: SatelliteVersionState.noArtifact,
      runningCommit: running,
      latestSha: '',
      candidates: const <ArtifactCandidate>[],
      referenceLabel: referenceLabel,
    );
  }
  if (device.version.trim().isEmpty) {
    return DeviceVersionCheck(
      device: device,
      state: SatelliteVersionState.unknown,
      runningCommit: running,
      latestSha: '',
      candidates: candidates,
      referenceLabel: referenceLabel,
    );
  }
  if (running.isEmpty) {
    return DeviceVersionCheck(
      device: device,
      state: SatelliteVersionState.uncomparable,
      runningCommit: running,
      latestSha: '',
      candidates: candidates,
      referenceLabel: referenceLabel,
    );
  }

  for (final candidate in candidates) {
    if (candidate.shortSha == runningShort) {
      return DeviceVersionCheck(
        device: device,
        state: SatelliteVersionState.consistent,
        runningCommit: running,
        latestSha: candidate.sha,
        candidates: candidates,
        referenceLabel: referenceLabel,
      );
    }
  }

  final distinct = <String>{
    for (final candidate in candidates) candidate.shortSha,
  };
  if (distinct.length == 1) {
    return DeviceVersionCheck(
      device: device,
      state: SatelliteVersionState.mismatch,
      runningCommit: running,
      latestSha: candidates.first.sha,
      candidates: candidates,
      referenceLabel: referenceLabel,
    );
  }
  return DeviceVersionCheck(
    device: device,
    state: SatelliteVersionState.ambiguous,
    runningCommit: running,
    latestSha: '',
    candidates: candidates,
    referenceLabel: referenceLabel,
  );
}

/// 便捷入口：界面只有版本标签与平台时也能复用同一套判定。
DeviceVersionCheck resolvePlatformDrift({
  required String label,
  required String platform,
  required String versionLabel,
  required List<SatelliteArtifact> artifacts,
  String referenceLabel = '最新产物',
}) {
  return resolveDeviceDrift(
    device: SatelliteDevice(
      id: label,
      label: label,
      platform: platform,
      isPrimary: false,
      status: '',
      online: false,
      version: versionLabel,
      terminalId: '',
      hostname: '',
    ),
    artifacts: artifacts,
    referenceLabel: referenceLabel,
  );
}
