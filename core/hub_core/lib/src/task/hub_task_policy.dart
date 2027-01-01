import 'dart:convert';

/// 清洗消息附件元数据（与 Room `parseMessageAttachments` 同口径）：
/// 白名单字段 `id/name/size/contentType/url`，丢弃非法项，最多保留 10 条；
/// `url` 仅接受 `hub://attachment/<id>` 或 `http(s)://`。
List<Map<String, dynamic>> sanitizeMessageAttachments(Object? raw) {
  if (raw is! List) {
    return const <Map<String, dynamic>>[];
  }
  final result = <Map<String, dynamic>>[];
  for (final item in raw) {
    if (result.length >= 10) {
      break;
    }
    if (item is! Map) {
      continue;
    }
    final map = Map<String, dynamic>.from(item);
    final rawId = map['id'];
    final id = rawId is String ? rawId.trim() : '';
    if (id.isEmpty) {
      continue;
    }
    final rawUrl = map['url'];
    final url = rawUrl is String ? rawUrl.trim() : '';
    if (!_isAllowedAttachmentUrl(url)) {
      continue;
    }
    final rawName = map['name'];
    final name = rawName is String ? rawName.trim() : '';
    final rawContentType = map['contentType'];
    final contentType = rawContentType is String ? rawContentType.trim() : '';
    final rawSize = map['size'];
    final size = rawSize is num && rawSize >= 0 ? rawSize.toInt() : 0;
    result.add(<String, dynamic>{
      'id': id,
      'name': name,
      'size': size,
      'contentType': contentType,
      'url': url,
    });
  }
  return result;
}

bool _isAllowedAttachmentUrl(String url) {
  if (url.isEmpty) {
    return false;
  }
  if (url.startsWith('hub://attachment/') &&
      url.length > 'hub://attachment/'.length) {
    return true;
  }
  final uri = Uri.tryParse(url);
  if (uri == null) {
    return false;
  }
  return (uri.scheme == 'http' || uri.scheme == 'https') && uri.host.isNotEmpty;
}

/// 设备助手的审批模式（与旧云端 `normalizeApprovalMode` 同一口径）。
enum HubTaskApprovalMode { confirm, auto, trust }

HubTaskApprovalMode parseHubTaskApprovalMode(Object? raw) {
  return switch (raw) {
    'auto' => HubTaskApprovalMode.auto,
    'trust' => HubTaskApprovalMode.trust,
    _ => HubTaskApprovalMode.confirm,
  };
}

String hubTaskApprovalModeName(HubTaskApprovalMode mode) => switch (mode) {
  HubTaskApprovalMode.confirm => 'confirm',
  HubTaskApprovalMode.auto => 'auto',
  HubTaskApprovalMode.trust => 'trust',
};

/// 主终端复核器对一次任务给出的结论（缺字段按空串处理）。
class HubTaskReview {
  const HubTaskReview({
    this.verdict = '',
    this.risk = '',
    this.grade = '',
    this.reason = '',
  });

  /// `approve` / `confirm` / `reject` / ''。
  final String verdict;

  /// `low` / `medium` / `high` / ''。
  final String risk;

  /// `L0` / `L1` / `L2` / `L3` / ''。
  final String grade;
  final String reason;

  factory HubTaskReview.fromFrame(Map<String, dynamic> frame) {
    final rawVerdict = frame['verdict'];
    final verdict = switch (rawVerdict) {
      'approve' || 'confirm' || 'reject' => rawVerdict as String,
      _ => '',
    };
    final rawRisk = frame['risk'];
    final risk = switch (rawRisk) {
      'low' || 'medium' || 'high' => rawRisk as String,
      _ => '',
    };
    final rawGrade = frame['grade'];
    final grade = switch (rawGrade) {
      'L0' || 'L1' || 'L2' || 'L3' => rawGrade as String,
      _ => '',
    };
    final rawReason = frame['reason'];
    var reason = rawReason is String ? rawReason.trim() : '';
    if (reason.length > 300) {
      reason = reason.substring(0, 300);
    }
    return HubTaskReview(
      verdict: verdict,
      risk: risk,
      grade: grade,
      reason: reason,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'verdict': verdict,
    'risk': risk,
    'grade': grade,
    'reason': reason,
  };
}

/// 一次派发/步骤的审批判定结果。
class HubTaskApprovalDecision {
  const HubTaskApprovalDecision({
    required this.needsApproval,
    required this.approval,
    required this.readOnly,
    required this.isWrite,
    required this.mode,
  });

  final bool needsApproval;

  /// `user` / `llm` / `trusted` / ''。
  final String approval;

  /// 有效只读（`runtime.run` 以 `args.mode` 为准）。
  final bool readOnly;

  /// 能力表里是否声明为写动作（`bot.writeCapabilities` 命中）。
  final bool isWrite;

  final HubTaskApprovalMode mode;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'needsApproval': needsApproval,
    'approval': approval,
    'readOnly': readOnly,
    'isWrite': isWrite,
    'mode': hubTaskApprovalModeName(mode),
  };
}

/// Hub Task Engine 的本地审批规则（纯 Dart 单一实现，替代云端
/// `decideTaskApproval` / 派发审批分支 / `taskTtlFor` / `reviewOf` 的复制）。
///
/// 硬规则（与原服务端一致，主终端中心化不削弱）：
/// - `trust`：直接放行（`trusted`）；
/// - `confirm`：写操作需要用户确认（`user`）；解析/步骤路径一律转人工；
/// - `auto`：只读动作复核 `approve` 即可放行；写操作必须名额显式允许
///   `allowWriteAuto`，`runtime.run` 还要满足 dry-run 等级（L2 需 `allowMediumAuto`），
///   `runtime.shell` 风险为 `high` 时转人工；缺 verdict / 复核失败一律转人工；
/// - `userConfirmed` 只对白名单动作（应用安装/更新/卸载、deskflow 控制）生效。
class HubTaskPolicy {
  HubTaskPolicy._();

  static const int maxArgsJsonLength = 4000;
  static const int maxScriptLength = 65536;

  static const Duration readTaskTtl = Duration(hours: 24);
  static const Duration writeTaskTtl = Duration(minutes: 5);
  static const Duration runtimeTaskTtl = Duration(hours: 1);
  static const Duration appManageTaskTtl = Duration(minutes: 30);
  static const Duration appInvokeTaskTtl = Duration(minutes: 30);

  /// 派发前审批卡有效期。
  static const Duration approvalTtl = Duration(minutes: 10);

  /// 目标设备发起的写确认卡有效期。
  static const Duration confirmTtl = Duration(minutes: 10);

  static const Set<String> appManageActions = <String>{
    'app.install',
    'app.update',
    'app.uninstall',
  };

  static HubTaskApprovalDecision decideParse({
    required HubTaskApprovalMode mode,
    required Set<String> writeCapabilities,
    required String actionId,
    required Map<String, dynamic> args,
    required String script,
    required HubTaskReview review,
    bool allowWriteAuto = false,
    bool allowMediumAuto = false,
  }) {
    final readOnly = isEffectivelyReadOnly(
      writeCapabilities: writeCapabilities,
      actionId: actionId,
      args: args,
    );
    final isWrite = writeCapabilities.contains(actionId);
    if (mode == HubTaskApprovalMode.trust) {
      return HubTaskApprovalDecision(
        needsApproval: false,
        approval: 'trusted',
        readOnly: readOnly,
        isWrite: isWrite,
        mode: mode,
      );
    }
    if (mode == HubTaskApprovalMode.confirm) {
      return HubTaskApprovalDecision(
        needsApproval: true,
        approval: 'user',
        readOnly: readOnly,
        isWrite: isWrite,
        mode: mode,
      );
    }
    final autoOk = _autoOk(
      actionId: actionId,
      readOnly: readOnly,
      review: review,
      allowWriteAuto: allowWriteAuto,
      allowMediumAuto: allowMediumAuto,
    );
    return HubTaskApprovalDecision(
      needsApproval: !autoOk,
      approval: autoOk ? 'llm' : 'user',
      readOnly: readOnly,
      isWrite: isWrite,
      mode: mode,
    );
  }

  static HubTaskApprovalDecision decideDispatch({
    required HubTaskApprovalMode mode,
    required Set<String> writeCapabilities,
    required String actionId,
    required Map<String, dynamic> args,
    required String script,
    required HubTaskReview review,
    bool allowWriteAuto = false,
    bool allowMediumAuto = false,
    Object? userConfirmed,
  }) {
    final readOnly = isEffectivelyReadOnly(
      writeCapabilities: writeCapabilities,
      actionId: actionId,
      args: args,
    );
    final isWrite = writeCapabilities.contains(actionId);
    if (_isUserConfirmedBypass(actionId, args, userConfirmed)) {
      return HubTaskApprovalDecision(
        needsApproval: false,
        approval: 'user',
        readOnly: readOnly,
        isWrite: isWrite,
        mode: mode,
      );
    }
    if (mode == HubTaskApprovalMode.trust) {
      return HubTaskApprovalDecision(
        needsApproval: false,
        approval: 'trusted',
        readOnly: readOnly,
        isWrite: isWrite,
        mode: mode,
      );
    }
    if (mode == HubTaskApprovalMode.confirm) {
      return HubTaskApprovalDecision(
        needsApproval: isWrite,
        approval: isWrite ? 'user' : 'trusted',
        readOnly: readOnly,
        isWrite: isWrite,
        mode: mode,
      );
    }
    if (readOnly) {
      return HubTaskApprovalDecision(
        needsApproval: false,
        approval: 'trusted',
        readOnly: true,
        isWrite: isWrite,
        mode: mode,
      );
    }
    final autoOk = _autoOk(
      actionId: actionId,
      readOnly: readOnly,
      review: review,
      allowWriteAuto: allowWriteAuto,
      allowMediumAuto: allowMediumAuto,
    );
    return HubTaskApprovalDecision(
      needsApproval: !autoOk,
      approval: autoOk ? 'llm' : 'user',
      readOnly: readOnly,
      isWrite: isWrite,
      mode: mode,
    );
  }

  static bool _autoOk({
    required String actionId,
    required bool readOnly,
    required HubTaskReview review,
    required bool allowWriteAuto,
    required bool allowMediumAuto,
  }) {
    final gradeOk =
        actionId != 'runtime.run' ||
        gradeAllowsAuto(review.grade, allowMediumAuto);
    final shellRiskOk = actionId != 'runtime.shell' || review.risk != 'high';
    return review.verdict == 'approve' &&
        shellRiskOk &&
        (readOnly || (allowWriteAuto && gradeOk));
  }

  /// 动作是否只读：`runtime.run` 以脚本模式为准（`mode=write` 才算写，
  /// 缺省 `read`）；其余动作看能力表是否声明为写。
  static bool isEffectivelyReadOnly({
    required Set<String> writeCapabilities,
    required String actionId,
    required Map<String, dynamic> args,
  }) {
    if (actionId == 'runtime.run') {
      final rawMode = args['mode'];
      final mode = rawMode is String ? rawMode.trim().toLowerCase() : 'read';
      return mode != 'write';
    }
    return !writeCapabilities.contains(actionId);
  }

  /// `runtime.run` 的 dry-run 等级是否允许自动放行：L0/L1 总是允许，L2 需名额开启。
  static bool gradeAllowsAuto(String grade, bool allowMedium) {
    if (grade == 'L0' || grade == 'L1') {
      return true;
    }
    return grade == 'L2' && allowMedium;
  }

  static bool isAppManageAction(String actionId) =>
      appManageActions.contains(actionId);

  static bool isDeskflowUserConfirmed({
    required String actionId,
    required Map<String, dynamic> args,
    required Object? userConfirmed,
  }) {
    if (userConfirmed != true || actionId != 'app.invoke') {
      return false;
    }
    final app = args['app'];
    final action = args['action'];
    return app is String &&
        app.trim() == 'deskflow' &&
        action is String &&
        action.trim() == 'deskflow.client';
  }

  static bool _isUserConfirmedBypass(
    String actionId,
    Map<String, dynamic> args,
    Object? userConfirmed,
  ) {
    if (userConfirmed != true) {
      return false;
    }
    return isAppManageAction(actionId) ||
        isDeskflowUserConfirmed(
          actionId: actionId,
          args: args,
          userConfirmed: userConfirmed,
        );
  }

  /// 任务 TTL（毫秒）：运行时 60 分钟、应用管理/调用 30 分钟、普通写 5 分钟、
  /// 只读 24 小时。
  static int taskTtlMs({required String actionId, required bool isWrite}) {
    if (actionId == 'runtime.run' || actionId == 'runtime.check') {
      return runtimeTaskTtl.inMilliseconds;
    }
    if (isAppManageAction(actionId) || actionId == 'app.invoke') {
      return appManageTaskTtl.inMilliseconds;
    }
    return isWrite ? writeTaskTtl.inMilliseconds : readTaskTtl.inMilliseconds;
  }

  /// `app.invoke` 参数最小校验：`app` / `action` 非空，内层 `args` 若提供须为对象。
  static String? invokeArgsError(Map<String, dynamic> args) {
    final app = args['app'];
    if (app is! String || app.trim().isEmpty) {
      return '缺少应用标识 app';
    }
    final action = args['action'];
    if (action is! String || action.trim().isEmpty) {
      return '缺少应用动作 action';
    }
    final inner = args['args'];
    if (inner != null && inner is! Map) {
      return '应用调用参数 args 必须是对象';
    }
    return null;
  }

  /// 参数 JSON 序列化超限时返回错误文案（派发/解析共用不同前缀由调用方决定）。
  static String? argsSizeError(Map<String, dynamic> args) {
    if (jsonEncode(args).length > maxArgsJsonLength) {
      return '任务参数过大';
    }
    return null;
  }

  static String? scriptSizeError(String script) {
    if (script.length > maxScriptLength) {
      return '运行时脚本超过 64 KB';
    }
    return null;
  }

  /// 复核器判 `reject` 时 `auto` 模式的拒绝文案。
  static String reviewRejectedMessage({
    required String botName,
    required HubTaskReview review,
    String fallback = '主终端 LLM 拒绝了这次派发',
  }) {
    final base = botName.trim().isEmpty ? fallback : '$botName：$fallback';
    if (review.reason.isEmpty) {
      return base;
    }
    return '$base（${review.reason}）';
  }

  /// 生成审批卡上的原因摘要（与原服务端一致）。
  static String approvalReason({
    required HubTaskReview review,
    required bool readOnly,
    required bool allowWriteAuto,
  }) {
    final parts = <String>[
      review.reason,
      if (review.risk.isNotEmpty) '风险 ${review.risk}',
      if (!readOnly && !allowWriteAuto) '名额未允许自动批准写操作',
    ];
    return parts.where((part) => part.isNotEmpty).join('；');
  }
}
