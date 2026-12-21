/// 远端与本地 commit 的对齐结论。
enum VersionStatus {
  synced(label: '已同步'),

  /// 远端有本地没有的提交 → 本地落后。
  localBehind(label: '本地落后'),

  /// 本地有远端没有的提交 → 本地超前。
  localAhead(label: '本地超前'),

  /// 双方各有对方没有的提交。
  diverged(label: '已分叉'),

  /// commit 不一致，且远端 commit 不在本地仓库（多为未 fetch）。
  remoteNotInLocal(label: '远端提交不在本地仓库');

  const VersionStatus({required this.label});

  final String label;
}

/// 列表徽标用的粗粒度部署状态。
///
/// [VersionStatus] 描述的是「远端与本地 commit 的关系」，只覆盖对比成功的
/// 情况；列表还需要区分「配置了远端但没部署」「检查失败」「正在检查」这些
/// 非对比结果，所以单独抽一层展示状态。
enum RemoteDeployState {
  /// 工程未启用部署验证：部署维度恒为绿，不参与任何提醒。
  notConfigured(label: '未配置'),

  checking(label: '检查中'),
  synced(label: '已一致'),
  localAhead(label: '本地超前'),
  localBehind(label: '本地落后'),
  diverged(label: '已分叉'),

  /// 远端 commit 不在本地仓库，需要先 fetch。
  remoteNotInLocal(label: '待 fetch'),

  /// 远端没有版本信息（HTTP 404 / 410），通常还没部署。
  notDeployed(label: '未部署'),

  /// 网络、解析、字段缺失等检查失败。
  failed(label: '检查失败');

  const RemoteDeployState({required this.label});

  final String label;
}

/// 一次版本对比的结果。
class VersionCheck {
  const VersionCheck._({
    required this.succeeded,
    this.error,
    this.status,
    this.remoteCommit = '',
    this.localCommit = '',
    this.remoteOnly = 0,
    this.localOnly = 0,
    this.localDirty = false,
    this.remoteDirty,
    this.branch,
    this.builtAt,
    this.notDeployed = false,
    required this.checkedAt,
  });

  factory VersionCheck.failure(
    String error, {
    bool notDeployed = false,
    DateTime? checkedAt,
  }) {
    return VersionCheck._(
      succeeded: false,
      error: error,
      notDeployed: notDeployed,
      checkedAt: checkedAt ?? DateTime.now(),
    );
  }

  factory VersionCheck.success({
    required VersionStatus status,
    required String remoteCommit,
    required String localCommit,
    int remoteOnly = 0,
    int localOnly = 0,
    bool localDirty = false,
    bool? remoteDirty,
    String? branch,
    DateTime? builtAt,
    DateTime? checkedAt,
  }) {
    return VersionCheck._(
      succeeded: true,
      status: status,
      remoteCommit: remoteCommit,
      localCommit: localCommit,
      remoteOnly: remoteOnly,
      localOnly: localOnly,
      localDirty: localDirty,
      remoteDirty: remoteDirty,
      branch: branch,
      builtAt: builtAt,
      checkedAt: checkedAt ?? DateTime.now(),
    );
  }

  final bool succeeded;
  final String? error;
  final VersionStatus? status;

  /// 失败是否因为远端没有版本信息（HTTP 404 / 410）。
  final bool notDeployed;

  /// 远端独有提交数（本地没有）。
  final int remoteOnly;

  /// 本地独有提交数（远端没有）。
  final int localOnly;

  final String remoteCommit;
  final String localCommit;
  final bool localDirty;
  final bool? remoteDirty;
  final String? branch;
  final DateTime? builtAt;
  final DateTime checkedAt;

  bool get isSynced => status == VersionStatus.synced;

  /// 一行差异摘要：计数类状态给出「远端独有 N · 本地独有 M」。
  String get countSummary {
    if (status == null) {
      return '';
    }
    return switch (status!) {
      VersionStatus.synced || VersionStatus.remoteNotInLocal => '',
      _ => '远端独有 $remoteOnly · 本地独有 $localOnly',
    };
  }
}

/// 纯函数：把一次对比结果归纳成列表徽标用的状态。
RemoteDeployState resolveRemoteDeployState(VersionCheck result) {
  if (!result.succeeded) {
    return result.notDeployed
        ? RemoteDeployState.notDeployed
        : RemoteDeployState.failed;
  }
  return switch (result.status ?? VersionStatus.remoteNotInLocal) {
    VersionStatus.synced => RemoteDeployState.synced,
    VersionStatus.localAhead => RemoteDeployState.localAhead,
    VersionStatus.localBehind => RemoteDeployState.localBehind,
    VersionStatus.diverged => RemoteDeployState.diverged,
    VersionStatus.remoteNotInLocal => RemoteDeployState.remoteNotInLocal,
  };
}

/// 纯函数：根据归一化后的输入判定对齐状态。
///
/// 不碰 IO，便于单测覆盖相等 / 超前 / 落后 / 分叉 / 远端不可解析。
VersionStatus resolveVersionStatus({
  required bool commitsEqual,
  required bool remoteResolvable,
  required int remoteOnly,
  required int localOnly,
}) {
  if (commitsEqual) {
    return VersionStatus.synced;
  }
  if (!remoteResolvable) {
    return VersionStatus.remoteNotInLocal;
  }
  final remoteAhead = remoteOnly > 0;
  final localAhead = localOnly > 0;
  if (remoteAhead && localAhead) {
    return VersionStatus.diverged;
  }
  if (remoteAhead) {
    return VersionStatus.localBehind;
  }
  if (localAhead) {
    return VersionStatus.localAhead;
  }
  // 计数都为 0 却不相等：极少见（如浅克隆），按分叉保守处理。
  return VersionStatus.diverged;
}
