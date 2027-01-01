import 'compatibility.dart';
import 'dashboard.dart';
import 'host_api.dart';
import 'permission_policy.dart';
import 'semver.dart';
import 'validation.dart';
import 'vision_points.dart';

/// 插件类型：有没有界面。
///
/// - [ui]：有界面，具体渲染后端由 [PluginUiRender] 决定；
/// - [capability]：没有界面，只提供动作（宿主动作或包内 sidecar），
///   manifest 里不得出现 `ui` / `runtime` / `render`。
///
/// 早期用一维的 `uiKind` 同时表达「有没有界面」和「界面怎么渲染」，导致
/// 「无界面」只能挤进 `builtin` 这种内置页面形态里。现在拆成两个正交维度。
enum PluginKind {
  ui('ui'),
  capability('capability');

  const PluginKind(this.wire);

  final String wire;

  static PluginKind? tryParse(String value) {
    for (final kind in values) {
      if (kind.wire == value) {
        return kind;
      }
    }
    return null;
  }
}

/// 有界面插件的渲染后端。只在 `kind=ui` 时有效。
///
/// - [declarative]：渲染包内 `ui.json`，动作由宿主注册表或包内 QuickJS
///   脚本（`runtime.entry` + `actions`）提供。
/// - [script]：包内 QuickJS 通过 `pluginUi.render` 返回组件树，宿主原生渲染；
///   不需要 `ui.json`，仍使用 `runtime.entry` 与 `uses` 白名单。
enum PluginUiRender {
  declarative('declarative'),
  script('script');

  const PluginUiRender(this.wire);

  final String wire;

  static PluginUiRender? tryParse(String value) {
    for (final render in values) {
      if (render.wire == value) {
        return render;
      }
    }
    return null;
  }
}

/// manifest 可声明的权限 id。
///
/// v1 只做声明、展示与市场审核口径；真正的执行边界仍是宿主动作白名单
/// （`uses`）+ 能力审批。新增权限 id 时同步更新
/// `doc/plugin-marketplace-plan.md#4.3` 与能力文档。
const Set<String> kPluginPermissions = <String>{
  'storage',
  'vault',
  'library',
  'library.shared',
  'network',
  'clipboard',
  'process',
  'notifications',
  'files',
  'native',
  'input.keyboard',
  'audio.output',
  'component.media',
  'component.browser',
  'satellite',
};

/// 宿主当前支持的 DSL / 运行时特性 id（供 manifest `requires.hostFeatures` 协商）。
const Set<String> kSupportedHostFeatures = <String>{
  'ui.rowActions.node',
  'ui.control.eventValue',
  'ui.layout.gapNumber',
  'ui.layout.paddingSides',
  'ui.layout.constraints',
  'ui.action.multi',
  'ui.action.timeoutDebounceRetry',
  'ui.template.itemIndexCount',
  'ui.dialog.sizeActions',
  'ui.tabs',
  'ui.form.validation',
  'ui.list.virtualization',
  'ui.list.sortFilterSearch',
  'ui.dataGrid.pageSize',
  'ui.dataGrid.rowTapColumnWidth',
  'ui.action.setBusy',
  'ui.refresh.interval',
  'ui.text.selectableOverflow',
  'ui.image.placeholderAspectRadius',
  'ui.a11y.semanticsLabel',
  'ui.field.onChangeAutofocus',
  'ui.localState',
  'ui.layout.containerStyle',
  'ui.layout.rowShrink',
  'ui.format.extended',
  'ui.action.then',
  'ui.input.chipsStepper',
  'ui.text.lineHeightLetterSpacing',
  'ui.image.widthToken',
  'ui.animation.progressKeyValue',
  'ui.dataGrid.stickyHeaderSort',
  'ui.text.href',
  'ui.heroTag',
  'ui.tabsTransition',
};

/// 原生插件当前支持的 sidecar ABI 版本。
///
/// 宿主与 sidecar 握手时校验；升版本意味着旧二进制不能直接加载。
const int kSupportedNativeAbiVersion = 1;

/// 一个平台/架构对应的原生 sidecar 产物。
final class PluginNativeArtifact {
  const PluginNativeArtifact({
    required this.platform,
    required this.arch,
    required this.entry,
    this.sha256 = '',
  });

  final String platform;
  final String arch;

  /// 包内相对路径；Windows 必须是 `.exe`。
  final String entry;

  /// 小写十六进制 SHA256；源码仓库可为空，发布时必须注入。
  final String sha256;

  bool matches({required String platformId, required String archId}) =>
      platform == platformId && arch == archId;

  Map<String, Object?> toJson() => <String, Object?>{
    'platform': platform,
    'arch': arch,
    'entry': entry,
    if (sha256.isNotEmpty) 'sha256': sha256,
  };
}

/// 分身上运行的插件能力声明。
///
/// 声明插件需要在指定平台的分身上安装受信能力模块；安装/更新时由主终端
/// 用户明确同意，并按 `(pluginId, terminalId)` 记录授权。`capabilities`
/// 是能力模块调用的宿主动作白名单，不是任意 shell。
final class PluginSatelliteSpec {
  const PluginSatelliteSpec({
    required this.platforms,
    required this.capabilities,
    this.privilege = 'user',
    this.reason = '',
  });

  static const Set<String> supportedPlatforms = <String>{
    'linux',
    'macos',
    'windows',
  };
  static const Set<String> supportedPrivileges = <String>{'user', 'root'};

  /// 目标分身平台 id，只允许 linux / macos / windows。
  final List<String> platforms;

  /// 能力模块允许调用的宿主动作 id 白名单。
  final List<String> capabilities;

  /// 分身侧运行身份：user（默认）或 root。
  final String privilege;

  /// 向用户说明为什么需要分身运行。
  final String reason;

  bool get requiresRoot => privilege == 'root';

  Map<String, Object?> toJson() => <String, Object?>{
    'platforms': platforms,
    'capabilities': capabilities,
    'privilege': privilege,
    if (reason.isNotEmpty) 'reason': reason,
  };
}

/// 原生插件声明：只支持进程外 sidecar。
final class PluginNativeSpec {
  const PluginNativeSpec({
    this.kind = 'sidecar',
    this.abiVersion = kSupportedNativeAbiVersion,
    this.artifacts = const <PluginNativeArtifact>[],
    this.capabilities = const <String>[],
  });

  final String kind;
  final int abiVersion;
  final List<PluginNativeArtifact> artifacts;

  /// 原生层实际需要的高危能力；必须是 manifest.permissions 的子集。
  final List<String> capabilities;

  PluginNativeArtifact? artifactFor({
    required String platformId,
    required String archId,
  }) {
    for (final artifact in artifacts) {
      if (artifact.matches(platformId: platformId, archId: archId)) {
        return artifact;
      }
    }
    return null;
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'kind': kind,
    'abiVersion': abiVersion,
    'artifacts': <Object?>[for (final artifact in artifacts) artifact.toJson()],
    if (capabilities.isNotEmpty) 'capabilities': capabilities,
  };
}

/// 插件 manifest：包的身份、版本、兼容性、UI 入口与可用动作声明。
///
/// 解析入口是 [parsePluginManifest]；任何 error 级问题都会让宿主拒绝加载。
final class PluginManifest {
  const PluginManifest({
    required this.schemaVersion,
    required this.apiVersion,
    required this.id,
    required this.name,
    required this.version,
    required this.uses,
    this.provides = const <String>[],
    this.requiresComponents = const <String>[],
    this.hostFeatures = const <String>[],
    this.requiredCapabilities = const <String>[],
    this.kind = PluginKind.ui,
    this.render = PluginUiRender.declarative,
    this.uiPath,
    this.cleanupPath,
    this.permissions = const <String>[],
    this.networkHosts = const <String>[],
    this.runtimePath,
    this.scriptActions = const <String>[],
    this.description = '',
    this.changelog = '',
    this.iconPath,
    this.minAppVersion,
    this.compatibility = const PluginCompatibility(),
    this.dashboardContributionId,
    this.dashboardPanels = const <PluginDashboardPanel>[],
    this.fileOpeners = const <PluginFileOpener>[],
    this.visionPoints = const <PluginVisionPoint>[],
    this.visionDependsOn = const <String>[],
    this.native,
    this.satellite,
  });

  /// 支持的 manifest 结构版本区间。当前只有 1；未来升版本时把上限往上调，
  /// 旧插件声明的低版本仍然可以加载。
  static const int minSupportedSchemaVersion = 1;
  static const int supportedSchemaVersion = 1;

  /// 支持的宿主 API 版本区间。插件声明 `apiVersion` 时应落在区间内。
  static const int minSupportedApiVersion = 1;
  static const int supportedApiVersion = 1;

  static bool isSupportedSchemaVersion(int value) =>
      value >= minSupportedSchemaVersion && value <= supportedSchemaVersion;

  static bool isSupportedApiVersion(int value) =>
      value >= minSupportedApiVersion && value <= supportedApiVersion;

  final int schemaVersion;
  final int apiVersion;
  final String id;
  final String name;
  final PluginVersion version;

  /// 插件类型：有界面（[PluginKind.ui]）还是纯能力（[PluginKind.capability]）。
  ///
  /// 缺省为 [PluginKind.ui]，兼容只有 `uiKind` 的旧 manifest。
  final PluginKind kind;

  /// 有界面插件的渲染后端；[PluginKind.capability] 时无意义，固定按 declarative 存。
  final PluginUiRender render;

  /// 有界面插件是否有 UI 文档/脚本；能力插件恒为 false。
  bool get hasUi => kind == PluginKind.ui;

  /// 渲染包内 `ui.json` 的声明式界面。
  bool get isDeclarativeUi =>
      kind == PluginKind.ui && render == PluginUiRender.declarative;

  /// 由包内 QuickJS 返回组件树的脚本界面。
  bool get isScriptUi =>
      kind == PluginKind.ui && render == PluginUiRender.script;

  /// 无界面、只提供动作的能力插件。
  bool get isCapability => kind == PluginKind.capability;

  /// 包内 UI 文档的相对路径；能力插件与脚本界面为空。
  final String? uiPath;

  /// 包内清理规则 `cleanup.json` 的相对路径；为空表示插件不声明清理规则。
  final String? cleanupPath;

  /// 插件声明的权限 id；只接受 [kPluginPermissions] 里的值。
  final List<String> permissions;

  /// `network` 权限可访问的主机白名单；精确主机或 `*.example.com` 子域。
  final List<String> networkHosts;

  /// 由 manifest 生成的运行时权限策略。
  PluginPermissionPolicy get permissionPolicy => PluginPermissionPolicy(
    permissions: permissions.toSet(),
    networkHosts: networkHosts,
  );

  /// 包内 QuickJS 入口（相对路径，`.js`）；为空表示动作全部由宿主注册表实现。
  final String? runtimePath;

  /// 由包内脚本实现的动作名；与 [uses]（宿主动作）分开校验与调度。
  final List<String> scriptActions;

  /// 插件声明会调用的动作 id；宿主加载时逐个校验是否已注册。
  final List<String> uses;

  /// 插件作为能力提供者实现的宿主动作 id；每个 id 必须在 [scriptActions] 里
  /// 有同名实现，且不能同时出现在 [uses]。
  final List<String> provides;

  /// 插件运行前依赖的可选系统组件 id（应用目录中 `surfaces: [component]` 的条目，
  /// 例如 `cef` / `ffmpeg`）。宿主在组件未安装或当前平台没有制品时把插件视为
  /// 不可用，并提示先安装对应组件；provider 发现也会跳过这些插件。
  final List<String> requiresComponents;

  /// 插件要求宿主具备的 DSL / 运行时特性 id（`requires.hostFeatures`）。
  final List<String> hostFeatures;

  /// 插件正常运行所需的能力 id（`requires.capabilities`，如 `calendar.workday`）。
  /// 宿主发现没有可用提供者时会把插件标记为不可用并给出缺失原因。
  final List<String> requiredCapabilities;

  final String description;

  /// 当前版本的更新日志；纯文本，可按行分条，展示在插件市场与更新确认框。
  final String changelog;

  final String? iconPath;
  final PluginVersion? minAppVersion;
  final PluginCompatibility compatibility;

  /// 旧版关联已有大盘贡献的兼容字段；新插件应改用 [dashboardPanels]。
  final String? dashboardContributionId;

  /// 插件自带的数据大盘面板；宿主在安装/卸载后动态装配。
  final List<PluginDashboardPanel> dashboardPanels;

  /// 插件注册的文件打开方式；宿主在文件菜单里按后缀匹配并调用 [PluginFileOpener.action]。
  final List<PluginFileOpener> fileOpeners;

  /// 插件声明的千里眼观测点（`vision.points`）；千里眼宿主统一调度采集。
  final List<PluginVisionPoint> visionPoints;

  /// 插件运行前依赖的千里眼观测点 id（`vision.dependsOn`）；宿主保证这些点
  /// 被调度采集，并通过 `plugin.vision.get` 只读开放给该插件。
  final List<String> visionDependsOn;

  /// 插件自带的原生 sidecar；没有声明时为 null。
  final PluginNativeSpec? native;

  /// 插件需要在分身上运行的能力声明；没有声明时为 null。
  final PluginSatelliteSpec? satellite;

  /// 是否声明需要分身运行。
  bool get needsSatellite => satellite != null;

  Map<String, Object?> toJson() {
    return <String, Object?>{
      'schemaVersion': schemaVersion,
      'apiVersion': apiVersion,
      'id': id,
      'name': name,
      'version': version.toString(),
      'description': description,
      if (changelog.isNotEmpty) 'changelog': changelog,
      'icon': iconPath,
      'minAppVersion': minAppVersion?.toString(),
      'compatibility': compatibility.toJson(),
      'kind': kind.wire,
      if (kind == PluginKind.ui) 'render': render.wire,
      // 兼容别名：旧宿主只认 uiKind，过渡期与 kind/render 同时写出。
      if (kind == PluginKind.ui) 'uiKind': render.wire,
      if (permissions.isNotEmpty) 'permissions': permissions,
      if (networkHosts.isNotEmpty) 'networkHosts': networkHosts,
      if (runtimePath != null)
        'runtime': <String, Object?>{'entry': runtimePath},
      if (scriptActions.isNotEmpty) 'actions': scriptActions,
      if (provides.isNotEmpty) 'provides': provides,
      if (requiresComponents.isNotEmpty)
        'requiresComponents': requiresComponents,
      if (hostFeatures.isNotEmpty || requiredCapabilities.isNotEmpty)
        'requires': <String, Object?>{
          if (hostFeatures.isNotEmpty) 'hostFeatures': hostFeatures,
          if (requiredCapabilities.isNotEmpty)
            'capabilities': requiredCapabilities,
        },
      'ui': uiPath,
      if (cleanupPath != null) 'cleanup': cleanupPath,
      'uses': uses,
      if (satellite != null) 'satellite': satellite!.toJson(),
      if (dashboardContributionId != null || dashboardPanels.isNotEmpty)
        'dashboard': <String, Object?>{
          if (dashboardContributionId != null)
            'contributionId': dashboardContributionId,
          if (dashboardPanels.isNotEmpty)
            'panels': <Object?>[
              for (final panel in dashboardPanels) panel.toJson(),
            ],
        },
      if (fileOpeners.isNotEmpty)
        'fileOpeners': <Object?>[
          for (final opener in fileOpeners) opener.toJson(),
        ],
      if (visionPoints.isNotEmpty || visionDependsOn.isNotEmpty)
        'vision': <String, Object?>{
          if (visionDependsOn.isNotEmpty) 'dependsOn': visionDependsOn,
          if (visionPoints.isNotEmpty)
            'points': <Object?>[
              for (final point in visionPoints) point.toJson(),
            ],
        },
      if (native != null) 'native': native!.toJson(),
    };
  }
}

/// 解析 manifest。结构不可用或存在 error 时 `value` 为 null。
PluginDeserializeResult<PluginManifest> parsePluginManifest(Object? json) {
  const root = 'manifest';
  final issues = <PluginIssue>[];
  final map = asJsonMap(json);
  if (map == null) {
    issues.add(const PluginIssue(root, 'manifest 根节点必须是对象'));
    return PluginDeserializeResult<PluginManifest>(issues: issues);
  }

  final schemaVersion = readInt(
    map,
    'schemaVersion',
    path: root,
    issues: issues,
    required: true,
  );
  if (schemaVersion != null &&
      !PluginManifest.isSupportedSchemaVersion(schemaVersion)) {
    issues.add(
      PluginIssue(
        'manifest.schemaVersion',
        '不支持的 manifest schemaVersion「$schemaVersion」，只接受 '
            '${PluginManifest.minSupportedSchemaVersion}~'
            '${PluginManifest.supportedSchemaVersion}',
      ),
    );
  }

  final apiVersion = readInt(
    map,
    'apiVersion',
    path: root,
    issues: issues,
    required: true,
  );
  if (apiVersion != null && !PluginManifest.isSupportedApiVersion(apiVersion)) {
    issues.add(
      PluginIssue(
        'manifest.apiVersion',
        '不支持的 apiVersion「$apiVersion」，只接受 '
            '${PluginManifest.minSupportedApiVersion}~'
            '${PluginManifest.supportedApiVersion}',
      ),
    );
  }

  final id = readString(map, 'id', path: root, issues: issues, required: true);
  if (id != null && !isValidPluginId(id)) {
    issues.add(
      PluginIssue('manifest.id', '插件 id「$id」不合法（小写反向域名，如 com.dobuilder.motto）'),
    );
  }

  final name = readString(
    map,
    'name',
    path: root,
    issues: issues,
    required: true,
    maxRunes: 40,
  );

  final rawVersion = readString(
    map,
    'version',
    path: root,
    issues: issues,
    required: true,
  );
  final version = rawVersion == null
      ? null
      : PluginVersion.tryParse(rawVersion);
  if (rawVersion != null && version == null) {
    issues.add(
      const PluginIssue(
        'manifest.version',
        'version 必须是 major.minor.patch（如 1.0.0）',
      ),
    );
  }

  final description = readString(
    map,
    'description',
    path: root,
    issues: issues,
    maxRunes: 200,
  );

  final changelog = readString(
    map,
    'changelog',
    path: root,
    issues: issues,
    maxRunes: 4000,
  );

  final iconPath = readString(map, 'icon', path: root, issues: issues);
  if (iconPath != null && !isValidRelativePath(iconPath, extension: '.png')) {
    issues.add(
      const PluginIssue('manifest.icon', 'icon 必须是包内 .png 相对路径，且不能包含 ..'),
    );
  }

  final rawMinAppVersion = readString(
    map,
    'minAppVersion',
    path: root,
    issues: issues,
  );
  final minAppVersion = rawMinAppVersion == null
      ? null
      : PluginVersion.tryParse(rawMinAppVersion);
  if (rawMinAppVersion != null && minAppVersion == null) {
    issues.add(
      const PluginIssue(
        'manifest.minAppVersion',
        'minAppVersion 必须是 major.minor.patch',
      ),
    );
  }

  final parsedKind = _parsePluginKind(map, issues);
  final parsedRender = _parsePluginUiRender(map, issues);
  final kind = parsedKind ?? PluginKind.ui;
  final compatRender = _legacyUiKindRender(map, issues);
  final render = parsedRender ?? compatRender ?? PluginUiRender.declarative;
  if (parsedRender != null &&
      compatRender != null &&
      parsedRender != compatRender) {
    issues.add(
      const PluginIssue(
        'manifest.uiKind',
        'render 与 uiKind 不一致：过渡期两个字段必须表达同一个渲染后端',
      ),
    );
  }
  if (parsedRender != null && compatRender == null) {
    issues.add(
      const PluginIssue(
        'manifest.uiKind',
        '缺少兼容字段 uiKind：旧宿主会按 declarative 处理，过渡期请同时保留',
        severity: PluginIssueSeverity.warning,
      ),
    );
  }
  if (kind == PluginKind.capability && parsedRender != null) {
    issues.add(
      const PluginIssue(
        'manifest.render',
        'kind=capability 的插件不渲染界面，不能声明 render',
      ),
    );
  }

  final uiPath = readString(
    map,
    'ui',
    path: root,
    issues: issues,
    required: kind == PluginKind.ui && render == PluginUiRender.declarative,
  );
  if (uiPath != null) {
    if (kind == PluginKind.capability) {
      issues.add(
        const PluginIssue('manifest.ui', 'kind=capability 的插件没有界面，不能声明 ui'),
      );
    } else if (!isValidRelativePath(uiPath, extension: '.json')) {
      issues.add(
        const PluginIssue('manifest.ui', 'ui 必须是包内 .json 相对路径，且不能包含 ..'),
      );
    }
  }

  final cleanupPath = readString(
    map,
    'cleanup',
    path: root,
    issues: issues,
    maxRunes: 160,
  );
  if (cleanupPath != null &&
      !isValidRelativePath(cleanupPath, extension: '.json')) {
    issues.add(
      const PluginIssue(
        'manifest.cleanup',
        'cleanup 必须是包内 .json 相对路径，且不能包含 ..',
      ),
    );
  }

  final permissions = _parsePermissions(map, issues);
  final networkHosts = _parseNetworkHosts(map, issues, permissions);

  final uses = _parseUses(map, issues);
  final requiresComponents = _parseRequiresComponents(map, issues);
  final hostFeatures = _parseRequiresHostFeatures(map, issues);
  final requiredCapabilities = _parseRequiresCapabilities(map, issues);

  final native = _parseNative(map, issues, permissions);
  final satellite = _parseSatellite(map, issues);
  if (satellite != null && !permissions.contains('satellite')) {
    issues.add(
      const PluginIssue(
        'manifest.satellite',
        '声明 satellite 时必须在 permissions 中同时声明 satellite 权限',
      ),
    );
  }
  if (satellite == null && permissions.contains('satellite')) {
    issues.add(
      const PluginIssue(
        'manifest.permissions',
        '声明了 satellite 权限但缺少 satellite 配置块',
      ),
    );
  }

  final runtimePath = _parseRuntime(map, issues);
  _validatePermissionUsage(
    permissions: permissions,
    uses: uses,
    native: native,
    hasRuntime: runtimePath != null,
    issues: issues,
  );
  final scriptActions = _parseScriptActions(map, issues, runtimePath);
  final provides = _parseProvides(
    map,
    issues,
    scriptActions: scriptActions,
    uses: uses,
  );
  if (kind == PluginKind.ui &&
      render == PluginUiRender.script &&
      runtimePath == null) {
    issues.add(
      const PluginIssue(
        'manifest.runtime.entry',
        'render=script 时必须声明 runtime.entry（QuickJS 入口）',
      ),
    );
  }
  if (runtimePath != null && scriptActions.isEmpty) {
    issues.add(
      const PluginIssue(
        'manifest.actions',
        '声明了 runtime.entry 但没有 actions，脚本不会被调用',
        severity: PluginIssueSeverity.warning,
      ),
    );
  }
  if (kind == PluginKind.capability &&
      uses.isEmpty &&
      scriptActions.isEmpty &&
      provides.isEmpty &&
      native == null) {
    issues.add(
      const PluginIssue(
        'manifest.kind',
        'kind=capability 的插件至少要声明 uses / actions / provides / native 之一',
      ),
    );
  }
  final duplicated = scriptActions.where(uses.contains).toList(growable: false);
  if (duplicated.isNotEmpty) {
    issues.add(
      PluginIssue(
        'manifest.actions',
        '动作「${duplicated.join('、')}」同时声明在 uses 与 actions 里，'
            '请只保留一个来源（宿主实现走 uses，脚本实现走 actions）',
      ),
    );
  }

  final compatibility = PluginCompatibility.parse(
    map['compatibility'],
    path: 'manifest.compatibility',
    issues: issues,
  );

  final dashboard = _parseDashboard(
    map,
    issues,
    declaredActions: <String>{...uses, ...scriptActions},
  );
  final fileOpeners = _parseFileOpeners(
    map,
    issues,
    declaredActions: <String>{...uses, ...scriptActions},
  );

  _warnUnknownKeys(
    map,
    const <String>{
      'schemaVersion',
      'apiVersion',
      'id',
      'name',
      'version',
      'description',
      'changelog',
      'icon',
      'minAppVersion',
      'hostApiVersion',
      'uiSchemaVersion',
      'compatibility',
      'kind',
      'render',
      'ui',
      'cleanup',
      'uses',
      'provides',
      'requiresComponents',
      'requires',
      'dashboard',
      'fileOpeners',
      'vision',
      'uiKind',
      'permissions',
      'networkHosts',
      'runtime',
      'actions',
      'native',
      'satellite',
    },
    root,
    issues,
  );

  final visionPoints = parsePluginVisionPoints(
    map,
    issues,
    declaredActions: <String>{...uses, ...scriptActions},
  );
  final visionDependsOn = parsePluginVisionDependsOn(map, issues);

  if (issues.any((issue) => issue.isError)) {
    return PluginDeserializeResult<PluginManifest>(issues: issues);
  }

  return PluginDeserializeResult<PluginManifest>(
    value: PluginManifest(
      schemaVersion: schemaVersion!,
      apiVersion: apiVersion!,
      id: id!,
      name: name!,
      version: version!,
      uiPath: uiPath,
      cleanupPath: cleanupPath,
      uses: uses,
      provides: provides,
      requiresComponents: requiresComponents,
      hostFeatures: hostFeatures,
      requiredCapabilities: requiredCapabilities,
      kind: kind,
      render: render,
      permissions: permissions,
      networkHosts: networkHosts,
      runtimePath: runtimePath,
      scriptActions: scriptActions,
      description: description ?? '',
      changelog: changelog ?? '',
      iconPath: iconPath,
      minAppVersion: minAppVersion,
      compatibility: compatibility,
      dashboardContributionId: dashboard.contributionId,
      dashboardPanels: dashboard.panels,
      fileOpeners: fileOpeners,
      visionPoints: visionPoints,
      visionDependsOn: visionDependsOn,
      native: native,
      satellite: satellite,
    ),
    issues: issues,
  );
}

PluginKind? _parsePluginKind(
  Map<String, Object?> map,
  List<PluginIssue> issues,
) {
  final raw = readString(map, 'kind', path: 'manifest', issues: issues);
  if (raw == null) {
    return null;
  }
  final parsed = PluginKind.tryParse(raw);
  if (parsed == null) {
    issues.add(
      PluginIssue('manifest.kind', '未知 kind「$raw」，只允许 ui / capability'),
    );
  }
  return parsed;
}

PluginUiRender? _parsePluginUiRender(
  Map<String, Object?> map,
  List<PluginIssue> issues,
) {
  final raw = readString(map, 'render', path: 'manifest', issues: issues);
  if (raw == null) {
    return null;
  }
  final parsed = PluginUiRender.tryParse(raw);
  if (parsed == null) {
    issues.add(
      PluginIssue(
        'manifest.render',
        '未知 render「$raw」，只允许 declarative / script',
      ),
    );
  }
  return parsed;
}

/// 旧 `uiKind` 的兼容映射。
///
/// 已移除的两个形态直接报 error：`builtin` 的内置页面通道已删除，`web` 从未开放。
PluginUiRender? _legacyUiKindRender(
  Map<String, Object?> map,
  List<PluginIssue> issues,
) {
  final raw = readString(map, 'uiKind', path: 'manifest', issues: issues);
  if (raw == null) {
    return null;
  }
  switch (raw) {
    case 'declarative':
      return PluginUiRender.declarative;
    case 'script':
      return PluginUiRender.script;
    case 'builtin':
      issues.add(
        const PluginIssue(
          'manifest.uiKind',
          '内置页面形态（uiKind=builtin）已移除，请改用 declarative 或 script',
        ),
      );
      return null;
    case 'web':
      issues.add(
        const PluginIssue(
          'manifest.uiKind',
          'web 形态（uiKind=web）已移除，请改用 declarative 或 script',
        ),
      );
      return null;
    default:
      issues.add(
        PluginIssue(
          'manifest.uiKind',
          '未知 uiKind「$raw」，只允许 declarative / script',
        ),
      );
      return null;
  }
}

List<String> _parseUses(Map<String, Object?> map, List<PluginIssue> issues) {
  final raw = map['uses'];
  if (raw == null) {
    issues.add(const PluginIssue('manifest.uses', '缺少必填字段「uses」'));
    return const <String>[];
  }
  final list = asJsonList(raw);
  if (list == null) {
    issues.add(const PluginIssue('manifest.uses', 'uses 必须是数组'));
    return const <String>[];
  }
  if (list.isEmpty) {
    // 纯展示页可以没有任何动作（例如只有静态说明的插件）。
    return const <String>[];
  }
  final result = <String>[];
  for (var index = 0; index < list.length; index++) {
    final rawId = list[index];
    if (rawId is! String) {
      issues.add(
        PluginIssue(indexPath('manifest.uses', index), '动作 id 必须是字符串'),
      );
      continue;
    }
    final id = rawId.trim();
    if (!isValidActionId(id)) {
      issues.add(
        PluginIssue(
          indexPath('manifest.uses', index),
          '动作 id「$rawId」不合法（如 motto.load）',
        ),
      );
      continue;
    }
    if (result.contains(id)) {
      issues.add(
        PluginIssue(
          indexPath('manifest.uses', index),
          '动作「$id」重复声明',
          severity: PluginIssueSeverity.warning,
        ),
      );
      continue;
    }
    result.add(id);
  }
  return result;
}

final RegExp _requiredComponentIdPattern = RegExp(r'^[a-z][a-z0-9_-]*$');

List<String> _parseRequiresComponents(
  Map<String, Object?> map,
  List<PluginIssue> issues,
) {
  final raw = map['requiresComponents'];
  if (raw == null) {
    return const <String>[];
  }
  const root = 'manifest.requiresComponents';
  final list = asJsonList(raw);
  if (list == null) {
    issues.add(const PluginIssue(root, 'requiresComponents 必须是数组'));
    return const <String>[];
  }
  final result = <String>[];
  for (var index = 0; index < list.length; index++) {
    final value = list[index];
    final path = indexPath(root, index);
    if (value is! String) {
      issues.add(PluginIssue(path, '前置组件 id 必须是字符串'));
      continue;
    }
    final id = value.trim();
    if (!_requiredComponentIdPattern.hasMatch(id)) {
      issues.add(PluginIssue(path, '前置组件 id「$value」不合法（如 cef）'));
      continue;
    }
    if (result.contains(id)) {
      issues.add(
        PluginIssue(
          path,
          '前置组件「$id」重复声明',
          severity: PluginIssueSeverity.warning,
        ),
      );
      continue;
    }
    result.add(id);
  }
  return List<String>.unmodifiable(result);
}

final RegExp _hostFeaturePattern = RegExp(r'^[a-z][A-Za-z0-9._-]*$');

List<String> _parseRequiresHostFeatures(
  Map<String, Object?> map,
  List<PluginIssue> issues,
) {
  final raw = map['requires'];
  if (raw == null) {
    return const <String>[];
  }
  const root = 'manifest.requires';
  final requires = asJsonMap(raw);
  if (requires == null) {
    issues.add(const PluginIssue(root, 'requires 必须是对象'));
    return const <String>[];
  }
  _warnUnknownKeys(
    requires,
    const <String>{'hostFeatures', 'capabilities'},
    root,
    issues,
  );
  final rawFeatures = requires['hostFeatures'];
  if (rawFeatures == null) {
    return const <String>[];
  }
  const featuresRoot = 'manifest.requires.hostFeatures';
  final list = asJsonList(rawFeatures);
  if (list == null) {
    issues.add(const PluginIssue(featuresRoot, 'hostFeatures 必须是数组'));
    return const <String>[];
  }
  if (list.length > 32) {
    issues.add(const PluginIssue(featuresRoot, 'hostFeatures 最多 32 项'));
  }
  final result = <String>[];
  for (var index = 0; index < list.length; index++) {
    final value = list[index];
    final path = indexPath(featuresRoot, index);
    if (value is! String) {
      issues.add(PluginIssue(path, '宿主特性 id 必须是字符串'));
      continue;
    }
    final feature = value.trim();
    if (feature.isEmpty ||
        feature.runes.length > 64 ||
        !_hostFeaturePattern.hasMatch(feature)) {
      issues.add(
        PluginIssue(path, '宿主特性 id「$value」不合法（如 ui.action.multi）'),
      );
      continue;
    }
    if (!kSupportedHostFeatures.contains(feature)) {
      issues.add(
        PluginIssue(
          path,
          '宿主不支持特性「$feature」，请升级宿主或移除声明',
        ),
      );
      continue;
    }
    if (result.contains(feature)) {
      issues.add(
        PluginIssue(
          path,
          '宿主特性「$feature」重复声明',
          severity: PluginIssueSeverity.warning,
        ),
      );
      continue;
    }
    result.add(feature);
  }
  return List<String>.unmodifiable(result);
}

List<String> _parseRequiresCapabilities(
  Map<String, Object?> map,
  List<PluginIssue> issues,
) {
  final raw = map['requires'];
  if (raw == null) {
    return const <String>[];
  }
  final requires = asJsonMap(raw);
  if (requires == null) {
    return const <String>[];
  }
  const root = 'manifest.requires.capabilities';
  final rawCapabilities = requires['capabilities'];
  if (rawCapabilities == null) {
    return const <String>[];
  }
  final list = asJsonList(rawCapabilities);
  if (list == null) {
    issues.add(const PluginIssue(root, 'capabilities 必须是数组'));
    return const <String>[];
  }
  if (list.length > 16) {
    issues.add(const PluginIssue(root, 'capabilities 最多 16 项'));
  }
  final result = <String>[];
  for (var index = 0; index < list.length; index += 1) {
    final value = list[index];
    final path = indexPath(root, index);
    if (value is! String) {
      issues.add(PluginIssue(path, '能力 id 必须是字符串'));
      continue;
    }
    final capability = value.trim();
    if (capability.isEmpty ||
        capability.runes.length > 128 ||
        !_hostFeaturePattern.hasMatch(capability)) {
      issues.add(
        PluginIssue(path, '能力 id「$value」不合法（如 calendar.workday）'),
      );
      continue;
    }
    if (result.contains(capability)) {
      issues.add(
        PluginIssue(
          path,
          '能力「$capability」重复声明',
          severity: PluginIssueSeverity.warning,
        ),
      );
      continue;
    }
    result.add(capability);
  }
  return List<String>.unmodifiable(result);
}

List<String> _parseProvides(
  Map<String, Object?> map,
  List<PluginIssue> issues, {
  required List<String> scriptActions,
  required List<String> uses,
}) {
  final raw = map['provides'];
  if (raw == null) {
    return const <String>[];
  }
  const root = 'manifest.provides';
  final list = asJsonList(raw);
  if (list == null) {
    issues.add(const PluginIssue(root, 'provides 必须是数组'));
    return const <String>[];
  }
  final result = <String>[];
  for (var index = 0; index < list.length; index++) {
    final value = list[index];
    final path = indexPath(root, index);
    if (value is! String) {
      issues.add(PluginIssue(path, '提供的动作 id 必须是字符串'));
      continue;
    }
    final id = value.trim();
    if (!kPluginProvidedActions.contains(id)) {
      issues.add(
        PluginIssue(
          path,
          '动作「$id」暂不支持由插件提供（可用：${kPluginProvidedActions.join('、')}）',
        ),
      );
      continue;
    }
    if (result.contains(id)) {
      issues.add(
        PluginIssue(
          path,
          '提供的动作「$id」重复声明',
          severity: PluginIssueSeverity.warning,
        ),
      );
      continue;
    }
    if (uses.contains(id)) {
      issues.add(
        PluginIssue(path, '动作「$id」不能同时出现在 provides 与 uses 里（提供者应实现自己的动作）'),
      );
      continue;
    }
    if (!scriptActions.contains(id)) {
      issues.add(PluginIssue(path, '提供的动作「$id」必须在 manifest.actions 里有同名实现'));
      continue;
    }
    result.add(id);
  }
  return List<String>.unmodifiable(result);
}

PluginSatelliteSpec? _parseSatellite(
  Map<String, Object?> map,
  List<PluginIssue> issues,
) {
  final raw = map['satellite'];
  if (raw == null) {
    return null;
  }
  const root = 'manifest.satellite';
  final satelliteMap = asJsonMap(raw);
  if (satelliteMap == null) {
    issues.add(const PluginIssue(root, 'satellite 必须是对象'));
    return null;
  }
  _warnUnknownKeys(
    satelliteMap,
    const <String>{'platforms', 'capabilities', 'privilege', 'reason'},
    root,
    issues,
  );
  final platforms = <String>[];
  final rawPlatforms = satelliteMap['platforms'];
  final platformList = asJsonList(rawPlatforms);
  if (platformList == null || platformList.isEmpty) {
    issues.add(const PluginIssue('$root.platforms', 'platforms 必须是非空数组'));
  } else if (platformList.length > 3) {
    issues.add(const PluginIssue('$root.platforms', 'platforms 最多 3 项'));
  } else {
    for (var index = 0; index < platformList.length; index++) {
      final path = '$root.platforms[$index]';
      final platform = '${platformList[index] ?? ''}'.trim().toLowerCase();
      if (!PluginSatelliteSpec.supportedPlatforms.contains(platform)) {
        issues.add(
          PluginIssue(path, '不支持的分身平台「$platform」，只允许 linux / macos / windows'),
        );
        continue;
      }
      if (platforms.contains(platform)) {
        issues.add(PluginIssue(path, '平台「$platform」重复声明'));
        continue;
      }
      platforms.add(platform);
    }
  }
  final capabilities = <String>[];
  final rawCapabilities = satelliteMap['capabilities'];
  final capabilityList = asJsonList(rawCapabilities);
  if (capabilityList == null || capabilityList.isEmpty) {
    issues.add(const PluginIssue('$root.capabilities', 'capabilities 必须是非空数组'));
  } else if (capabilityList.length > 32) {
    issues.add(const PluginIssue('$root.capabilities', 'capabilities 最多 32 项'));
  } else {
    final seen = <String>{};
    for (var index = 0; index < capabilityList.length; index++) {
      final path = '$root.capabilities[$index]';
      final capability = '${capabilityList[index] ?? ''}'.trim();
      if (!RegExp(r'^[a-z][a-z0-9_.-]{0,63}$').hasMatch(capability)) {
        issues.add(
          PluginIssue(path, '能力 id「$capability」不合法（小写字母开头，可含 . _ -，最长 64）'),
        );
        continue;
      }
      if (!seen.add(capability)) {
        issues.add(PluginIssue(path, '能力「$capability」重复声明'));
        continue;
      }
      capabilities.add(capability);
    }
  }
  final privilegeRaw = readString(
    satelliteMap,
    'privilege',
    path: root,
    issues: issues,
    maxRunes: 20,
  );
  final privilege = (privilegeRaw ?? 'user').trim().toLowerCase();
  if (!PluginSatelliteSpec.supportedPrivileges.contains(privilege)) {
    issues.add(
      PluginIssue('$root.privilege', 'privilege 只允许 user / root'),
    );
  }
  final reason = readString(
    satelliteMap,
    'reason',
    path: root,
    issues: issues,
    maxRunes: 300,
  );
  return PluginSatelliteSpec(
    platforms: List<String>.unmodifiable(platforms),
    capabilities: List<String>.unmodifiable(capabilities),
    privilege: privilege,
    reason: (reason ?? '').trim(),
  );
}

PluginNativeSpec? _parseNative(
  Map<String, Object?> map,
  List<PluginIssue> issues,
  List<String> permissions,
) {
  final raw = map['native'];
  if (raw == null) {
    return null;
  }
  const root = 'manifest.native';
  final nativeMap = asJsonMap(raw);
  if (nativeMap == null) {
    issues.add(const PluginIssue(root, 'native 必须是对象'));
    return null;
  }
  final kind = readString(
    nativeMap,
    'kind',
    path: root,
    issues: issues,
    required: true,
    maxRunes: 20,
  );
  if (kind != null && kind != 'sidecar') {
    issues.add(
      PluginIssue(
        '$root.kind',
        kind == 'dll'
            ? '进程内 DLL 暂不支持，原生插件必须使用 kind=sidecar'
            : '未知 native.kind「$kind」，只允许 sidecar',
      ),
    );
  }
  final abiVersion = readInt(
    nativeMap,
    'abiVersion',
    path: root,
    issues: issues,
    required: true,
  );
  if (abiVersion != null && abiVersion != kSupportedNativeAbiVersion) {
    issues.add(
      PluginIssue(
        '$root.abiVersion',
        'native ABI $abiVersion 不受支持，只接受 $kSupportedNativeAbiVersion',
      ),
    );
  }

  final artifacts = <PluginNativeArtifact>[];
  final rawArtifacts = nativeMap['artifacts'];
  final artifactList = asJsonList(rawArtifacts);
  if (artifactList == null || artifactList.isEmpty) {
    issues.add(const PluginIssue('$root.artifacts', 'artifacts 必须是非空数组'));
  } else if (artifactList.length > 4) {
    issues.add(const PluginIssue('$root.artifacts', '一个插件最多声明 4 个原生产物'));
  } else {
    final seen = <String>{};
    for (var index = 0; index < artifactList.length; index++) {
      final path = indexPath('$root.artifacts', index);
      final artifactMap = asJsonMap(artifactList[index]);
      if (artifactMap == null) {
        issues.add(PluginIssue(path, '原生产物必须是对象'));
        continue;
      }
      final platform = readString(
        artifactMap,
        'platform',
        path: path,
        issues: issues,
        required: true,
        maxRunes: 20,
      );
      final arch = readString(
        artifactMap,
        'arch',
        path: path,
        issues: issues,
        required: true,
        maxRunes: 20,
      );
      final entry = readString(
        artifactMap,
        'entry',
        path: path,
        issues: issues,
        required: true,
        maxRunes: 160,
      );
      final sha256 = readString(
        artifactMap,
        'sha256',
        path: path,
        issues: issues,
        maxRunes: 64,
      );
      final platformId = platform?.trim() ?? '';
      if (platformId.isNotEmpty &&
          (!isValidPlatformId(platformId) ||
              !kPluginHostDesktopPlatformIds.contains(platformId))) {
        issues.add(
          PluginIssue(childPath(path, 'platform'), '平台「$platform」不是桌面主终端平台'),
        );
        continue;
      }
      final archId = arch?.trim() ?? '';
      if (archId.isNotEmpty && archId != 'x64' && archId != 'arm64') {
        issues.add(PluginIssue(childPath(path, 'arch'), '架构只允许 x64 / arm64'));
        continue;
      }
      if (entry != null) {
        final normalized = entry.trim();
        final windowsEntry = platformId == 'windows';
        final valid =
            isValidRelativePath(normalized) &&
            (windowsEntry
                ? normalized.toLowerCase().endsWith('.exe')
                : !normalized.toLowerCase().endsWith('.exe'));
        if (!valid) {
          issues.add(
            PluginIssue(
              childPath(path, 'entry'),
              windowsEntry
                  ? 'Windows sidecar 必须是包内 .exe 相对路径'
                  : 'sidecar 必须是包内可执行相对路径（非 .exe）',
            ),
          );
        }
      }
      if (sha256 != null &&
          sha256.trim().isNotEmpty &&
          !RegExp(r'^[0-9a-f]{64}$').hasMatch(sha256.trim())) {
        issues.add(
          PluginIssue(childPath(path, 'sha256'), 'sha256 必须是 64 位小写十六进制'),
        );
      }
      final key = '$platformId/$archId';
      if (platformId.isNotEmpty && archId.isNotEmpty && !seen.add(key)) {
        issues.add(PluginIssue(path, '同一平台/架构的产物重复声明：$key'));
      }
      if (platformId.isNotEmpty && archId.isNotEmpty && entry != null) {
        artifacts.add(
          PluginNativeArtifact(
            platform: platformId,
            arch: archId,
            entry: entry.trim(),
            sha256: (sha256 ?? '').trim(),
          ),
        );
      }
      _warnUnknownKeys(
        artifactMap,
        const <String>{'platform', 'arch', 'entry', 'sha256'},
        path,
        issues,
      );
    }
  }

  final capabilities = <String>[];
  final rawCapabilities = nativeMap['capabilities'];
  if (rawCapabilities != null) {
    final list = asJsonList(rawCapabilities);
    if (list == null) {
      issues.add(const PluginIssue('$root.capabilities', 'capabilities 必须是数组'));
    } else {
      for (var index = 0; index < list.length; index++) {
        final value = list[index];
        if (value is! String) {
          issues.add(
            PluginIssue(indexPath('$root.capabilities', index), '能力 id 必须是字符串'),
          );
          continue;
        }
        final id = value.trim();
        if (!kPluginPermissions.contains(id)) {
          issues.add(
            PluginIssue(indexPath('$root.capabilities', index), '未知能力「$id」'),
          );
          continue;
        }
        if (!permissions.contains(id)) {
          issues.add(
            PluginIssue(
              indexPath('$root.capabilities', index),
              '能力「$id」必须在 manifest.permissions 里声明',
            ),
          );
          continue;
        }
        if (!capabilities.contains(id)) {
          capabilities.add(id);
        }
      }
    }
  }

  _warnUnknownKeys(
    nativeMap,
    const <String>{'kind', 'abiVersion', 'artifacts', 'capabilities'},
    root,
    issues,
  );

  if (issues.any((issue) => issue.isError && issue.path.startsWith(root))) {
    return null;
  }
  return PluginNativeSpec(
    kind: kind ?? 'sidecar',
    abiVersion: abiVersion ?? kSupportedNativeAbiVersion,
    artifacts: List<PluginNativeArtifact>.unmodifiable(artifacts),
    capabilities: List<String>.unmodifiable(capabilities),
  );
}

/// 校验权限声明与实际使用面一致：
/// - `library.shared` 是 `library` 的扩展，必须同时声明 `library`；
/// - 未被任何 `uses` 动作、脚本桥或原生能力消费的权限只给 warning（旧包仍可读，
///   但提示作者收紧声明；发布校验可据此拒绝新包）。
void _validatePermissionUsage({
  required List<String> permissions,
  required List<String> uses,
  required PluginNativeSpec? native,
  required bool hasRuntime,
  required List<PluginIssue> issues,
}) {
  if (permissions.contains('library.shared') &&
      !permissions.contains('library')) {
    issues.add(
      const PluginIssue(
        'manifest.permissions',
        '声明 library.shared 时必须同时声明 permissions 里的 library',
      ),
    );
  }
  if (permissions.isEmpty) {
    return;
  }
  final effective = <String>{};
  for (final action in uses) {
    final spec = pluginHostActionById(action);
    if (spec != null) {
      effective.addAll(spec.permissions);
    }
  }
  if (native != null) {
    effective.addAll(native.capabilities);
  }
  if (hasRuntime) {
    effective.addAll(kPluginScriptBridgePermissions);
  }
  for (final entry in kPluginDynamicPermissionActions.entries) {
    if (uses.any(entry.value.contains)) {
      effective.add(entry.key);
    }
  }
  for (final permission in permissions) {
    if (effective.contains(permission)) {
      continue;
    }
    issues.add(
      PluginIssue(
        'manifest.permissions',
        '权限「$permission」没有被任何 uses 动作、脚本桥或原生能力使用，'
            '可从 manifest.permissions 移除',
        severity: PluginIssueSeverity.warning,
      ),
    );
  }
}

List<String> _parsePermissions(
  Map<String, Object?> map,
  List<PluginIssue> issues,
) {
  final raw = map['permissions'];
  if (raw == null) {
    return const <String>[];
  }
  final list = asJsonList(raw);
  if (list == null) {
    issues.add(const PluginIssue('manifest.permissions', 'permissions 必须是数组'));
    return const <String>[];
  }
  final result = <String>[];
  for (var index = 0; index < list.length; index++) {
    final value = list[index];
    if (value is! String) {
      issues.add(
        PluginIssue(indexPath('manifest.permissions', index), '权限 id 必须是字符串'),
      );
      continue;
    }
    final id = value.trim();
    if (!kPluginPermissions.contains(id)) {
      issues.add(
        PluginIssue(
          indexPath('manifest.permissions', index),
          '未知权限「$value」，将被忽略',
          severity: PluginIssueSeverity.warning,
        ),
      );
      continue;
    }
    if (result.contains(id)) {
      issues.add(
        PluginIssue(
          indexPath('manifest.permissions', index),
          '权限「$id」重复声明',
          severity: PluginIssueSeverity.warning,
        ),
      );
      continue;
    }
    result.add(id);
  }
  return result;
}

List<String> _parseNetworkHosts(
  Map<String, Object?> map,
  List<PluginIssue> issues,
  List<String> permissions,
) {
  final raw = map['networkHosts'];
  if (raw == null) {
    if (permissions.contains('network')) {
      issues.add(
        const PluginIssue(
          'manifest.networkHosts',
          '声明了 network 权限但没有 networkHosts，脚本的网络请求会被全部拒绝',
          severity: PluginIssueSeverity.warning,
        ),
      );
    }
    return const <String>[];
  }
  final list = asJsonList(raw);
  if (list == null) {
    issues.add(
      const PluginIssue('manifest.networkHosts', 'networkHosts 必须是数组'),
    );
    return const <String>[];
  }
  final result = <String>[];
  for (var index = 0; index < list.length; index++) {
    final value = list[index];
    if (value is! String) {
      issues.add(
        PluginIssue(
          indexPath('manifest.networkHosts', index),
          '主机模式必须是字符串',
          severity: PluginIssueSeverity.warning,
        ),
      );
      continue;
    }
    final host = value.trim().toLowerCase();
    if (!isValidNetworkHostPattern(host)) {
      issues.add(
        PluginIssue(
          indexPath('manifest.networkHosts', index),
          '主机模式「$value」不合法（示例：api.example.com 或 *.example.com）',
          severity: PluginIssueSeverity.warning,
        ),
      );
      continue;
    }
    if (result.contains(host)) {
      issues.add(
        PluginIssue(
          indexPath('manifest.networkHosts', index),
          '主机模式「$host」重复声明',
          severity: PluginIssueSeverity.warning,
        ),
      );
      continue;
    }
    result.add(host);
  }
  if (result.isNotEmpty && !permissions.contains('network')) {
    issues.add(
      const PluginIssue(
        'manifest.networkHosts',
        '声明 networkHosts 时必须同时声明 permissions 里的 network',
        severity: PluginIssueSeverity.warning,
      ),
    );
  }
  return result;
}

String? _parseRuntime(Map<String, Object?> map, List<PluginIssue> issues) {
  final raw = map['runtime'];
  if (raw == null) {
    return null;
  }
  String? entry;
  if (raw is String) {
    entry = raw.trim();
  } else {
    final runtime = asJsonMap(raw);
    if (runtime == null) {
      issues.add(
        const PluginIssue('manifest.runtime', 'runtime 必须是对象或包内 .js 路径'),
      );
      return null;
    }
    entry = readString(
      runtime,
      'entry',
      path: 'manifest.runtime',
      issues: issues,
      required: true,
      maxRunes: 160,
    );
    _warnUnknownKeys(
      runtime,
      const <String>{'entry'},
      'manifest.runtime',
      issues,
    );
  }
  if (entry == null) {
    return null;
  }
  if (!isValidRelativePath(entry, extension: '.js')) {
    issues.add(
      const PluginIssue(
        'manifest.runtime.entry',
        'runtime.entry 必须是包内 .js 相对路径，且不能包含 ..',
      ),
    );
    return null;
  }
  return entry;
}

List<String> _parseScriptActions(
  Map<String, Object?> map,
  List<PluginIssue> issues,
  String? runtimePath,
) {
  final raw = map['actions'];
  if (raw == null) {
    return const <String>[];
  }
  final list = asJsonList(raw);
  if (list == null) {
    issues.add(const PluginIssue('manifest.actions', 'actions 必须是数组'));
    return const <String>[];
  }
  final result = <String>[];
  for (var index = 0; index < list.length; index++) {
    final value = list[index];
    if (value is! String) {
      issues.add(
        PluginIssue(indexPath('manifest.actions', index), '动作名必须是字符串'),
      );
      continue;
    }
    final id = value.trim();
    if (id == 'ui.close') {
      issues.add(
        PluginIssue(
          indexPath('manifest.actions', index),
          '「ui.close」由宿主保留，不能作为脚本动作',
        ),
      );
      continue;
    }
    if (!isValidScriptActionId(id)) {
      issues.add(
        PluginIssue(
          indexPath('manifest.actions', index),
          '动作名「$value」不合法（小写字母开头，可含数字、下划线与点）',
        ),
      );
      continue;
    }
    if (result.contains(id)) {
      issues.add(
        PluginIssue(
          indexPath('manifest.actions', index),
          '动作「$id」重复声明',
          severity: PluginIssueSeverity.warning,
        ),
      );
      continue;
    }
    result.add(id);
  }
  if (result.isNotEmpty && runtimePath == null) {
    issues.add(
      const PluginIssue(
        'manifest.actions',
        '声明 actions 时必须同时声明 runtime.entry（脚本入口）',
      ),
    );
  }
  return result;
}

final class _DashboardDeclaration {
  const _DashboardDeclaration({
    this.contributionId,
    this.panels = const <PluginDashboardPanel>[],
  });

  final String? contributionId;
  final List<PluginDashboardPanel> panels;
}

const int _maxDashboardPanels = 12;

final RegExp _panelIdPattern = RegExp(r'^[a-z][a-z0-9_.]{0,63}$');

final RegExp _dataSourceIdPattern = RegExp(
  r'^[A-Za-z0-9][A-Za-z0-9_.-]{0,95}$',
);

_DashboardDeclaration _parseDashboard(
  Map<String, Object?> map,
  List<PluginIssue> issues, {
  required Set<String> declaredActions,
}) {
  final raw = map['dashboard'];
  if (raw == null) {
    return const _DashboardDeclaration();
  }
  const root = 'manifest.dashboard';
  final dashboard = asJsonMap(raw);
  if (dashboard == null) {
    issues.add(const PluginIssue(root, 'dashboard 必须是对象'));
    return const _DashboardDeclaration();
  }
  final contributionId = readString(
    dashboard,
    'contributionId',
    path: root,
    issues: issues,
    maxRunes: 64,
  );
  final rawPanels = dashboard['panels'];
  final panels = <PluginDashboardPanel>[];
  if (rawPanels != null) {
    final list = asJsonList(rawPanels);
    if (list == null) {
      issues.add(const PluginIssue('$root.panels', 'panels 必须是数组'));
    } else if (list.length > _maxDashboardPanels) {
      issues.add(
        const PluginIssue('$root.panels', '一个插件最多声明 $_maxDashboardPanels 块面板'),
      );
    } else {
      final ids = <String>{};
      for (var index = 0; index < list.length; index++) {
        final panel = _parseDashboardPanel(
          list[index],
          indexPath('$root.panels', index),
          issues,
          declaredActions: declaredActions,
        );
        if (panel == null) {
          continue;
        }
        if (!ids.add(panel.id)) {
          issues.add(
            PluginIssue(
              indexPath('$root.panels', index),
              '面板 id「${panel.id}」重复声明',
            ),
          );
          continue;
        }
        panels.add(panel);
      }
    }
  }
  _warnUnknownKeys(
    dashboard,
    const <String>{'contributionId', 'panels'},
    root,
    issues,
  );
  return _DashboardDeclaration(
    contributionId: contributionId,
    panels: List<PluginDashboardPanel>.unmodifiable(panels),
  );
}

PluginDashboardPanel? _parseDashboardPanel(
  Object? raw,
  String path,
  List<PluginIssue> issues, {
  required Set<String> declaredActions,
}) {
  final map = asJsonMap(raw);
  if (map == null) {
    issues.add(PluginIssue(path, '面板必须是对象'));
    return null;
  }
  final id = readString(
    map,
    'id',
    path: path,
    issues: issues,
    required: true,
    maxRunes: 64,
  );
  if (id != null && !_panelIdPattern.hasMatch(id)) {
    issues.add(
      PluginIssue(childPath(path, 'id'), '面板 id「$id」不合法（小写字母开头，可含数字、下划线与点）'),
    );
  }
  final title = readString(
    map,
    'title',
    path: path,
    issues: issues,
    required: true,
    maxRunes: 40,
  );
  final description = readString(
    map,
    'description',
    path: path,
    issues: issues,
    maxRunes: 200,
  );
  final icon = readString(
    map,
    'icon',
    path: path,
    issues: issues,
    maxRunes: 32,
  );
  final group = readString(
    map,
    'group',
    path: path,
    issues: issues,
    maxRunes: 40,
  );
  final priority = readInt(map, 'priority', path: path, issues: issues) ?? 100;
  if (priority < 0 || priority > 1000) {
    issues.add(
      PluginIssue(childPath(path, 'priority'), 'priority 必须在 0~1000 之间'),
    );
  }

  final cardPath = readString(
    map,
    'card',
    path: path,
    issues: issues,
    maxRunes: 160,
  );
  if (cardPath != null && !isValidRelativePath(cardPath, extension: '.json')) {
    issues.add(
      PluginIssue(childPath(path, 'card'), 'card 必须是包内 .json 相对路径，且不能包含 ..'),
    );
  }
  final settingsPath = readString(
    map,
    'settings',
    path: path,
    issues: issues,
    maxRunes: 160,
  );
  if (settingsPath != null &&
      !isValidRelativePath(settingsPath, extension: '.json')) {
    issues.add(
      PluginIssue(
        childPath(path, 'settings'),
        'settings 必须是包内 .json 相对路径，且不能包含 ..',
      ),
    );
  }

  final rawDisplay = readString(
    map,
    'display',
    path: path,
    issues: issues,
    maxRunes: 20,
  );
  final parsedDisplay = rawDisplay == null
      ? null
      : PluginDashboardDisplay.tryParse(rawDisplay);
  if (rawDisplay != null && parsedDisplay == null) {
    issues.add(
      PluginIssue(
        childPath(path, 'display'),
        '未知 display「$rawDisplay」，只允许 '
        'number / progress / status / text / dsl',
      ),
    );
  }
  final display =
      parsedDisplay ??
      (cardPath == null
          ? PluginDashboardDisplay.text
          : PluginDashboardDisplay.dsl);
  if (display == PluginDashboardDisplay.dsl && cardPath == null) {
    issues.add(
      PluginIssue(childPath(path, 'card'), 'display=dsl 时必须声明包内卡片 card'),
    );
  }

  final dataSource = readString(
    map,
    'dataSource',
    path: path,
    issues: issues,
    maxRunes: 96,
  );
  if (dataSource != null && !_dataSourceIdPattern.hasMatch(dataSource)) {
    issues.add(
      PluginIssue(
        childPath(path, 'dataSource'),
        '数据源 id「$dataSource」不合法（字母/数字开头，只含字母、数字、下划线、点与连字符）',
      ),
    );
  }

  final metricIds = <String>[];
  final rawMetrics = map['metrics'];
  if (rawMetrics != null) {
    final list = asJsonList(rawMetrics);
    if (list == null) {
      issues.add(PluginIssue(childPath(path, 'metrics'), 'metrics 必须是数组'));
    } else {
      for (var index = 0; index < list.length; index++) {
        final value = list[index];
        if (value is! String || value.trim().isEmpty) {
          issues.add(
            PluginIssue(
              indexPath(childPath(path, 'metrics'), index),
              '指标 id 必须是非空字符串',
            ),
          );
          continue;
        }
        metricIds.add(value.trim());
      }
    }
  }

  final rawTick = map['tick'];
  PluginDashboardTick? tick;
  if (rawTick != null) {
    const tickPath = 'tick';
    final tickMap = asJsonMap(rawTick);
    if (tickMap == null) {
      issues.add(PluginIssue(childPath(path, tickPath), 'tick 必须是对象'));
    } else {
      final action = readString(
        tickMap,
        'action',
        path: childPath(path, tickPath),
        issues: issues,
        required: true,
        maxRunes: 64,
      );
      final interval =
          readInt(
            tickMap,
            'intervalSeconds',
            path: childPath(path, tickPath),
            issues: issues,
          ) ??
          PluginDashboardTick.defaultIntervalSeconds;
      if (action != null && !declaredActions.contains(action)) {
        issues.add(
          PluginIssue(
            childPath(childPath(path, tickPath), 'action'),
            'tick 动作「$action」没有在 uses 或 actions 里声明',
          ),
        );
      }
      if (interval < PluginDashboardTick.minIntervalSeconds ||
          interval > PluginDashboardTick.maxIntervalSeconds) {
        issues.add(
          PluginIssue(
            childPath(childPath(path, tickPath), 'intervalSeconds'),
            'intervalSeconds 必须在 '
            '${PluginDashboardTick.minIntervalSeconds}~'
            '${PluginDashboardTick.maxIntervalSeconds} 之间',
          ),
        );
      }
      if (action != null) {
        tick = PluginDashboardTick(
          action: action,
          intervalSeconds: interval
              .clamp(
                PluginDashboardTick.minIntervalSeconds,
                PluginDashboardTick.maxIntervalSeconds,
              )
              .toInt(),
        );
      }
    }
    _warnUnknownKeys(
      tickMap ?? const <String, Object?>{},
      const <String>{'action', 'intervalSeconds'},
      childPath(path, tickPath),
      issues,
    );
  }

  _warnUnknownKeys(
    map,
    const <String>{
      'id',
      'title',
      'description',
      'icon',
      'group',
      'priority',
      'display',
      'card',
      'settings',
      'metrics',
      'dataSource',
      'tick',
    },
    path,
    issues,
  );

  if (id == null || title == null) {
    return null;
  }
  return PluginDashboardPanel(
    id: id,
    title: title,
    description: description ?? '',
    icon: icon ?? 'dashboard',
    group: group ?? '',
    priority: priority,
    display: display,
    cardPath: cardPath,
    settingsPath: settingsPath,
    metricIds: List<String>.unmodifiable(metricIds),
    dataSource: dataSource,
    tick: tick,
  );
}

void _warnUnknownKeys(
  Map<String, Object?> map,
  Set<String> known,
  String path,
  List<PluginIssue> issues,
) {
  for (final key in map.keys) {
    if (!known.contains(key)) {
      issues.add(
        PluginIssue(
          childPath(path, key),
          '未知字段「$key」，将被忽略',
          severity: PluginIssueSeverity.warning,
        ),
      );
    }
  }
}

/// 插件声明的一种文件打开方式：匹配后缀后调用插件自己的动作。
final class PluginFileOpener {
  const PluginFileOpener({
    required this.id,
    required this.label,
    required this.extensions,
    required this.action,
  });

  /// 插件内唯一 id。
  final String id;

  /// 文件菜单里展示的打开方式名称。
  final String label;

  /// 匹配的文件后缀（小写、不带点）。
  final List<String> extensions;

  /// 被选中后调用的动作名；必须出现在 manifest.uses 或 actions 中。
  final String action;

  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'label': label,
    'extensions': extensions,
    'action': action,
  };
}

const int _maxFileOpeners = 12;
const int _maxFileOpenerExtensions = 64;
final RegExp _extensionPattern = RegExp(r'^[a-z0-9][a-z0-9+_-]{0,15}$');

List<PluginFileOpener> _parseFileOpeners(
  Map<String, Object?> map,
  List<PluginIssue> issues, {
  required Set<String> declaredActions,
}) {
  const root = 'manifest.fileOpeners';
  final raw = map['fileOpeners'];
  if (raw == null) {
    return const <PluginFileOpener>[];
  }
  final list = asJsonList(raw);
  if (list == null) {
    issues.add(const PluginIssue(root, 'fileOpeners 必须是数组'));
    return const <PluginFileOpener>[];
  }
  if (list.length > _maxFileOpeners) {
    issues.add(const PluginIssue(root, '一个插件最多声明 $_maxFileOpeners 个文件打开方式'));
    return const <PluginFileOpener>[];
  }
  final openers = <PluginFileOpener>[];
  final ids = <String>{};
  for (var index = 0; index < list.length; index++) {
    final path = indexPath(root, index);
    final entry = asJsonMap(list[index]);
    if (entry == null) {
      issues.add(PluginIssue(path, 'fileOpeners 的每一项必须是对象'));
      continue;
    }
    final id = readString(
      entry,
      'id',
      path: path,
      issues: issues,
      required: true,
      maxRunes: 64,
    );
    if (id != null && !_panelIdPattern.hasMatch(id)) {
      issues.add(
        PluginIssue(childPath(path, 'id'), 'id 不合法（小写字母开头，可含数字、下划线与点）'),
      );
    }
    final label = readString(
      entry,
      'label',
      path: path,
      issues: issues,
      required: true,
      maxRunes: 40,
    );
    final action = readString(
      entry,
      'action',
      path: path,
      issues: issues,
      required: true,
      maxRunes: 64,
    );
    if (action != null && !declaredActions.contains(action)) {
      issues.add(
        PluginIssue(
          childPath(path, 'action'),
          '动作「$action」没有在 uses 或 actions 里声明',
        ),
      );
    }
    final extensions = <String>[];
    final rawExtensions = entry['extensions'];
    if (rawExtensions == null) {
      issues.add(PluginIssue(childPath(path, 'extensions'), '缺少 extensions'));
    } else {
      final extList = asJsonList(rawExtensions);
      if (extList == null) {
        issues.add(
          PluginIssue(childPath(path, 'extensions'), 'extensions 必须是数组'),
        );
      } else if (extList.length > _maxFileOpenerExtensions) {
        issues.add(
          PluginIssue(
            childPath(path, 'extensions'),
            '单个打开方式最多匹配 $_maxFileOpenerExtensions 个后缀',
          ),
        );
      } else {
        for (var extIndex = 0; extIndex < extList.length; extIndex++) {
          final rawExt = extList[extIndex];
          final extPath = indexPath(childPath(path, 'extensions'), extIndex);
          if (rawExt is! String) {
            issues.add(PluginIssue(extPath, '后缀必须是字符串'));
            continue;
          }
          final normalized = rawExt.trim().toLowerCase().replaceFirst(
            RegExp(r'^\.'),
            '',
          );
          if (!_extensionPattern.hasMatch(normalized)) {
            issues.add(PluginIssue(extPath, '后缀「$rawExt」不合法'));
            continue;
          }
          if (!extensions.contains(normalized)) {
            extensions.add(normalized);
          }
        }
      }
    }
    _warnUnknownKeys(
      entry,
      const <String>{'id', 'label', 'extensions', 'action'},
      path,
      issues,
    );
    if (id == null || label == null || action == null) {
      continue;
    }
    if (!ids.add(id)) {
      issues.add(PluginIssue(path, '打开方式 id「$id」重复声明'));
      continue;
    }
    openers.add(
      PluginFileOpener(
        id: id,
        label: label,
        extensions: List<String>.unmodifiable(extensions),
        action: action,
      ),
    );
  }
  return List<PluginFileOpener>.unmodifiable(openers);
}
