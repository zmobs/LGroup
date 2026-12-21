/// 能力的内部命名空间：按来源区分可用性与信任级别。
enum CapabilityNamespace {
  os('os'),
  builtin('builtin'),
  app('app'),
  plugin('plugin'),
  native('native'),
  sandbox('sandbox'),

  /// 主终端代理执行的数据查询（保险箱 / 日记 / 曲库 / 资料库）。
  data('data'),

  /// 运行时与工程（QuickJS sidecar、路径 jail、改动快照、回滚）。
  runtime('runtime'),

  /// 设备自述与本地状态（任务流、运行状态、指标）。
  device('device'),

  /// 终端专属能力包，id 形如 `terminal.<pack_id>.<action>`。
  terminal('terminal');

  const CapabilityNamespace(this.wire);

  final String wire;

  static CapabilityNamespace? tryParse(String value) {
    for (final namespace in values) {
      if (namespace.wire == value) {
        return namespace;
      }
    }
    return null;
  }

  /// 从能力 id 的首段推断命名空间；推断不出时返回 null。
  static CapabilityNamespace? fromId(String id) {
    final dot = id.indexOf('.');
    if (dot <= 0) {
      return null;
    }
    return tryParse(id.substring(0, dot));
  }
}

/// 能力适用的一级终端角色：能力手册「平台兼容性」的第一维。
///
/// 第二维是 [CapabilitySpec.platforms]（Windows / macOS / Linux 等具体平台）。
/// 两者正交：一个能力可在某个角色上可用，但受该角色的具体平台限制。
///
/// - [primary] 主终端（Flutter 桌面端，持有保险箱/日记等本机数据）；
/// - [satellite] 分身（无头 agent，跑在 macOS / Linux 等宿主上）。
///
/// 空集合表示「两端通用」，是缺省值，避免给存量能力逐个补标注。
enum CapabilityHostRole {
  primary('primary'),
  satellite('satellite');

  const CapabilityHostRole(this.wire);

  final String wire;

  String get label => switch (this) {
    CapabilityHostRole.primary => '主终端',
    CapabilityHostRole.satellite => '分身',
  };

  static CapabilityHostRole? tryParse(String? value) {
    for (final role in values) {
      if (role.wire == value) return role;
    }
    return null;
  }
}

/// 能力手册的三层分类：把命名空间按「抽象层级 / 开放程度」归并，便于浏览。
///
/// 这是展示维度，不改 [CapabilityNamespace]（后者是派发与信任的真实来源），
/// 因此无需给每条能力加字段，也不影响目录哈希。映射见 [CapabilityTier.of]。
enum CapabilityTier {
  /// 封装好的系统 API：`os.*`。开箱即用、审批可控的系统操作。
  systemApi('systemApi'),

  /// DoBuilder 环境能力：`builtin` / `app` / `data` / `runtime` / `device` / `terminal`。
  /// 读写 DoBuilder 自身的数据与运行时，依赖本机环境。
  builderEnv('builderEnv'),

  /// 更开放的调用系统 API：`native` / `sandbox` / `plugin`。
  /// 直接打通原生库、脚本沙盒或第三方插件，开放度与风险最高。
  openApi('openApi');

  const CapabilityTier(this.wire);

  final String wire;

  String get label => switch (this) {
    CapabilityTier.systemApi => '系统 API',
    CapabilityTier.builderEnv => '环境能力',
    CapabilityTier.openApi => '开放调用',
  };

  String get description => switch (this) {
    CapabilityTier.systemApi => '封装好的系统 API，开箱即用',
    CapabilityTier.builderEnv => 'DoBuilder 数据与运行环境能力',
    CapabilityTier.openApi => '原生、沙盒与插件等开放调用',
  };

  /// 命名空间 → 展示分类。新增命名空间时这里必须显式补分支（default 会兜底）。
  static CapabilityTier of(CapabilityNamespace namespace) =>
      switch (namespace) {
        CapabilityNamespace.os => CapabilityTier.systemApi,
        CapabilityNamespace.builtin ||
        CapabilityNamespace.app ||
        CapabilityNamespace.data ||
        CapabilityNamespace.runtime ||
        CapabilityNamespace.device ||
        CapabilityNamespace.terminal => CapabilityTier.builderEnv,
        CapabilityNamespace.native ||
        CapabilityNamespace.sandbox ||
        CapabilityNamespace.plugin => CapabilityTier.openApi,
      };

  static CapabilityTier? tryParse(String? value) {
    for (final tier in values) {
      if (tier.wire == value) return tier;
    }
    return null;
  }
}

/// 能力的执行位置：决定派发、审批与离线语义。
enum CapabilityExecution {
  /// 当前设备执行。
  local('local'),

  /// RuntimeEngine + sidecar 执行，依赖工作区与路径 jail。
  runtime('runtime'),

  /// 转发到主终端执行（设备只上报代理能力）。
  owner('owner');

  const CapabilityExecution(this.wire);

  final String wire;

  static CapabilityExecution? tryParse(String value) {
    for (final execution in values) {
      if (execution.wire == value) return execution;
    }
    return null;
  }
}

/// 能力来源的信任级别；第三方插件默认不进脚本。
enum CapabilityTrust {
  system('system'),
  firstParty('firstParty'),
  thirdParty('thirdParty');

  const CapabilityTrust(this.wire);

  final String wire;

  static CapabilityTrust? tryParse(String? value) {
    for (final trust in values) {
      if (trust.wire == value) return trust;
    }
    return null;
  }
}

/// 能力风险级别。
enum CapabilityRisk {
  standard('standard'),
  sensitive('sensitive'),
  destructive('destructive');

  const CapabilityRisk(this.wire);

  final String wire;

  static CapabilityRisk? tryParse(String? value) {
    for (final risk in values) {
      if (risk.wire == value) return risk;
    }
    return null;
  }
}

/// 能力的暴露面；逐项声明，不再用一个 scriptable 布尔。
enum CapabilityExposure {
  cli('cli'),
  script('script'),
  remote('remote'),
  ui('ui');

  const CapabilityExposure(this.wire);

  final String wire;

  static CapabilityExposure? tryParse(String value) {
    for (final exposure in values) {
      if (exposure.wire == value) {
        return exposure;
      }
    }
    return null;
  }
}

/// 审批方式；写/破坏性能力不能是 [none]。
enum ApprovalPolicy {
  none('none'),
  local('local'),
  server('server'),

  /// 只校验「调用方带了令牌」，令牌内容由签发方核对（宿主自己实现）。
  token('token'),
  localOrServer('localOrServer');

  const ApprovalPolicy(this.wire);

  final String wire;

  bool get requiresApproval => this != ApprovalPolicy.none;

  static ApprovalPolicy? tryParse(String? value) {
    for (final policy in values) {
      if (policy.wire == value) return policy;
    }
    return null;
  }
}

/// 统一结果码；调用方按 [CapabilityResult.code] 做重试/提示分流。
abstract final class CapabilityErrorCodes {
  static const String ok = 'ok';
  static const String invalidArguments = 'invalid_arguments';
  static const String unknownCapability = 'unknown_capability';
  static const String unsupportedPlatform = 'unsupported_platform';
  static const String notInstalled = 'not_installed';
  static const String notFound = 'not_found';
  static const String incompatible = 'incompatible';
  static const String permissionMissing = 'permission_missing';
  static const String noDesktopSession = 'no_desktop_session';
  static const String disabledByPolicy = 'disabled_by_policy';
  static const String daemonRequired = 'daemon_required';
  static const String confirmationRequired = 'confirmation_required';
  static const String denied = 'denied';
  static const String timeout = 'timeout';
  static const String failed = 'failed';

  /// 有状态能力必须通过会话入口调用，不能一次性 `cap invoke`。
  static const String sessionRequired = 'session_required';

  /// 会话 id 不存在（已结束并回收，或不是本终端启动的）。
  static const String unknownSession = 'unknown_session';

  /// 能力声明了有状态，但没有实现会话钩子。
  static const String notImplemented = 'not_implemented';

  /// owner 执行的能力需要主终端在线。
  static const String ownerOffline = 'owner_offline';

  /// 主终端在线，但当前调用方没有获得数据查询授权。
  static const String ownerUnauthorized = 'owner_unauthorized';

  /// 终端专属能力包未声明或未加载。
  static const String packMissing = 'pack_missing';

  /// 终端专属能力包存在，但与当前终端版本/平台不兼容。
  static const String packIncompatible = 'pack_incompatible';

  /// 动态绑定（动作清单 / 参数收窄）超过大小上限。
  static const String dynamicTooLarge = 'dynamic_too_large';
}

/// 一条能力示例；CLI / 脚本示例必须可直接复制。
class CapabilityExample {
  const CapabilityExample({
    required this.title,
    this.args = const <String, dynamic>{},
    this.cli,
    this.script,
    this.note,
  });

  final String title;
  final Map<String, dynamic> args;
  final String? cli;
  final String? script;
  final String? note;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'title': title,
    'args': args,
    if (cli != null) 'cli': cli,
    if (script != null) 'script': script,
    if (note != null) 'note': note,
  };

  /// 从控制面 / 文档 JSON 还原；未知字段忽略。
  factory CapabilityExample.fromJson(Map<String, dynamic> json) {
    final rawArgs = json['args'];
    return CapabilityExample(
      title: '${json['title'] ?? ''}',
      args: rawArgs is Map
          ? <String, dynamic>{
              for (final entry in rawArgs.entries) '${entry.key}': entry.value,
            }
          : const <String, dynamic>{},
      cli: json['cli'] is String ? json['cli'] as String : null,
      script: json['script'] is String ? json['script'] as String : null,
      note: json['note'] is String ? json['note'] as String : null,
    );
  }
}

/// 运行期可用性：不可用时必须带原因，能修就带修复建议。
class CapabilityAvailability {
  const CapabilityAvailability.available()
    : available = true,
      reason = CapabilityErrorCodes.ok,
      hint = null;

  const CapabilityAvailability.unavailable(this.reason, {this.hint})
    : available = false;

  final bool available;
  final String reason;
  final String? hint;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'available': available,
    'reason': reason,
    if (hint != null) 'hint': hint,
  };

  /// 从控制面返回的可用性 JSON 还原。
  factory CapabilityAvailability.fromJson(Map<String, dynamic> json) {
    if (json['available'] == true) {
      return const CapabilityAvailability.available();
    }
    final hint = json['hint'];
    return CapabilityAvailability.unavailable(
      '${json['reason'] ?? CapabilityErrorCodes.failed}',
      hint: hint is String && hint.isNotEmpty ? hint : null,
    );
  }
}

/// 一次能力调用的上下文。
class CapabilityContext {
  const CapabilityContext({
    required this.platform,
    this.mode = 'write',
    this.exposure = CapabilityExposure.cli,
    this.requestId,
    this.confirmed = false,
    this.metadata = const <String, Object?>{},
  });

  final String platform;

  /// `read` / `write` / `dryrun` / `check`。
  final String mode;

  final CapabilityExposure exposure;
  final String? requestId;

  /// 调用方是否已经完成本机/服务端确认。
  ///
  /// 只写入交给执行器的上下文，`CapabilityHost.invoke` 的门禁看的是它自己的
  /// `confirmed` 参数；两者不要混用。
  final bool confirmed;
  final Map<String, Object?> metadata;

  bool get isReadOnly => mode == 'read' || mode == 'check';
}

/// 统一返回结构。
class CapabilityResult {
  const CapabilityResult({
    required this.ok,
    required this.code,
    this.message = '',
    this.data,
    this.meta = const <String, Object?>{},
  });

  const CapabilityResult.ok({
    this.message = '',
    this.data,
    this.meta = const <String, Object?>{},
  }) : ok = true,
       code = CapabilityErrorCodes.ok;

  const CapabilityResult.failure(
    this.code, {
    this.message = '',
    this.data,
    this.meta = const <String, Object?>{},
  }) : ok = false;

  final bool ok;
  final String code;
  final String message;
  final Object? data;
  final Map<String, Object?> meta;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'ok': ok,
    'code': code,
    if (message.isNotEmpty) 'message': message,
    if (data != null) 'data': data,
    if (meta.isNotEmpty) 'meta': meta,
  };

  factory CapabilityResult.fromJson(Map<String, dynamic> json) {
    final data = json['data'];
    final meta = json['meta'];
    return CapabilityResult(
      ok: json['ok'] == true,
      code: '${json['code'] ?? CapabilityErrorCodes.failed}',
      message: '${json['message'] ?? ''}',
      data: data,
      meta: meta is Map
          ? <String, Object?>{
              for (final entry in meta.entries) '${entry.key}': entry.value,
            }
          : const <String, Object?>{},
    );
  }
}

/// 能力策略：本机开关、暴露面与信任相关限制。
class CapabilityPolicy {
  const CapabilityPolicy({
    this.enabled = const <String, bool>{},
    this.allowNativeRemote = false,
    this.allowThirdPartyScript = false,
  });

  /// 按能力 id 开关；缺省开启。
  final Map<String, bool> enabled;

  /// `native.*` 默认只进 cli / ui；remote 要显式白名单。
  final bool allowNativeRemote;

  /// `plugin.*` 的写动作默认不进脚本。
  final bool allowThirdPartyScript;

  bool isEnabled(String id) => enabled[id] ?? true;
}

/// 运行环境：可用性判定的输入。
class CapabilityEnvironment {
  const CapabilityEnvironment({
    this.platform = 'unknown',
    this.role = '',
    this.installedApps = const <String>{},
    this.installedPlugins = const <String>{},
    this.pluginVersions = const <String, String>{},
    this.permissions = const <String>{},
    this.desktopSession = false,
    this.daemonPresent = false,
    this.policy = const CapabilityPolicy(),
    this.terminalLabel,
    this.agentVersion = '',
    this.mode = 'embedded',
    this.capabilityPacks,
    this.terminalKind = '',
    this.ownerOnline = false,
  });

  final String platform;

  /// 终端角色：`primary` / `satellite`；空串表示调用方没有角色上下文。
  ///
  /// 插件动作按角色声明兼容性：带兼容性声明的受限动作在角色不匹配（含空串）
  /// 时判为不可用，判定见 `resolveWithPluginCompatibility`。
  final String role;
  final Set<String> installedApps;
  final Set<String> installedPlugins;
  final Map<String, String> pluginVersions;

  /// 已授予的系统权限（screen-recording / accessibility / ...）。
  final Set<String> permissions;
  final bool desktopSession;
  final bool daemonPresent;
  final CapabilityPolicy policy;

  final String? terminalLabel;
  final String agentVersion;

  /// 运行模式：`daemon` / `embedded` / `catalog`。
  ///
  /// `catalog` 是静态目录（文档导出 / 能力清单）：不探测本机权限与桌面会话，
  /// 也不因为没跑 daemon 就把有状态能力标灰。
  final String mode;

  /// 当前终端已声明的终端能力包 id。
  ///
  /// `null` 表示「不校验」——本机宿主注册了什么包就是什么包；
  /// 非空集合用于「在主终端查看另一台终端」时判断 `terminal.*` 能力。
  final Set<String>? capabilityPacks;

  /// 终端形态（desktop / nas / mobile ...），供能力包做兼容性判断。
  final String terminalKind;

  /// 主终端是否在线；`execution: owner` 的能力据此判断可用性。
  final bool ownerOnline;
}
