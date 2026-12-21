/// 单个平台目标的检查状态。
enum RemoteArtifactTargetState {
  unknown(label: '待确认'),
  noRun(label: '未构建'),
  building(label: '构建中'),
  ready(label: '已构建'),
  missing(label: '缺少产物'),
  expired(label: '产物已过期'),
  failed(label: '构建失败');

  const RemoteArtifactTargetState({required this.label});

  final String label;
}

/// 列表徽标用的汇总状态。
///
/// [unavailable] 表示网络、鉴权、限流等导致没查成，不能当成「没有产物」；
/// [missing] 才表示确实没有这个本地提交对应的运行。
enum RemoteArtifactState {
  notConfigured(label: '未配置'),
  checking(label: '检查中'),
  ready(label: '产物齐全'),
  partial(label: '产物不全'),
  building(label: '构建中'),
  failed(label: '构建失败'),
  missing(label: '未构建'),
  unavailable(label: '检查失败');

  const RemoteArtifactState({required this.label});

  final String label;
}

/// 一次 GitHub Actions 运行的精简信息。
class RemoteArtifactRun {
  const RemoteArtifactRun({
    required this.id,
    required this.url,
    required this.status,
    required this.conclusion,
    this.event = '',
    this.branch = '',
    this.createdAt,
  });

  final String id;
  final String url;
  final String status;
  final String conclusion;
  final String event;
  final String branch;
  final DateTime? createdAt;

  bool get isCompleted => status == 'completed';

  String get statusLabel {
    if (status != 'completed') {
      return switch (status) {
        'queued' || 'waiting' || 'requested' || 'pending' => '排队中',
        'in_progress' => '运行中',
        _ => status.isEmpty ? '未知' : status,
      };
    }
    return switch (conclusion) {
      'success' => '成功',
      'failure' => '失败',
      'cancelled' => '已取消',
      'skipped' => '已跳过',
      'timed_out' => '超时',
      'neutral' => '中性',
      'action_required' => '需要处理',
      'startup_failure' => '启动失败',
      'stale' => '已过期',
      _ => conclusion.isEmpty ? '已结束' : conclusion,
    };
  }
}

/// 一个平台目标的实际产物情况。
class RemoteArtifactTargetResult {
  const RemoteArtifactTargetResult({
    required this.platform,
    required this.artifact,
    required this.state,
    this.sizeBytes = 0,
    this.createdAt,
  });

  final String platform;
  final String artifact;
  final RemoteArtifactTargetState state;
  final int sizeBytes;
  final DateTime? createdAt;
}

/// 一次「本地 HEAD 在 GitHub 上有没有对应产物」的检查结果。
class RemoteArtifactCheck {
  const RemoteArtifactCheck._({
    required this.succeeded,
    required this.checkedAt,
    this.error,
    this.sourceKey = '',
    this.headCommit = '',
    this.repo = '',
    this.workflow = '',
    this.run,
    this.targets = const [],
  });

  factory RemoteArtifactCheck.success({
    required String sourceKey,
    required String headCommit,
    required String repo,
    required String workflow,
    RemoteArtifactRun? run,
    List<RemoteArtifactTargetResult> targets = const [],
    DateTime? checkedAt,
  }) {
    return RemoteArtifactCheck._(
      succeeded: true,
      checkedAt: checkedAt ?? DateTime.now(),
      sourceKey: sourceKey,
      headCommit: headCommit,
      repo: repo,
      workflow: workflow,
      run: run,
      targets: List.unmodifiable(targets),
    );
  }

  factory RemoteArtifactCheck.failure({
    required String error,
    String sourceKey = '',
    String headCommit = '',
    String repo = '',
    String workflow = '',
    DateTime? checkedAt,
  }) {
    return RemoteArtifactCheck._(
      succeeded: false,
      error: error,
      sourceKey: sourceKey,
      headCommit: headCommit,
      repo: repo,
      workflow: workflow,
      checkedAt: checkedAt ?? DateTime.now(),
    );
  }

  final bool succeeded;
  final String? error;

  /// 检查完成时间；列表页的短 TTL 缓存据此判断是否还需要重新查询。
  final DateTime checkedAt;

  /// 发起检查时的 `ArtifactsLifecycle.cacheKey`，用于发现清单已经变化。
  final String sourceKey;

  /// 检查依据的本地 HEAD。
  final String headCommit;

  final String repo;
  final String workflow;

  /// 匹配到的最新一次运行；没有运行时为 null。
  final RemoteArtifactRun? run;

  final List<RemoteArtifactTargetResult> targets;

  int get readyCount => targets
      .where((target) => target.state == RemoteArtifactTargetState.ready)
      .length;

  int get totalCount => targets.length;

  String get shortHeadCommit =>
      headCommit.length > 7 ? headCommit.substring(0, 7) : headCommit;

  bool get isBuilding => targets.any(
    (target) => target.state == RemoteArtifactTargetState.building,
  );

  RemoteArtifactState get state {
    if (!succeeded || targets.isEmpty) {
      return RemoteArtifactState.unavailable;
    }
    if (targets.any(
      (target) => target.state == RemoteArtifactTargetState.failed,
    )) {
      return RemoteArtifactState.failed;
    }
    if (isBuilding) {
      return RemoteArtifactState.building;
    }
    if (targets.every(
      (target) => target.state == RemoteArtifactTargetState.ready,
    )) {
      return RemoteArtifactState.ready;
    }
    if (targets.every(
      (target) => target.state == RemoteArtifactTargetState.noRun,
    )) {
      return RemoteArtifactState.missing;
    }
    return RemoteArtifactState.partial;
  }
}
