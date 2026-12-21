/// 单个构建能力的就绪明细。
class BuildEnvReadiness {
  const BuildEnvReadiness({
    this.upToDate = false,
    this.everBuilt = false,
    this.completedAt,
  });

  static const BuildEnvReadiness unknown = BuildEnvReadiness();

  /// 源码指纹与上次成功构建一致、且产物仍在。
  final bool upToDate;

  /// 是否成功构建过（用于区分「未构建」与「构建后又有改动」）。
  final bool everBuilt;

  final DateTime? completedAt;
}

/// 列表/面板用的能力就绪状态。
class CapabilityReadiness {
  const CapabilityReadiness({
    this.upToDateBuilds = const <String>{},
    this.availableBuilds = const <String>{},
    this.availableTargets = const <String>{},
    this.buildEnvs = const <String, BuildEnvReadiness>{},
  });

  static const CapabilityReadiness empty = CapabilityReadiness();

  /// 源码指纹与上次成功构建一致、且产物仍在的构建能力 id。
  final Set<String> upToDateBuilds;

  /// 产物已存在（但未必是最新）的构建能力 id。
  ///
  /// 缓存过期不等于产物不可用：卡片菜单据此仍提供「打开产物」。
  final Set<String> availableBuilds;

  /// 目标产物存在（run）或配置了网址（open）的能力 id。
  final Set<String> availableTargets;

  /// 构建能力 id → 该环境的就绪明细。
  final Map<String, BuildEnvReadiness> buildEnvs;
}
