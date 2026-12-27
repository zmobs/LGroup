import 'dart:convert';

import 'app_catalog.dart';
import 'app_definition.dart';
import 'app_invoke_spec.dart';
import 'managed_app.dart';

/// 设备能力投影的协议版本；`app.invoke` spec 的 `reportVersion` 字段。
const int kAppCapabilityReportVersion = 2;

/// 分身对某个应用「能否承接远程应用会话」的显式结论。
///
/// 主终端直接消费这份状态展示 `+` / 原因，不再从「动作在不在」反推。
enum AppReportStatus {
  /// 已安装、账号已启用、平台支持，且至少有一个动作满足全部会话资格。
  ready,

  /// 账号清单显式停用了该应用（缺省视为启用）。
  disabledByAccount,

  /// 本机探测未安装，且没有配置 executablePath。
  notInstalled,

  /// 应用目录不支持当前设备平台。
  unsupportedPlatform,

  /// 普通应用，不参与分身对话（非 `smart`）。
  notSmart,

  /// 已安装且已启用，但没有动作同时具备 instruction + 会话三标志。
  noSessionAction,
}

extension AppReportStatusWire on AppReportStatus {
  String get wire => switch (this) {
    AppReportStatus.ready => 'ready',
    AppReportStatus.disabledByAccount => 'disabledByAccount',
    AppReportStatus.notInstalled => 'notInstalled',
    AppReportStatus.unsupportedPlatform => 'unsupportedPlatform',
    AppReportStatus.notSmart => 'notSmart',
    AppReportStatus.noSessionAction => 'noSessionAction',
  };

  static AppReportStatus? tryParse(Object? raw) {
    final value = '${raw ?? ''}'.trim();
    for (final status in AppReportStatus.values) {
      if (status.wire == value) {
        return status;
      }
    }
    return null;
  }
}

/// 一条动作声明（随应用投影上报，供主终端表单与执行端校验共用）。
class AppActionReport {
  const AppActionReport({
    required this.id,
    this.label = '',
    this.description = '',
    this.parameters = const <String, dynamic>{},
    this.remoteSession = false,
    this.sessionResume = false,
    this.projectDirectory = false,
  });

  final String id;
  final String label;
  final String description;
  final Map<String, dynamic> parameters;
  final bool remoteSession;
  final bool sessionResume;
  final bool projectDirectory;

  /// 动作是否满足「远程应用会话」的全部资格。
  bool get isSessionEligible =>
      remoteSession &&
      sessionResume &&
      projectDirectory &&
      _requiresInstruction(parameters);

  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id,
    'label': label,
    'description': description,
    'parameters': parameters,
    if (remoteSession) 'remoteSession': true,
    if (sessionResume) 'sessionResume': true,
    if (projectDirectory) 'projectDirectory': true,
  };
}

/// 单个应用在设备上的投影：状态 + 原因 + 动作清单。
class AppReport {
  const AppReport({
    required this.appId,
    required this.name,
    required this.kind,
    required this.status,
    this.detail = '',
    this.installedPath = '',
    this.actions = const <AppActionReport>[],
  });

  final String appId;
  final String name;
  final AppKind kind;
  final AppReportStatus status;
  final String detail;
  final String installedPath;
  final List<AppActionReport> actions;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'appId': appId,
    'name': name,
    'kind': kind.wireName,
    'status': status.wire,
    if (detail.isNotEmpty) 'detail': detail,
    if (installedPath.isNotEmpty) 'installedPath': installedPath,
    'actions': <Map<String, dynamic>>[
      for (final action in actions) action.toJson(),
    ],
  };
}

/// 默认对话兜底引擎：不再伪装成 `apps` 里的智能应用。
class AppFallbackEngine {
  const AppFallbackEngine({
    this.appId = 'dialog',
    this.actionId = 'dialog.dispatch',
    this.label = '默认对话',
    this.description =
        '默认对话：按账号已启用的智能应用择优执行自然语言指令；'
        '未启用对话引擎时返回 noDialogEngine 与可选引擎清单。',
    this.parameters = const <String, dynamic>{},
  });

  final String appId;
  final String actionId;
  final String label;
  final String description;
  final Map<String, dynamic> parameters;

  AppActionReport get action => AppActionReport(
    id: actionId,
    label: label,
    description: description,
    parameters: parameters,
    remoteSession: true,
    sessionResume: true,
    projectDirectory: true,
  );

  Map<String, dynamic> toJson() => <String, dynamic>{
    'appId': appId,
    'actionId': actionId,
    'label': label,
    'description': description,
    'parameters': parameters,
    'enabled': true,
  };
}

/// 默认对话兜底引擎的动作定义（输出与旧实现完全一致）。
Map<String, dynamic> dialogDispatchParameters() => <String, dynamic>{
  'type': 'object',
  'properties': <String, dynamic>{
    'instruction': <String, dynamic>{
      'type': 'string',
      'description': '要执行的自然语言指令',
    },
    'engine': <String, dynamic>{
      'type': 'string',
      'description': '可选：指定智能应用 id',
    },
  },
  'required': <String>['instruction'],
};

AppFallbackEngine defaultFallbackEngine() =>
    AppFallbackEngine(parameters: dialogDispatchParameters());

/// 一台设备的应用投影清单：`app.invoke` spec 的 `apps` / `fallbackEngine` 内容。
class AppCapabilityReport {
  const AppCapabilityReport({
    required this.reportedAt,
    required this.apps,
    this.fallbackEngine,
    this.reportVersion = kAppCapabilityReportVersion,
  });

  final int reportVersion;
  final int reportedAt;
  final List<AppReport> apps;
  final AppFallbackEngine? fallbackEngine;

  /// 可调用的动作（默认对话兜底在最前，其次按应用目录顺序与动作顺序）。
  List<AppActionReport> get flatActions => <AppActionReport>[
    if (fallbackEngine != null) fallbackEngine!.action,
    for (final app in apps) ...app.actions,
  ];

  /// 满足远程应用会话资格的动作。
  List<AppActionReport> get sessionActions => <AppActionReport>[
    for (final app in apps)
      if (app.status == AppReportStatus.ready)
        for (final action in app.actions)
          if (action.isSessionEligible) action,
  ];

  bool get hasReadySessionApp =>
      apps.any((app) => app.status == AppReportStatus.ready) ||
      fallbackEngine != null;

  AppReport? appById(String appId) {
    final id = appId.trim();
    if (id.isEmpty) {
      return null;
    }
    for (final app in apps) {
      if (app.appId == id) {
        return app;
      }
    }
    return null;
  }

  /// 是否允许派发该动作：`ready` 应用的会话动作或默认对话兜底引擎。
  bool allowsDispatch(String appId, String actionId) {
    final id = appId.trim();
    final action = actionId.trim();
    if (id.isEmpty || action.isEmpty) {
      return false;
    }
    final fallback = fallbackEngine;
    if (fallback != null &&
        fallback.appId == id &&
        fallback.actionId == action) {
      return true;
    }
    final app = appById(id);
    if (app == null || app.status != AppReportStatus.ready) {
      return false;
    }
    return app.actions.any((item) => item.id == action);
  }

  /// 拼进 `app.invoke` spec 的层级字段。
  Map<String, dynamic> toSpecExtras() => <String, dynamic>{
    'reportVersion': reportVersion,
    'reportedAt': reportedAt,
    'apps': <Map<String, dynamic>>[for (final app in apps) app.toJson()],
    if (fallbackEngine != null) 'fallbackEngine': fallbackEngine!.toJson(),
  };

  Map<String, dynamic> toJson() => <String, dynamic>{...toSpecExtras()};
}

/// 异步探测安装态的完整生成器：逐个 `AppCatalog.detect`（含配置路径、
/// 目录声明路径、PATH 与 Windows 安装登记兜底）。
Future<AppCapabilityReport> buildAppCapabilityReport({
  required Iterable<ManagedApp> catalog,
  required String platform,
  Set<String>? disabledAppIds,
  bool dialogEnabled = true,
  Map<String, String> configuredPaths = const <String, String>{},
  DateTime? now,
}) async {
  final statuses = <String, AppInstallStatus>{};
  final platformKey = AppPlatforms.keyForWire(platform) ?? platform;
  for (final app in catalog) {
    statuses[app.id] = await AppCatalog.detect(
      app,
      platform: platformKey,
      configuredPath: configuredPaths[app.id],
    );
  }
  return buildAppCapabilityReportFromStatuses(
    catalog: catalog,
    platform: platform,
    disabledAppIds: disabledAppIds,
    dialogEnabled: dialogEnabled,
    installStatuses: statuses,
    now: now,
  );
}

/// 同步投影生成器：安装态由调用方提前探测好（worker / 主终端各自缓存）。
///
/// 未提供安装态的应用按已安装处理，避免“探测还没跑完就先灰掉”；真实状态由
/// 调用方在握手前刷新缓存。状态判定严格按 `unsupportedPlatform → notInstalled
/// → notSmart → disabledByAccount → noSessionAction → ready` 顺序短路。
AppCapabilityReport buildAppCapabilityReportFromStatuses({
  required Iterable<ManagedApp> catalog,
  required String platform,
  Set<String>? disabledAppIds,
  bool dialogEnabled = true,
  Map<String, AppInstallStatus> installStatuses =
      const <String, AppInstallStatus>{},
  DateTime? now,
}) {
  final platformKey = AppPlatforms.keyForWire(platform) ?? platform;
  final apps = <AppReport>[];
  for (final app in catalog) {
    final spec = platformKey.isEmpty ? null : app.specFor(platformKey);
    final supported =
        spec != null &&
        (platform.isEmpty || app.supportedPlatforms.contains(platform));
    final install = installStatuses[app.id];
    final installed = install?.installed ?? true;
    final kind = app.kind;
    final actions = <AppActionReport>[
      for (final invoke in app.invokes)
        AppActionReport(
          id: invoke.id,
          label: invoke.label,
          description: '${app.name} · ${invoke.label}：${invoke.description}',
          parameters: invoke.parameters,
          remoteSession: kind.supportsSatelliteDialog && invoke.remoteSession,
          sessionResume:
              kind.supportsSatelliteDialog && invoke.supportsSessionResume,
          projectDirectory:
              kind.supportsSatelliteDialog && invoke.supportsProjectDirectory,
        ),
    ];
    final AppReportStatus status;
    String detail = '';
    if (!supported || (install?.unsupported ?? false)) {
      status = AppReportStatus.unsupportedPlatform;
      detail = 'platform:${platform.isEmpty ? 'unknown' : platform}';
    } else if (!installed) {
      status = AppReportStatus.notInstalled;
      detail = 'probeMissed';
    } else if (!kind.supportsSatelliteDialog) {
      status = AppReportStatus.notSmart;
      detail = 'kind:${kind.wireName}';
    } else if (disabledAppIds != null && disabledAppIds.contains(app.id)) {
      status = AppReportStatus.disabledByAccount;
      detail = 'user_apps.enabled=false';
    } else if (!actions.any((action) => action.isSessionEligible)) {
      status = AppReportStatus.noSessionAction;
      detail = _missingSessionDetail(actions, app.invokes);
    } else {
      status = AppReportStatus.ready;
    }
    apps.add(
      AppReport(
        appId: app.id,
        name: app.name,
        kind: kind,
        status: status,
        detail: detail,
        installedPath: installed ? (install?.location ?? '') : '',
        actions: actions,
      ),
    );
  }
  return AppCapabilityReport(
    reportedAt: (now ?? DateTime.now()).millisecondsSinceEpoch,
    apps: apps,
    fallbackEngine: dialogEnabled ? defaultFallbackEngine() : null,
  );
}

String _missingSessionDetail(
  List<AppActionReport> actions,
  List<AppInvokeSpec> invokes,
) {
  if (invokes.isEmpty || actions.isEmpty) {
    return 'missing:actions';
  }
  final hasInstruction = actions.any(
    (action) => _requiresInstruction(action.parameters),
  );
  final hasRemote = actions.any((action) => action.remoteSession);
  final hasResume = actions.any((action) => action.sessionResume);
  final hasProjectDir = actions.any((action) => action.projectDirectory);
  final missing = <String>[
    if (!hasInstruction) 'instruction',
    if (!hasRemote) 'remoteSession',
    if (!hasResume) 'sessionResume',
    if (!hasProjectDir) 'projectDirectory',
  ];
  return 'missing:${missing.join(',')}';
}

bool _requiresInstruction(Map<String, dynamic> parameters) {
  final required = parameters['required'];
  return required is List && required.contains('instruction');
}

/// `app.invoke` 的紧凑描述索引 + 动作清单；worker 与主终端共用同一份。
String buildAppInvokeDescription(
  AppCapabilityReport report, {
  String intro =
      '在本机调用一个已注册的外部应用动作。只能传 app + action + args，'
      '不能传路径或任意命令行；每次执行前必须由本机用户确认。'
      '应用未安装时返回 notInstalled，不会自动安装。',
}) {
  final actions = report.flatActions;
  final groups = <String, List<String>>{};
  for (final action in actions) {
    final required = _requiredKeys(action.parameters);
    groups.putIfAbsent(required, () => <String>[]).add(action.id);
  }
  final index = <String>[
    for (final entry in groups.entries)
      entry.key.isEmpty
          ? entry.value.join(' ')
          : '${entry.key}→${entry.value.join(' ')}',
  ].join('；');
  return <String>[
    '应用动作必填参数：$index',
    intro,
    for (final action in actions)
      '- ${action.id}：${action.description} 参数：${jsonEncode(action.parameters)}',
  ].join('\n');
}

/// `app.invoke` 的参数 Schema：app / action 枚举直接来自投影。
Map<String, dynamic> buildAppInvokeParameters(AppCapabilityReport report) {
  final actions = report.flatActions;
  final appIds = <String>{
    if (report.fallbackEngine != null) report.fallbackEngine!.appId,
    for (final app in report.apps)
      if (app.actions.isNotEmpty) app.appId,
  }.toList();
  final actionIds = <String>[for (final action in actions) action.id];
  return <String, dynamic>{
    'type': 'object',
    'properties': <String, dynamic>{
      'app': <String, dynamic>{
        'type': 'string',
        if (appIds.isNotEmpty) 'enum': appIds,
        'description': '要调用的应用 id，见动作清单',
      },
      'action': <String, dynamic>{
        'type': 'string',
        if (actionIds.isNotEmpty) 'enum': actionIds,
        'description': '动作 id，必须属于上面选的 app',
      },
      'args': <String, dynamic>{
        'type': 'object',
        'description': '按该动作的参数定义填写；无参数时省略',
      },
    },
    'required': <String>['app', 'action'],
  };
}

String _requiredKeys(Object? parameters) {
  if (parameters is! Map) {
    return '';
  }
  final required = parameters['required'];
  if (required is! List) {
    return '';
  }
  return <String>[
    for (final item in required)
      if (item is String && item.isNotEmpty) item,
  ].join(',');
}
