import 'app_definition.dart';
import 'app_invoke_spec.dart';

/// 应用的运行时视图：安装检测、受控启动与调用服务使用的扁平结构。
///
/// **不是数据源。** 目录唯一来源是应用中心定义
/// [AppDefinition]（离线快照 / 服务端签名定义 / 账号清单），由
/// `managedAppView()` 合成；受控调用动作与官方脚本渠道来自代码侧
/// `AppRuntimeContract`。新增应用请改 `assets/apps/snapshot.json` 或服务端
/// 定义，不要再手写一条 [ManagedApp]。
///
/// 保留这个类型是为了不打断 Flutter 界面、机器人能力与无头 worker 的现有
/// 调用签名（worker 在独立仓库，同步升级后再收敛）。
class ManagedApp {
  const ManagedApp({
    required this.id,
    required this.name,
    required this.description,
    required this.platforms,
    this.kind = AppKind.ordinary,
    this.pathCommand = '',
    this.processName = '',
    this.invokes = const <AppInvokeSpec>[],
    this.installChannels = const <AppInstallChannel>[],
    this.bundledAgentPaths = const <String>[],
    this.launchable = false,
    this.managedInstall = true,
  });

  final String id;
  final String name;
  final String description;

  /// 应用类型：智能应用 / 普通应用。只有智能应用能进入远程分身对话；
  /// 由 [managedAppView] 从签名定义传入，客户端不提供修改入口。
  final AppKind kind;

  /// 平台键（[AppPlatforms.win64] / [AppPlatforms.mac64]）→ 该平台的检测与
  /// 静默安装规则。一个应用可以同时声明多个平台，安装包配置按平台分别保存。
  final Map<String, AppPlatformSpec> platforms;

  /// PATH 里的命令名，用于「常见目录都没命中」时兜底查找；空串表示不查 PATH。
  final String pathCommand;

  /// 进程名，用于判断应用是否在运行；空串表示不检查。
  final String processName;

  /// 对外暴露的受控调用动作；空数组表示这个应用只管安装状态，不开放调用。
  ///
  /// 这里声明的 spec 是机器人与程序调用的唯一白名单，安装动作不在这里。
  final List<AppInvokeSpec> invokes;

  /// 在线安装渠道（winget / brew / npm / 官方脚本等）。
  ///
  /// 定义在应用级、命令按平台查表：同一个渠道只写一次，各平台各自给出命令，
  /// 不再在每个 [AppPlatformSpec] 里重复声明。命令是代码写死的字面量，与
  /// [AppPlatformSpec.defaultSilentArgs] 同级信任——不进模型参数、不接受配置
  /// 文件覆盖，界面确认弹窗会把完整命令展示给用户后再执行。
  final List<AppInstallChannel> installChannels;

  /// 内置智能体的 CLI 候选入口（来自应用定义 `agents[].bundledPaths`）。
  ///
  /// 受控调用在常规 CLI 入口（cliPaths / PATH）都未命中时回落到这里；
  /// 路径里的 `{appDir}` 由安装检测到的应用可执行文件所在目录展开。
  final List<String> bundledAgentPaths;

  /// 当前平台可用的在线渠道（没有该平台命令的渠道会被过滤）。
  List<AppInstallChannel> installChannelsFor(String platformKey) {
    return <AppInstallChannel>[
      for (final channel in installChannels)
        if (channel.supports(platformKey)) channel,
    ];
  }

  /// 是否允许 `app.open` 启动这个应用。
  ///
  /// 只有明确声明为可启动的应用才会进入 `app.open` 的参数枚举；模型仍然只能
  /// 选 id，不能传路径或命令。默认关闭，避免把「安装检测」误当成「可执行」。
  final bool launchable;

  /// 是否由 LGroup 代管安装。
  ///
  /// false 表示应用走系统自带安装（例如微信），LGroup 只做检测与启动；
  /// 「应用」页不会显示安装包选择与安装按钮，安装入口由系统负责。
  final bool managedInstall;

  AppPlatformSpec? specFor(String platformKey) => platforms[platformKey];

  /// 这条应用声明支持的终端平台 id（`windows` / `macos`），与能力契约同口径。
  Set<String> get supportedPlatforms => <String>{
    for (final key in platforms.keys)
      if (AppPlatforms.wireIdFor(key) != null) AppPlatforms.wireIdFor(key)!,
  };

  /// 按动作 id 查找该应用声明的调用规格。
  AppInvokeSpec? invokeSpec(String specId) {
    for (final spec in invokes) {
      if (spec.id == specId) {
        return spec;
      }
    }
    return null;
  }
}

/// 应用支持的平台键与展示文案。
///
/// 应用页的安装标签固定为 Windows 与 macOS；Linux 只用于无头执行端
/// （例如 server-manager）的检测与 app.invoke，不进入安装标签。
class AppPlatforms {
  const AppPlatforms._();

  static const String win64 = 'win_64';
  static const String mac64 = 'mac_64';
  static const String linux64 = 'linux_64';

  /// 应用页展示的平台集合，顺序即界面上的展示顺序。
  static const List<String> all = <String>[win64, mac64];

  /// 应用平台键 → 能力 / 协议里的终端平台 id。
  static String? wireIdFor(String platformKey) => switch (platformKey) {
    win64 => 'windows',
    mac64 => 'macos',
    linux64 => 'linux',
    _ => null,
  };

  /// 旧平台键 → 新平台键。
  static const Map<String, String> _legacy = <String, String>{
    'windows': win64,
    'macos': mac64,
    'linux': linux64,
  };

  /// 能力契约平台 id → 旧平台键（`windows` → `win_64`）。
  static String? keyForWire(String platformId) => _legacy[platformId];

  /// 旧平台键 → 新平台键（读取旧配置时兜底）。
  static String? legacyKeyFor(String platformKey) {
    for (final entry in _legacy.entries) {
      if (entry.value == platformKey) {
        return entry.key;
      }
    }
    return null;
  }

  /// 展示文案，带平台键方便排查。
  static String label(String platformKey) => switch (platformKey) {
    win64 => 'Windows（win_64）',
    mac64 => 'macOS（mac_64）',
    linux64 => 'Linux（linux_64）',
    _ => platformKey,
  };

  /// 短标签，用在应用卡片的适配平台标签里。
  static String shortLabel(String platformKey) => switch (platformKey) {
    win64 => 'Windows',
    mac64 => 'macOS',
    linux64 => 'Linux',
    _ => platformKey,
  };
}

/// 单个平台的检测路径与默认静默参数。
class AppPlatformSpec {
  const AppPlatformSpec({
    required this.detectPaths,
    this.cliPaths = const <String>[],
    this.defaultSilentArgs = '',
  });

  /// 按顺序探测的安装位置；支持 `%VAR%`（Windows）与 `~`（用户目录）。
  final List<String> detectPaths;

  /// 受控调用专用命令行入口候选；非空时 `app.invoke` 只认这里的路径与
  /// PATH 命令，不再回落到 [detectPaths]（避免误启动同名 GUI 应用）。
  final List<String> cliPaths;

  /// 用户没填静默参数时使用的默认值。
  final String defaultSilentArgs;
}

/// 一个在线安装渠道。
///
/// 与本地归档安装包并列的快速装法：新主机上没有安装包时，用户在「应用」页
/// 点一次确认就能用官方渠道装好。渠道在应用级只定义一次，[commands] 按平台
/// 键（[AppPlatforms.win64] / [AppPlatforms.mac64]）分别给出命令；某个平台
/// 没有命令时该渠道在这个平台不显示。
class AppInstallChannel {
  const AppInstallChannel({
    required this.id,
    required this.label,
    required this.commands,
    this.description = '',
  });

  /// 渠道稳定标识（如 `winget` / `brew` / `npm` / `script`），用于日志与界面 key。
  final String id;

  /// 界面按钮文案，如「winget 安装」「npm 安装」。
  final String label;

  /// 渠道的一句话说明，展示在确认弹窗里。
  final String description;

  /// 平台键 → 命令 argv；第一个元素是可执行文件，其余是独立参数。
  final Map<String, List<String>> commands;

  /// 该平台是否配置了可执行的命令。
  bool supports(String platformKey) {
    final command = commands[platformKey];
    return command != null && command.isNotEmpty;
  }

  /// 该平台键对应的命令；未配置时返回 null。
  List<String>? commandFor(String platformKey) {
    final command = commands[platformKey];
    return command == null || command.isEmpty ? null : command;
  }

  /// 供确认弹窗展示的完整命令文本。
  String commandText(String platformKey) =>
      (commandFor(platformKey) ?? const <String>[]).join(' ');
}

/// 用户为某个应用、某个平台配置的安装包。
///
/// [installerPath] 通常是相对数据目录的 posix 路径
/// （`apps/installers/<应用id>/<平台键>/<文件名>`），安装包本体已复制进仓库，
/// 随数据目录一起备份。旧版本配置里保存的外部绝对路径仍然兼容。
class AppInstallerConfig {
  const AppInstallerConfig({
    this.installerPath = '',
    this.silentArgs = '',
    this.sizeBytes = 0,
  });

  /// 仓库内相对路径（或旧配置的外部绝对路径）；空串表示还没选。
  final String installerPath;

  /// 覆盖默认静默参数的额外参数；空串表示沿用默认值。
  final String silentArgs;

  /// 安装包大小，用于界面展示；未知时为 0。
  final int sizeBytes;

  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      'installer': installerPath,
      'args': silentArgs,
      'size': sizeBytes,
    };
  }

  static AppInstallerConfig tryParse(Object? raw) {
    if (raw is! Map) {
      return const AppInstallerConfig();
    }
    final map = Map<String, dynamic>.from(raw);
    final installer = map['installer'];
    final args = map['args'];
    final size = map['size'];
    return AppInstallerConfig(
      installerPath: installer is String ? installer.trim() : '',
      silentArgs: args is String ? args.trim() : '',
      sizeBytes: size is int && size > 0 ? size : 0,
    );
  }
}

/// 本机 owner 对某个应用运行方式的设置。
///
/// 这些开关只能由本机界面修改，不进模型参数、不随聊天室下发；
/// 默认值保持保守：不跳过权限确认、不复用会话。
class AppRuntimeOptions {
  const AppRuntimeOptions({
    this.skipPermissions = false,
    this.resumeSession = false,
    this.sessionId = '',
    this.workingDirectory = '',
    this.executablePath = '',
  });

  /// 本机手动指定的已安装位置（可执行文件或 `.app` 目录）。
  ///
  /// 用于「早就装过、但不在定义里的常见路径、也不在 PATH 里」的应用：
  /// 检测与调用都优先用它。空串表示不指定，按定义路径 → PATH 自动探测。
  final String executablePath;

  /// 调用 CLI 时追加 `-y`，允许 WorkBuddy 自行修改文件。
  final bool skipPermissions;

  /// 调用 CLI 时追加 `--resume <sessionId>`，续接上次任务上下文。
  final bool resumeSession;

  /// 上次 CLI 返回的会话 id；只在 [resumeSession] 打开时使用。
  final String sessionId;

  /// 需要在项目目录里执行的动作（如 `wrangler deploy`）使用的工作目录。
  ///
  /// 只能由本机 owner 在「应用」页设置，不进模型参数、不随聊天室下发；
  /// 空串表示未设置，对应动作会直接规范失败。
  final String workingDirectory;

  AppRuntimeOptions copyWith({
    bool? skipPermissions,
    bool? resumeSession,
    String? sessionId,
    String? workingDirectory,
    String? executablePath,
  }) {
    return AppRuntimeOptions(
      skipPermissions: skipPermissions ?? this.skipPermissions,
      resumeSession: resumeSession ?? this.resumeSession,
      sessionId: sessionId ?? this.sessionId,
      workingDirectory: workingDirectory ?? this.workingDirectory,
      executablePath: executablePath ?? this.executablePath,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'skipPermissions': skipPermissions,
    'resumeSession': resumeSession,
    'sessionId': sessionId,
    'workingDirectory': workingDirectory,
    'executablePath': executablePath,
  };

  static AppRuntimeOptions tryParse(Object? raw) {
    if (raw is! Map) {
      return const AppRuntimeOptions();
    }
    final map = Map<String, dynamic>.from(raw);
    final session = map['sessionId'];
    final directory = map['workingDirectory'];
    final executable = map['executablePath'];
    return AppRuntimeOptions(
      skipPermissions: map['skipPermissions'] == true,
      resumeSession: map['resumeSession'] == true,
      sessionId: session is String ? session.trim() : '',
      workingDirectory: directory is String ? directory.trim() : '',
      executablePath: executable is String ? executable.trim() : '',
    );
  }
}

/// 一次检测的结果。
class AppInstallStatus {
  const AppInstallStatus({
    required this.installed,
    this.location,
    this.unsupported = false,
  });

  final bool installed;

  /// 命中的安装位置（文件或 `.app` 目录）。
  final String? location;

  /// 当前设备平台不在应用声明的适配平台里。
  final bool unsupported;
}

/// 一次安装操作的结果。
class AppInstallResult {
  const AppInstallResult({required this.ok, required this.message});

  final bool ok;
  final String message;
}
