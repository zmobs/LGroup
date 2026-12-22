import 'artifact.dart';

/// 分身实例创建时选定的「预期产物」坐标。
///
/// 只记录、只提示，不做强校验：安装时始终下载服务器上的最新产物；如果最新产物
/// 已经换了提交号，界面会标出「预期与实际不一致」，但不阻止安装。
class ExpectedArtifact {
  const ExpectedArtifact({
    required this.arch,
    required this.sha,
    this.platform = '',
    this.kind = 'agent',
  });

  /// 平台 id（macos / linux / windows）；旧数据可能为空，由调用方按实例平台兜底。
  final String platform;

  /// 架构：arm64 / x64。
  final String arch;

  /// 预期提交号（完整或短 SHA）。
  final String sha;

  final String kind;

  bool get isSet => sha.trim().isNotEmpty;

  String get shortSha => sha.length <= 7 ? sha : sha.substring(0, 7);

  static const String platformKey = 'artifact.platform';
  static const String archKey = 'artifact.arch';
  static const String kindKey = 'artifact.kind';
  static const String shaKey = 'artifact.sha';

  /// `extra` 里属于预期产物的 key 前缀。
  static const String keyPrefix = 'artifact.';

  Map<String, String> toExtra() => <String, String>{
    platformKey: platform,
    archKey: arch,
    kindKey: kind,
    shaKey: sha,
  };

  /// 从实例 `extra` 读出预期产物；没选过或数据不完整返回 null。
  static ExpectedArtifact? fromExtra(Map<String, String>? extra) {
    if (extra == null) {
      return null;
    }
    final sha = (extra[shaKey] ?? '').trim();
    if (sha.isEmpty) {
      return null;
    }
    final kind = (extra[kindKey] ?? '').trim();
    return ExpectedArtifact(
      platform: (extra[platformKey] ?? '').trim(),
      arch: (extra[archKey] ?? '').trim(),
      sha: sha,
      kind: kind.isEmpty ? 'agent' : kind,
    );
  }
}

/// 把预期产物写进实例 `extra`：只替换 `artifact.*`，其余登记信息原样保留。
///
/// [expected] 为 null 表示不指定（会清掉之前记录的预期产物）。
Map<String, String> mergeExpectedArtifactExtra(
  Map<String, String> existing,
  ExpectedArtifact? expected,
) {
  final next = Map<String, String>.from(existing)
    ..removeWhere((key, _) => key.startsWith(ExpectedArtifact.keyPrefix));
  if (expected != null && expected.isSet) {
    next.addAll(expected.toExtra());
  }
  return next;
}

enum ExpectedArtifactState {
  /// 没有选定预期产物。
  unspecified,

  /// 服务器当前最新与预期一致。
  matched,

  /// 服务器已出现新构建，与预期不一致。
  drifted,

  /// 服务器最新列表里找不到该平台的预期产物。
  missing,

  /// 还没拿到产物索引，无法核对。
  unknown,
}

/// 预期产物与服务器最新产物的核对结果。
class ExpectedArtifactCheck {
  const ExpectedArtifactCheck({
    required this.state,
    this.expected,
    this.current,
    this.message = '',
  });

  final ExpectedArtifactState state;
  final ExpectedArtifact? expected;
  final SatelliteArtifact? current;

  /// 直接可展示的一句结论；未指定时为空串。
  final String message;

  /// 需要提醒用户的两种状态：最新产物已变，或预期产物不见了。
  bool get isWarning =>
      state == ExpectedArtifactState.drifted ||
      state == ExpectedArtifactState.missing;
}

/// 纯函数：核对实例记录的预期产物与服务器最新产物。
///
/// 只比较提交号前 7 位，与 [buildDriftHint] 同口径；`arch` 为空时取该平台最新一条。
ExpectedArtifactCheck checkExpectedArtifact({
  required ExpectedArtifact? expected,
  required String platform,
  required List<SatelliteArtifact> artifacts,
}) {
  if (expected == null || !expected.isSet) {
    return const ExpectedArtifactCheck(
      state: ExpectedArtifactState.unspecified,
    );
  }
  if (artifacts.isEmpty) {
    return ExpectedArtifactCheck(
      state: ExpectedArtifactState.unknown,
      expected: expected,
      message: '尚无法核对预期产物（产物索引未读取）',
    );
  }
  final wantedPlatform = expected.platform.isNotEmpty
      ? expected.platform
      : platform;
  SatelliteArtifact? best;
  for (final artifact in artifacts) {
    if (artifact.platform != wantedPlatform || !artifact.isAgent) {
      continue;
    }
    if (expected.arch.isNotEmpty && artifact.arch != expected.arch) {
      continue;
    }
    if (best == null || artifact.builtAt > best.builtAt) {
      best = artifact;
    }
  }
  if (best == null) {
    return ExpectedArtifactCheck(
      state: ExpectedArtifactState.missing,
      expected: expected,
      message: '预期产物 ${expected.shortSha} 已不在服务器最新列表里',
    );
  }
  final expectedShort = expected.shortSha;
  if (best.shortSha == expectedShort) {
    return ExpectedArtifactCheck(
      state: ExpectedArtifactState.matched,
      expected: expected,
      current: best,
      message: '预期产物一致（$expectedShort）',
    );
  }
  return ExpectedArtifactCheck(
    state: ExpectedArtifactState.drifted,
    expected: expected,
    current: best,
    message: '预期产物 $expectedShort，服务器当前最新是 ${best.shortSha}',
  );
}
