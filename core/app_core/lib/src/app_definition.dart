/// 应用中心的新一代定义模型（P0）。
///
/// 与旧 [ManagedApp] 的关系：旧目录只描述“本机装没装、怎么受控调用”，
/// 这里的 [AppDefinition] 额外描述“哪个版本、从哪下载、依赖谁、怎么解包、怎么注入环境”。
/// 两者暂时并存，P5 之后再收敛，避免一次性打断 `app.invoke` 与现有测试。
library;

/// 应用定义的来源，决定信任级别与能否进入机器人能力面。
enum AppSource {
  /// 代码内置，随客户端发版，完全受控。
  builtin,

  /// 管理员在服务端策展、签名后下发，客户端验签后使用。
  adminPublic,

  /// 用户自己创建或从公共定义 fork，私有，仅 owner 本机可用。
  personal;

  String get wireName => switch (this) {
    AppSource.builtin => 'builtin',
    AppSource.adminPublic => 'adminPublic',
    AppSource.personal => 'personal',
  };

  static AppSource? tryParse(Object? raw) {
    if (raw is! String) {
      return null;
    }
    for (final value in AppSource.values) {
      if (value.wireName == raw) {
        return value;
      }
    }
    return null;
  }

  /// 只有内置与管理员公共定义可以进入机器人能力面。
  bool get botVisible => this != AppSource.personal;
}

/// 应用类型：唯一决定能否进入远程分身对话的分类维度。
///
/// 智能应用自带 LLM / Agent 执行能力（如 opencode、workbuddy），普通应用只是
/// 本地工具。类型写在已签名定义里，只有管理员能设置，客户端不提供修改入口；
/// 缺省为普通应用，兼容没有该字段的存量签名定义。
///
/// 注意：不要用字符串比较类型，统一用本枚举。
enum AppKind {
  smart,
  ordinary;

  String get wireName => switch (this) {
    AppKind.smart => 'smart',
    AppKind.ordinary => 'ordinary',
  };

  /// 管理端 / 应用中心分组用的中文标签。
  String get label => switch (this) {
    AppKind.smart => '智能应用',
    AppKind.ordinary => '普通应用',
  };

  /// 只有智能应用允许进入远程分身对话（动作级标志另需满足）。
  bool get supportsSatelliteDialog => this == AppKind.smart;

  static AppKind parse(Object? raw) =>
      raw is String && raw.trim().toLowerCase() == 'smart'
      ? AppKind.smart
      : AppKind.ordinary;
}

/// 应用所属区域版本。
///
/// 同一产品的不同区域版本是独立应用条目（独立 id、能力包与检测路径），用
/// [AppDefinition.familyId] 归入同一产品族；区域版本之间不做互斥，允许同时存在。
enum AppRegion {
  neutral,
  cn,
  intl;

  String get wireName => switch (this) {
    AppRegion.neutral => '',
    AppRegion.cn => 'cn',
    AppRegion.intl => 'intl',
  };

  /// 界面与文档使用的区域标签；neutral 不带标签。
  String get label => switch (this) {
    AppRegion.neutral => '',
    AppRegion.cn => '中国版',
    AppRegion.intl => '国际版',
  };

  static AppRegion parse(Object? raw) {
    return switch (raw is String ? raw.trim().toLowerCase() : '') {
      'cn' => AppRegion.cn,
      'intl' || 'global' => AppRegion.intl,
      _ => AppRegion.neutral,
    };
  }
}

/// 应用对外暴露的能力面。
///
/// 同一个产品可以同时有桌面端（gui）和命令行智能体（cli）：
/// - 同源产品只注册一条应用，用 `surfaces` + `agents` 声明两个面；
/// - 分离产品注册两条应用，用 `familyId` 关联成同一产品族。
///
/// [component] 是「可选系统组件」：没有用户入口、不可启动，由宿主或插件按需
/// 调用（如 ffmpeg）。它的安装链路与便携应用完全相同，只是不出现在应用网格里。
enum AppSurface {
  gui,
  cli,
  component;

  String get wireName => switch (this) {
    AppSurface.gui => 'gui',
    AppSurface.cli => 'cli',
    AppSurface.component => 'component',
  };

  static AppSurface? tryParse(Object? raw) {
    if (raw is! String) {
      return null;
    }
    for (final value in AppSurface.values) {
      if (value.wireName == raw.trim().toLowerCase()) {
        return value;
      }
    }
    return null;
  }
}

/// 智能体入口的安装来源。
enum AppAgentInstall {
  /// 跟随桌面端内置，桌面端升级后入口自动更新。
  bundled,

  /// 独立安装包 / 官方脚本 / npm。
  external;

  String get wireName => switch (this) {
    AppAgentInstall.bundled => 'bundled',
    AppAgentInstall.external => 'external',
  };

  static AppAgentInstall tryParse(Object? raw) =>
      raw is String && raw.trim().toLowerCase() == 'bundled'
      ? AppAgentInstall.bundled
      : AppAgentInstall.external;
}

/// 一条应用定义上的智能体绑定。
///
/// 智能体不是第三种应用类型，而是应用的一个能力入口：一个应用可以没有智能体，
/// 也可以绑定多个（例如桌面端自带 CLI + 另外安装的 CLI）。
class AppAgentBinding {
  const AppAgentBinding({
    required this.id,
    this.name = '',
    this.capabilityPack = '',
    this.install = AppAgentInstall.external,
    this.bundledPaths = const <String>[],
    this.fallbackExternal = false,
    this.login = 'separate',
    this.dialogModes = const <String>['cli'],
  });

  /// 应用内唯一的智能体 id，例如 `workbuddy.codebuddy`。
  final String id;

  /// 展示名；空串时由应用名派生。
  final String name;

  /// 运行时执行契约 id；空串表示沿用应用级 `capabilityPack`。
  final String capabilityPack;

  final AppAgentInstall install;

  /// 内置入口的候选路径，支持 `%VAR%` 与 `*` 目录段通配。
  final List<String> bundledPaths;

  /// 内置入口找不到时，是否回退到应用定义的常规检测（PATH / 独立安装）。
  final bool fallbackExternal;

  /// 登录态来源：`inherit`（继承桌面端）/ `separate`（CLI 自己登录）/ `none`。
  final String login;

  /// 支持的智能对话通道；当前只定义 `cli`，GUI computer-use 后续再加。
  final List<String> dialogModes;

  String get displayName => name.trim().isEmpty ? '' : name.trim();

  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id,
    'name': name,
    'capabilityPack': capabilityPack,
    'install': install.wireName,
    'bundledPaths': bundledPaths.toList(),
    'fallbackExternal': fallbackExternal,
    'login': login,
    'dialogModes': dialogModes.toList(),
  };

  static AppAgentBinding? tryParse(Object? raw) {
    if (raw is! Map) {
      return null;
    }
    final map = Map<String, dynamic>.from(raw);
    final id = map['id'];
    if (id is! String || id.trim().isEmpty) {
      return null;
    }
    final name = map['name'];
    final capabilityPack = map['capabilityPack'];
    final paths = map['bundledPaths'];
    final login = map['login'];
    final modes = map['dialogModes'];
    return AppAgentBinding(
      id: id.trim(),
      name: name is String ? name.trim() : '',
      capabilityPack: capabilityPack is String ? capabilityPack.trim() : '',
      install: AppAgentInstall.tryParse(map['install']),
      bundledPaths: paths is List
          ? paths.whereType<String>().toList(growable: false)
          : const <String>[],
      fallbackExternal: map['fallbackExternal'] == true,
      login: login is String && login.trim().isNotEmpty
          ? login.trim()
          : 'separate',
      dialogModes: modes is List
          ? modes.whereType<String>().toList(growable: false)
          : const <String>['cli'],
    );
  }
}

/// 分发包的托管方式。
enum ArtifactSource {
  /// 外部链接（官方发布页 / 镜像），二进制不进 LGroup 的存储。
  external,

  /// 托管在服务端 R2 `apps` 桶，走 multipart 上传，客户端按 key 下载。
  managed;

  String get wireName => switch (this) {
    ArtifactSource.external => 'external',
    ArtifactSource.managed => 'managed',
  };

  static ArtifactSource? tryParse(Object? raw) {
    if (raw is! String) {
      return null;
    }
    for (final value in ArtifactSource.values) {
      if (value.wireName == raw) {
        return value;
      }
    }
    return null;
  }
}

/// 账号清单里某个应用的更新策略。
enum UpdatePolicy {
  /// 锁定清单里写的精确版本；新设备重建时不会漂移。
  pinned,

  /// 跟随公共库的最新稳定版本；.lock 仍记录解析时的精确版本。
  trackStable;

  String get wireName => switch (this) {
    UpdatePolicy.pinned => 'pinned',
    UpdatePolicy.trackStable => 'trackStable',
  };

  static UpdatePolicy tryParse(Object? raw) =>
      raw == UpdatePolicy.trackStable.wireName
      ? UpdatePolicy.trackStable
      : UpdatePolicy.pinned;
}

/// 归档包格式。
///
/// zip / tar.gz / tar.bz2 是「解包即用」的便携产物；dmg / pkg 是系统安装包，
/// 下载后交给 [InstallerRegistry] 里对应的安装器，不进入便携目录。
enum ArtifactFormat {
  zip,
  tarGz,
  tarBz2,
  dmg,
  pkg;

  String get wireName => switch (this) {
    ArtifactFormat.zip => 'zip',
    ArtifactFormat.tarGz => 'tar.gz',
    ArtifactFormat.tarBz2 => 'tar.bz2',
    ArtifactFormat.dmg => 'dmg',
    ArtifactFormat.pkg => 'pkg',
  };

  /// 是否解包即用；false 表示必须走系统安装器。
  bool get isPortable =>
      this == ArtifactFormat.zip ||
      this == ArtifactFormat.tarGz ||
      this == ArtifactFormat.tarBz2;

  static ArtifactFormat? tryParse(Object? raw) {
    if (raw is! String) {
      return null;
    }
    for (final value in ArtifactFormat.values) {
      if (value.wireName == raw.trim().toLowerCase()) {
        return value;
      }
    }
    return null;
  }
}

/// 系统包管理器的渠道 id：只有这三种能由客户端拼装固定命令模板。
const Set<String> kPackageManagers = <String>{'winget', 'brew', 'npm'};

/// 平台 / 架构的稳定标识。
///
/// 与旧 `AppPlatforms` 的 `win_64` / `mac_64` 不同，这里是能力契约与服务端
/// 共用的 `windows` / `macos` / `linux`。`any` 表示跨平台通用包（如 jadx 的
/// 脚本 + jar 包），会匹配所有平台。
abstract final class AppArtifactTargets {
  const AppArtifactTargets._();

  static const String any = 'any';
  static const String windows = 'windows';
  static const String macos = 'macos';
  static const String linux = 'linux';
  static const String x64 = 'x64';
  static const String arm64 = 'arm64';

  static const List<String> platforms = <String>[windows, macos, linux];
  static const List<String> architectures = <String>[x64, arm64];
}

/// 应用 → 应用的精确依赖（Maven 式，不做能力抽象）。
class AppDependency {
  const AppDependency({
    required this.appId,
    required this.version,
    this.artifactRole = 'full',
  });

  final String appId;

  /// 精确到小版本，例如 `21.0.13.1`；不允许区间。
  final String version;

  /// 依赖方的产物角色：`full` 或 `runtime`。
  ///
  /// 这是应用定义里的固定声明，模型不能改；P1 的安装器用它选择 jlink 精简
  /// 运行时还是完整 JDK，节省下载与磁盘。
  final String artifactRole;

  String get key => '$appId@$version';

  Map<String, dynamic> toJson() => <String, dynamic>{
    'appId': appId,
    'version': version,
    'artifactRole': artifactRole,
  };

  static AppDependency? tryParse(Object? raw) {
    if (raw is! Map) {
      return null;
    }
    final map = Map<String, dynamic>.from(raw);
    final id = map['appId'];
    final version = map['version'];
    if (id is! String || id.trim().isEmpty || version is! String) {
      return null;
    }
    final role = map['artifactRole'];
    return AppDependency(
      appId: id.trim(),
      version: version.trim(),
      artifactRole: role is String && role.isNotEmpty ? role : 'full',
    );
  }
}

/// 某个平台 / 架构的一个可下载产物。
class AppArtifact {
  const AppArtifact({
    required this.platform,
    required this.arch,
    required this.sha256,
    required this.size,
    required this.format,
    required this.unpackRoot,
    required this.executable,
    this.source = ArtifactSource.external,
    this.url = '',
    this.mirrors = const <String>[],
    this.r2Key = '',
  });

  final String platform;
  final String arch;

  /// 必填。客户端下载后无条件复核，镜像也不例外。
  final String sha256;

  /// 字节数，0 表示未知。
  final int size;

  final ArtifactFormat format;

  /// 归档内作为安装根目录的相对路径；空串表示归档根就是安装根。
  ///
  /// Temurin 的 zip/tar.gz 都套了一层 `jdk-21.0.13.1+2/`，这里就填它；
  /// jadx 的包直接是 `bin/` + `lib/`，这里为空。
  final String unpackRoot;

  /// 相对安装目录的入口文件，如 `bin/java.exe` / `bin/jadx.bat`。
  final String executable;

  final ArtifactSource source;

  /// 主下载地址；[source] 为 [ArtifactSource.managed] 时留空。
  final String url;

  /// 备选镜像，按顺序尝试；任何一个源下载完都按同一个 [sha256] 验收。
  final List<String> mirrors;

  /// R2 对象 key，仅 [ArtifactSource.managed] 使用。
  final String r2Key;

  /// 全部候选下载源，主源在前。
  List<String> get urls => <String>[if (url.isNotEmpty) url, ...mirrors];

  /// 是否是「解包即用」的便携产物；dmg / pkg 必须走系统安装器。
  bool get isPortable => format.isPortable;

  bool matches(String targetPlatform, String targetArch) {
    final platformOk =
        platform == AppArtifactTargets.any || platform == targetPlatform;
    final archOk = arch == AppArtifactTargets.any || arch == targetArch;
    return platformOk && archOk;
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'platform': platform,
    'arch': arch,
    'sha256': sha256,
    'size': size,
    'format': format.wireName,
    'unpackRoot': unpackRoot,
    'executable': executable,
    'source': source.wireName,
    'url': url,
    'mirrors': mirrors.toList(),
    'r2Key': r2Key,
  };

  static AppArtifact? tryParse(Object? raw) {
    if (raw is! Map) {
      return null;
    }
    final map = Map<String, dynamic>.from(raw);
    final platform = map['platform'];
    final arch = map['arch'];
    final sha = map['sha256'];
    final format = ArtifactFormat.tryParse(map['format']);
    if (platform is! String ||
        arch is! String ||
        sha is! String ||
        format == null) {
      return null;
    }
    final mirrors = map['mirrors'];
    final size = map['size'];
    final unpackRoot = map['unpackRoot'];
    final executable = map['executable'];
    final url = map['url'];
    final r2Key = map['r2Key'];
    return AppArtifact(
      platform: platform,
      arch: arch,
      sha256: sha,
      size: size is int && size > 0 ? size : 0,
      format: format,
      unpackRoot: unpackRoot is String ? unpackRoot : '',
      executable: executable is String ? executable : '',
      source: ArtifactSource.tryParse(map['source']) ?? ArtifactSource.external,
      url: url is String ? url : '',
      mirrors: mirrors is List
          ? mirrors.whereType<String>().toList()
          : const <String>[],
      r2Key: r2Key is String ? r2Key : '',
    );
  }
}

/// 启动参数与环境注入。
///
/// [environment] 的值可以引用依赖安装目录，形如 `{deps.jdk21.home}` 或
/// `{self.home}`；P1 的执行器按依赖闭包替换。所有值都来自应用定义，
/// 模型永远不能提供环境变量、路径或命令。
class AppLaunch {
  const AppLaunch({
    this.executable = '',
    this.argvTemplate = const <String>[],
    this.environment = const <String, String>{},
  });

  /// 留空时采用匹配到的 [AppArtifact.executable]。
  final String executable;
  final List<String> argvTemplate;
  final Map<String, String> environment;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'executable': executable,
    'argvTemplate': argvTemplate.toList(),
    'environment': Map<String, String>.from(environment),
  };

  static AppLaunch tryParse(Object? raw) {
    if (raw is! Map) {
      return const AppLaunch();
    }
    final map = Map<String, dynamic>.from(raw);
    final executable = map['executable'];
    final argv = map['argvTemplate'];
    final env = map['environment'];
    return AppLaunch(
      executable: executable is String ? executable : '',
      argvTemplate: argv is List
          ? argv.whereType<String>().toList()
          : const <String>[],
      environment: env is Map
          ? <String, String>{
              for (final entry in env.entries)
                if (entry.key is String && entry.value is String)
                  entry.key as String: entry.value as String,
            }
          : const <String, String>{},
    );
  }
}

/// 某个平台上的安装检测规则。
///
/// [platform] 用能力契约的平台 id（`windows` / `macos` / `linux`），
/// 与旧 `AppPlatforms.win_64` / `mac_64` 在构造 [ManagedApp] 视图时互转。
class AppPlatformDetect {
  const AppPlatformDetect({
    this.paths = const <String>[],
    this.cliPaths = const <String>[],
    this.pathCommand = '',
    this.processName = '',
  });

  final List<String> paths;

  /// 受控调用专用命令行入口候选；非空时调用只看这里与 [pathCommand]。
  final List<String> cliPaths;

  final String pathCommand;
  final String processName;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'paths': paths.toList(),
    'cliPaths': cliPaths.toList(),
    'pathCommand': pathCommand,
    'processName': processName,
  };

  static AppPlatformDetect? tryParse(Object? raw) {
    if (raw is! Map) {
      return null;
    }
    final map = Map<String, dynamic>.from(raw);
    final paths = map['paths'];
    final cliPaths = map['cliPaths'];
    final pathCommand = map['pathCommand'];
    final processName = map['processName'];
    return AppPlatformDetect(
      paths: paths is List
          ? paths.whereType<String>().toList(growable: false)
          : const <String>[],
      cliPaths: cliPaths is List
          ? cliPaths.whereType<String>().toList(growable: false)
          : const <String>[],
      pathCommand: pathCommand is String ? pathCommand.trim() : '',
      processName: processName is String ? processName.trim() : '',
    );
  }
}

/// 归一化平台 id：统一成 `windows` / `macos` / `linux` 小写，
/// 兼容 `macOS`、`darwin`、`Win32` 等写法；未知值保留 trim + 小写。
String normalizeAppPlatform(String raw) {
  final value = raw.trim().toLowerCase();
  return switch (value) {
    'darwin' || 'mac' => 'macos',
    'win' || 'win32' => 'windows',
    _ => value,
  };
}

/// 一个系统包安装渠道的声明。
///
/// 只允许 winget / brew / npm 这类有固定命令模板的渠道；命令由客户端按
/// [channel] + [packageId] 拼装，服务端定义不能携带任意 argv 或 shell 脚本。
class AppPackageRef {
  const AppPackageRef({
    required this.channel,
    required this.packageId,
    this.platforms = const <String>[],
    this.label = '',
    this.description = '',
  });

  final String channel;
  final String packageId;

  /// 空列表表示所有平台；否则用能力契约的平台 id 过滤。
  final List<String> platforms;
  final String label;
  final String description;

  bool supports(String platform) {
    final target = normalizeAppPlatform(platform);
    return platforms.isEmpty || platforms.contains(target);
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'channel': channel,
    'packageId': packageId,
    'platforms': platforms.toList(),
    'label': label,
    'description': description,
  };

  static AppPackageRef? tryParse(Object? raw) {
    if (raw is! Map) {
      return null;
    }
    final map = Map<String, dynamic>.from(raw);
    final channel = map['channel'];
    final packageId = map['packageId'];
    if (channel is! String ||
        !kPackageManagers.contains(channel.trim().toLowerCase()) ||
        packageId is! String ||
        packageId.trim().isEmpty) {
      return null;
    }
    final platforms = map['platforms'];
    final label = map['label'];
    final description = map['description'];
    return AppPackageRef(
      channel: channel.trim().toLowerCase(),
      packageId: packageId.trim(),
      platforms: platforms is List
          ? [
              for (final item in platforms)
                if (item is String && item.trim().isNotEmpty)
                  normalizeAppPlatform(item),
            ]
          : const <String>[],
      label: label is String ? label : '',
      description: description is String ? description : '',
    );
  }
}

/// 安装来源类型。
///
/// 统一的安装入口只有三类来源，「能不能装 / 升 / 卸」由类型决定，
/// 平台与架构只做适用性过滤：
///
/// - [packageManager]：winget / brew / npm，定义里只写包 id，命令由客户端拼装；
/// - [archive]：一个带 sha256 的下载地址。zip / tar.gz 是「解包即用」的便携产物，
///   dmg / pkg 交给系统安装器，两者语义不同，靠 [AppArtifact.isPortable] 区分；
/// - [script]：官方安装脚本，命令字面量只能来自代码侧的 `AppRuntimeContract`，
///   应用定义不能声明（[AppInstallSource.tryParse] 直接丢弃）。
enum AppInstallSourceKind {
  packageManager,
  archive,
  script;

  String get wireName => switch (this) {
    AppInstallSourceKind.packageManager => 'package-manager',
    AppInstallSourceKind.archive => 'archive',
    AppInstallSourceKind.script => 'script',
  };

  static AppInstallSourceKind? tryParse(Object? raw) {
    if (raw is! String) {
      return null;
    }
    for (final value in AppInstallSourceKind.values) {
      if (value.wireName == raw.trim().toLowerCase()) {
        return value;
      }
    }
    return null;
  }
}

/// 一条安装来源支持的动作。
///
/// 界面按它渲染按钮、远程派发按它校验，不要再按渠道名写 `if (channel == ...)`。
enum AppInstallAction { install, update, uninstall }

/// 一条安装来源：统一表达包管理器包、下载产物与官方脚本。
///
/// 这是「安装入口」的唯一口径；旧的 [AppDefinition.installChannels] /
/// [AppDefinition.artifacts] 只是它的两种投影，读取请走
/// [AppDefinition.resolvedInstallSources]。
class AppInstallSource {
  const AppInstallSource({
    required this.kind,
    this.platforms = const <String>[],
    this.archs = const <String>[],
    this.manager = '',
    this.packageId = '',
    this.artifact,
    this.channelId = '',
    this.label = '',
    this.description = '',
  });

  /// 由旧的包管理器渠道投影而来。
  factory AppInstallSource.package(AppPackageRef ref) => AppInstallSource(
    kind: AppInstallSourceKind.packageManager,
    platforms: ref.platforms,
    manager: ref.channel,
    packageId: ref.packageId,
    label: ref.label,
    description: ref.description,
  );

  /// 由旧的产物投影而来；平台 / 架构取自产物本身。
  factory AppInstallSource.archive(
    AppArtifact artifact, {
    String label = '',
    String description = '',
  }) => AppInstallSource(
    kind: AppInstallSourceKind.archive,
    artifact: artifact,
    label: label,
    description: description,
  );

  final AppInstallSourceKind kind;

  /// 适用平台（`windows` / `macos` / `linux`）；空表示不限。
  ///
  /// [AppInstallSourceKind.archive] 用产物自己的 platform / arch，不读这两个字段。
  final List<String> platforms;

  /// 适用架构（`x64` / `arm64`）；空表示不限。包管理器渠道目前没有架构维度。
  final List<String> archs;

  /// 包管理器渠道 id（[kPackageManagers]），仅 [AppInstallSourceKind.packageManager]。
  final String manager;

  /// 包管理器里的包 id，如 `Deskflow.Deskflow` / `deskflow`。
  final String packageId;

  /// 下载产物，仅 [AppInstallSourceKind.archive]。
  final AppArtifact? artifact;

  /// 代码契约里的渠道 id，仅 [AppInstallSourceKind.script]；定义不能声明。
  final String channelId;

  final String label;
  final String description;

  /// 实际适用平台：产物来源以产物为准（`any` 表示不限）。
  List<String> get effectivePlatforms {
    final artifact = this.artifact;
    if (kind == AppInstallSourceKind.archive && artifact != null) {
      return artifact.platform == AppArtifactTargets.any
          ? const <String>[]
          : <String>[artifact.platform];
    }
    return platforms;
  }

  /// 实际适用架构：产物来源以产物为准（`any` 表示不限）。
  List<String> get effectiveArchs {
    final artifact = this.artifact;
    if (kind == AppInstallSourceKind.archive && artifact != null) {
      return artifact.arch == AppArtifactTargets.any
          ? const <String>[]
          : <String>[artifact.arch];
    }
    return archs;
  }

  /// 这条来源在这一平台 / 架构上能不能用。
  ///
  /// 架构未知（空串）时不排除，避免旧调用点拿不到架构就误判「不可用」。
  bool supports(String platform, {String arch = ''}) {
    final target = platform.trim().toLowerCase();
    final allowed = effectivePlatforms;
    if (allowed.isNotEmpty && !allowed.contains(target)) {
      return false;
    }
    final archs = effectiveArchs;
    if (archs.isEmpty) {
      return true;
    }
    final targetArch = arch.trim().toLowerCase();
    if (targetArch.isEmpty) {
      return true;
    }
    return archs.contains(targetArch);
  }

  /// 这条来源支持的动作；界面与派发都读它，不再按渠道名判断。
  Set<AppInstallAction> get actions => switch (kind) {
    AppInstallSourceKind.packageManager => const <AppInstallAction>{
      AppInstallAction.install,
      AppInstallAction.update,
      AppInstallAction.uninstall,
    },
    AppInstallSourceKind.archive =>
      artifact?.isPortable == true
          ? const <AppInstallAction>{
              AppInstallAction.install,
              AppInstallAction.update,
              AppInstallAction.uninstall,
            }
          : const <AppInstallAction>{
              AppInstallAction.install,
              AppInstallAction.update,
            },
    AppInstallSourceKind.script => const <AppInstallAction>{
      AppInstallAction.install,
    },
  };

  bool supportsAction(AppInstallAction action) => actions.contains(action);

  /// 展示文案；包管理器默认「<渠道> 安装」，产物默认「下载安装」。
  String get displayLabel {
    if (label.trim().isNotEmpty) {
      return label.trim();
    }
    return switch (kind) {
      AppInstallSourceKind.packageManager => '$manager 安装',
      AppInstallSourceKind.archive => '下载安装',
      AppInstallSourceKind.script => '官方脚本安装',
    };
  }

  /// 稳定标识：同一应用下按「类型 + 载荷」去重。
  String get key => switch (kind) {
    AppInstallSourceKind.packageManager =>
      'package-manager|$manager|$packageId',
    AppInstallSourceKind.archive => 'archive|${artifact?.url ?? ''}',
    AppInstallSourceKind.script => 'script|$channelId',
  };

  Map<String, dynamic> toJson() {
    final map = <String, dynamic>{'kind': kind.wireName};
    switch (kind) {
      case AppInstallSourceKind.packageManager:
        map['manager'] = manager;
        map['packageId'] = packageId;
        map['platforms'] = platforms.toList();
        map['archs'] = archs.toList();
      case AppInstallSourceKind.archive:
        final artifact = this.artifact;
        map['artifact'] = artifact == null
            ? const <String, dynamic>{}
            : artifact.toJson();
      case AppInstallSourceKind.script:
        map['channel'] = channelId;
    }
    if (label.trim().isNotEmpty) {
      map['label'] = label;
    }
    if (description.trim().isNotEmpty) {
      map['description'] = description;
    }
    return map;
  }

  /// 解析定义里的一个来源。
  ///
  /// 只接受 `package-manager` 与 `archive`：`script` 的命令必须来自代码契约，
  /// 定义里写了也直接丢弃，避免签名定义变成「任意 argv」的入口。
  static AppInstallSource? tryParse(Object? raw) {
    if (raw is! Map) {
      return null;
    }
    final map = Map<String, dynamic>.from(raw);
    final kind = AppInstallSourceKind.tryParse(map['kind']);
    if (kind == null) {
      return null;
    }
    final label = map['label'];
    final description = map['description'];
    final textLabel = label is String ? label : '';
    final textDescription = description is String ? description : '';
    switch (kind) {
      case AppInstallSourceKind.script:
        return null;
      case AppInstallSourceKind.packageManager:
        final manager = map['manager'];
        final packageId = map['packageId'];
        if (manager is! String ||
            !kPackageManagers.contains(manager.trim().toLowerCase()) ||
            packageId is! String ||
            packageId.trim().isEmpty) {
          return null;
        }
        final platforms = map['platforms'];
        final archs = map['archs'];
        return AppInstallSource(
          kind: AppInstallSourceKind.packageManager,
          manager: manager.trim().toLowerCase(),
          packageId: packageId.trim(),
          platforms: _platformList(platforms),
          archs: _archList(archs),
          label: textLabel,
          description: textDescription,
        );
      case AppInstallSourceKind.archive:
        final artifact = AppArtifact.tryParse(map['artifact']);
        if (artifact == null) {
          return null;
        }
        return AppInstallSource(
          kind: AppInstallSourceKind.archive,
          artifact: artifact,
          label: textLabel,
          description: textDescription,
        );
    }
  }
}

List<String> _platformList(Object? raw) => raw is List
    ? <String>[
        for (final item in raw)
          if (item is String &&
              AppArtifactTargets.platforms.contains(item.trim().toLowerCase()))
            item.trim().toLowerCase(),
      ]
    : const <String>[];

List<String> _archList(Object? raw) => raw is List
    ? <String>[
        for (final item in raw)
          if (item is String &&
              AppArtifactTargets.architectures.contains(
                item.trim().toLowerCase(),
              ))
            item.trim().toLowerCase(),
      ]
    : const <String>[];

/// 一份“某个应用某个版本”的完整定义。
class AppDefinition {
  const AppDefinition({
    required this.id,
    required this.version,
    required this.name,
    required this.description,
    required this.source,
    this.kind = AppKind.ordinary,
    this.icon = '',
    this.instructions = '',
    this.upstream = '',
    this.dependencies = const <AppDependency>[],
    this.artifacts = const <AppArtifact>[],
    this.detect = const <String, AppPlatformDetect>{},
    this.installChannels = const <AppPackageRef>[],
    this.installSources = const <AppInstallSource>[],
    this.launchable = false,
    this.managedInstall = true,
    this.capabilityPack = '',
    this.launch = const AppLaunch(),
    this.runtimeDefaults = const <String, dynamic>{},
    this.license = '',
    this.licenseUrl = '',
    this.surfaces = const <AppSurface>[],
    this.agents = const <AppAgentBinding>[],
    this.familyId = '',
    this.region = AppRegion.neutral,
  });

  /// 大版本进 id：`jdk21` / `jadx`，两个独立应用。
  final String id;
  final String version;
  final String name;
  final String description;
  final AppSource source;

  /// 应用类型：智能应用 / 普通应用。进签名定义，由管理员设置；
  /// 缺省普通应用。只有智能应用能进入远程分身对话。
  final AppKind kind;

  /// 上游应用官方提供的图标 https 地址；空串表示旧定义没有图标，
  /// 客户端回退到按 appId 生成的色块缩写图标。
  final String icon;

  /// Markdown 使用说明：安装前提、首次配置、权限与常见问题。
  ///
  /// 公共应用由服务端强制非空；快照定义也必须提供。客户端允许旧定义为空
  /// 以兼容历史签名数据。
  final String instructions;

  /// fork 时指向上游定义，形如 `jdk21@21.0.13.1`。
  final String upstream;
  final List<AppDependency> dependencies;
  final List<AppArtifact> artifacts;

  /// 平台 id → 安装检测规则；空表示由安装器状态判断（便携包应用）。
  final Map<String, AppPlatformDetect> detect;

  /// 系统包安装渠道；只提供包 id，命令由客户端拼装。
  ///
  /// 迁移期保留的旧字段：新定义请写 [installSources]，读取统一走
  /// [resolvedInstallSources]。
  final List<AppPackageRef> installChannels;

  /// 统一安装来源（包管理器 / 下载产物）。
  ///
  /// 空列表表示使用旧的 [installChannels] + [artifacts] 推导（见
  /// [resolvedInstallSources]）；非空时它就是唯一口径。
  final List<AppInstallSource> installSources;

  /// 是否允许 `app.open` 启动这个应用。
  final bool launchable;

  /// 是否由 LGroup 代管安装；false 表示只检测与启动。
  final bool managedInstall;

  /// 代码侧执行契约 id；空表示没有 `app.invoke` 动作。
  final String capabilityPack;
  final AppLaunch launch;
  final Map<String, dynamic> runtimeDefaults;

  /// 公共应用必须记录可再分发许可证。
  final String license;
  final String licenseUrl;

  /// 显式声明的能力面；空列表时按旧字段推导。
  final List<AppSurface> surfaces;

  /// 应用绑定的智能体入口；空列表时按旧 `capabilityPack` 合成一个独立入口。
  final List<AppAgentBinding> agents;

  /// 产品族 id：同一产品的多个条目（IDE + CLI、中国版 / 国际版）归到同一个
  /// familyId；它只是归属标识，不表示互斥，同族条目可以同时存在。
  final String familyId;

  /// 区域版本：neutral 表示不区分；cn / intl 用于共存的中国版、国际版条目。
  final AppRegion region;

  String get key => '$id@$version';

  String get effectiveFamilyId =>
      familyId.trim().isEmpty ? id : familyId.trim();

  /// 兼容旧定义：没有显式 agents 时，把应用级 capabilityPack 视为独立 CLI。
  List<AppAgentBinding> get effectiveAgents {
    if (agents.isNotEmpty) {
      return agents;
    }
    if (capabilityPack.trim().isEmpty) {
      return const <AppAgentBinding>[];
    }
    return <AppAgentBinding>[
      AppAgentBinding(id: '$id.cli', capabilityPack: capabilityPack),
    ];
  }

  /// 兼容旧定义：没有显式 surfaces 时按 launchable / capabilityPack 推导。
  List<AppSurface> get effectiveSurfaces {
    if (surfaces.isNotEmpty) {
      return surfaces;
    }
    final derived = <AppSurface>{
      if (launchable || launch.executable.trim().isNotEmpty) AppSurface.gui,
      if (capabilityPack.trim().isNotEmpty || agents.isNotEmpty) AppSurface.cli,
    };
    return derived.isEmpty
        ? const <AppSurface>[AppSurface.cli]
        : derived.toList();
  }

  bool get hasGuiSurface => effectiveSurfaces.contains(AppSurface.gui);

  bool get hasCliSurface => effectiveSurfaces.contains(AppSurface.cli);

  /// 可选系统组件：不进应用网格，不提供启动入口，由宿主/插件按需调用。
  bool get isComponent => effectiveSurfaces.contains(AppSurface.component);

  /// 只有 CLI、没有 GUI 的智能应用：应用页把它归到「智能体」。
  bool get isAgentOnly =>
      kind == AppKind.smart && effectiveAgents.isNotEmpty && !hasGuiSurface;

  /// 实际用于构造运行时视图的契约 id。
  String get primaryCapabilityPack {
    for (final agent in effectiveAgents) {
      if (agent.capabilityPack.trim().isNotEmpty) {
        return agent.capabilityPack.trim();
      }
    }
    return capabilityPack.trim();
  }

  /// 统一的安装来源：显式声明优先，否则把旧的 [installChannels]（包管理器）
  /// 与 [artifacts]（便携产物）按声明顺序投影过来。
  ///
  /// 这是界面、远程派发与安装器唯一该读的口径；不要再各自遍历两个旧字段。
  List<AppInstallSource> get resolvedInstallSources {
    if (installSources.isNotEmpty) {
      return installSources;
    }
    return <AppInstallSource>[
      for (final channel in installChannels) AppInstallSource.package(channel),
      for (final artifact in artifacts) AppInstallSource.archive(artifact),
    ];
  }

  /// 当前平台（+ 可选架构）可用的来源，保持声明顺序：靠前的就是默认入口。
  List<AppInstallSource> installSourcesFor(
    String platform, {
    String arch = '',
  }) {
    return <AppInstallSource>[
      for (final source in resolvedInstallSources)
        if (source.supports(platform, arch: arch)) source,
    ];
  }

  bool hasInstallSourceFor(String platform, {String arch = ''}) =>
      installSourcesFor(platform, arch: arch).isNotEmpty;

  /// 按平台 + 架构挑第一个可用的**便携**产物；空表示没适配。
  ///
  /// dmg / pkg 不是便携包，不从这里返回（它们走系统安装器）。
  AppArtifact? artifactFor(String platform, String arch) {
    for (final source in resolvedInstallSources) {
      final artifact = source.artifact;
      if (artifact != null &&
          artifact.isPortable &&
          artifact.matches(platform, arch)) {
        return artifact;
      }
    }
    return null;
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id,
    'version': version,
    'name': name,
    'description': description,
    'icon': icon,
    'source': source.wireName,
    'kind': kind.wireName,
    'instructions': instructions,
    'upstream': upstream,
    'dependencies': [
      for (final dependency in dependencies) dependency.toJson(),
    ],
    'artifacts': [for (final artifact in artifacts) artifact.toJson()],
    'detect': <String, dynamic>{
      for (final entry in detect.entries) entry.key: entry.value.toJson(),
    },
    'installChannels': [
      for (final channel in installChannels) channel.toJson(),
    ],
    if (installSources.isNotEmpty)
      'installSources': [for (final source in installSources) source.toJson()],
    'launchable': launchable,
    'managedInstall': managedInstall,
    'capabilityPack': capabilityPack,
    'launch': launch.toJson(),
    'runtimeDefaults': runtimeDefaults,
    'license': license,
    'licenseUrl': licenseUrl,
    'surfaces': <String>[for (final surface in surfaces) surface.wireName],
    'agents': <Map<String, dynamic>>[
      for (final agent in agents) agent.toJson(),
    ],
    'familyId': familyId,
    if (region != AppRegion.neutral) 'region': region.wireName,
  };

  static AppDefinition? tryParse(Object? raw) {
    if (raw is! Map) {
      return null;
    }
    final map = Map<String, dynamic>.from(raw);
    final id = map['id'];
    final version = map['version'];
    final name = map['name'];
    final source = AppSource.tryParse(map['source']);
    if (id is! String ||
        id.trim().isEmpty ||
        version is! String ||
        version.trim().isEmpty ||
        name is! String ||
        source == null) {
      return null;
    }
    final description = map['description'];
    final icon = map['icon'];
    final instructions = map['instructions'];
    final upstream = map['upstream'];
    final license = map['license'];
    final licenseUrl = map['licenseUrl'];
    final deps = map['dependencies'];
    final artifacts = map['artifacts'];
    final defaults = map['runtimeDefaults'];
    final detect = map['detect'];
    final installChannels = map['installChannels'];
    final installSources = map['installSources'];
    final launchable = map['launchable'];
    final managedInstall = map['managedInstall'];
    final capabilityPack = map['capabilityPack'];
    final surfaces = map['surfaces'];
    final agents = map['agents'];
    final familyId = map['familyId'];
    return AppDefinition(
      id: id.trim(),
      version: version.trim(),
      name: name,
      description: description is String ? description : '',
      source: source,
      kind: AppKind.parse(map['kind']),
      icon: icon is String ? icon.trim() : '',
      instructions: instructions is String ? instructions : '',
      upstream: upstream is String ? upstream : '',
      dependencies: deps is List
          ? [
              for (final item in deps)
                if (AppDependency.tryParse(item) case final dependency?)
                  dependency,
            ]
          : const <AppDependency>[],
      artifacts: artifacts is List
          ? [
              for (final item in artifacts)
                if (AppArtifact.tryParse(item) case final artifact?) artifact,
            ]
          : const <AppArtifact>[],
      detect: detect is Map
          ? <String, AppPlatformDetect>{
              for (final entry in detect.entries)
                if (entry.key is String)
                  if (AppPlatformDetect.tryParse(entry.value)
                      case final platformDetect?)
                    entry.key as String: platformDetect,
            }
          : const <String, AppPlatformDetect>{},
      installChannels: installChannels is List
          ? [
              for (final item in installChannels)
                if (AppPackageRef.tryParse(item) case final channel?) channel,
            ]
          : const <AppPackageRef>[],
      installSources: installSources is List
          ? [
              for (final item in installSources)
                if (AppInstallSource.tryParse(item) case final source?) source,
            ]
          : const <AppInstallSource>[],
      launchable: launchable == true,
      managedInstall: managedInstall is bool ? managedInstall : true,
      capabilityPack: capabilityPack is String ? capabilityPack.trim() : '',
      launch: AppLaunch.tryParse(map['launch']),
      runtimeDefaults: defaults is Map
          ? Map<String, dynamic>.from(defaults)
          : const <String, dynamic>{},
      license: license is String ? license : '',
      licenseUrl: licenseUrl is String ? licenseUrl : '',
      surfaces: surfaces is List
          ? <AppSurface>[
              for (final item in surfaces)
                if (AppSurface.tryParse(item) case final surface?) surface,
            ]
          : const <AppSurface>[],
      agents: agents is List
          ? <AppAgentBinding>[
              for (final item in agents)
                if (AppAgentBinding.tryParse(item) case final agent?) agent,
            ]
          : const <AppAgentBinding>[],
      familyId: familyId is String ? familyId.trim() : '',
      region: AppRegion.parse(map['region']),
    );
  }
}
