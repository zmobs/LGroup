import 'dart:io';

import 'package:lgroup_app_core/app_core.dart';
import 'package:path/path.dart' as p;

import '../plugins/plugin_catalog_service.dart';

/// 一个可选系统组件的当前状态。
///
/// 「组件」就是不可启动的便携应用：定义、下载、sha256 校验、解包与去重都由
/// [PortableAppInstaller] 负责；这里只把结果翻译成组件语义（装了没、入口在哪、
/// 占多大）。
final class HostComponentStatus {
  const HostComponentStatus({
    required this.definition,
    required this.artifact,
    required this.state,
    required this.executable,
  });

  final AppDefinition definition;

  /// 当前平台/架构命中的产物；为空表示本机没有可用产物。
  final AppArtifact? artifact;

  /// 安装记录；为空表示没装（或安装标记损坏）。
  final InstallState? state;

  /// 已安装时可执行文件的绝对路径；未声明入口或文件缺失时为 null。
  final File? executable;

  String get id => definition.id;
  String get name => definition.name;
  String get version => definition.version;

  /// 当前平台是否有产物可装。
  bool get supported => artifact != null;

  /// 装了且入口文件存在，才算真的可用。
  bool get installed => state != null && executable != null;

  /// 产物大小（字节）；0 表示定义里没写。
  int get sizeBytes => artifact?.size ?? 0;

  /// 安装目录；未安装时为 null。
  String? get installDir => state?.installDir;

  String get statusLabel {
    if (installed) {
      return '已安装 · $version';
    }
    if (state != null) {
      return '安装不完整';
    }
    return supported ? '未安装' : '本机无可用产物';
  }
}

/// 可选系统组件的查询、安装与卸载。
///
/// 只做组件语义，不涉及任何具体能力（ffmpeg、7z 等）；能力本身由宿主动作
/// （`media.*`）在后续阶段接入。组件定义来自应用目录里 `surfaces: [component]`
/// 的条目，与普通应用共用同一份签名目录与安装器。
final class HostComponentService {
  const HostComponentService({
    required this.installer,
    required this.platform,
    required this.arch,
  });

  final PortableAppInstaller installer;

  /// 当前主机的产物平台 id（`windows` / `macos` / `linux`）。
  final String platform;

  /// 当前主机的架构 id（`x64` / `arm64`）。
  final String arch;

  /// 只挑组件定义；调用方还可以按订阅关系再过滤。
  static List<AppDefinition> componentsOf(Iterable<AppDefinition> definitions) {
    return List<AppDefinition>.unmodifiable(<AppDefinition>[
      for (final definition in definitions)
        if (definition.isComponent) definition,
    ]);
  }

  /// 当前平台可装、已安装或安装不完整的全部组件。
  List<HostComponentStatus> statuses(Iterable<AppDefinition> definitions) {
    return <HostComponentStatus>[
      for (final definition in componentsOf(definitions)) status(definition),
    ];
  }

  HostComponentStatus status(AppDefinition definition) {
    final artifact = definition.artifactFor(platform, arch);
    final state = installer.readState(definition.id, definition.version);
    File? executable;
    if (state != null && artifact != null) {
      final relative = artifact.executable.trim();
      if (relative.isNotEmpty) {
        final file = File(p.join(state.installDir, relative));
        if (file.existsSync()) {
          executable = file;
        }
      }
    }
    return HostComponentStatus(
      definition: definition,
      artifact: artifact,
      state: state,
      executable: executable,
    );
  }

  /// 安装组件；已装同一个 sha256 时直接返回，不重复下载。
  ///
  /// 产物必须声明 `sha256`；托管在 R2 且需要服务端票据的产物暂不支持，
  /// 定义里请用 `external` + 下载 URL（可多镜像）。
  Future<InstallState> install(
    AppDefinition definition, {
    AppInstallProgress? onProgress,
  }) async {
    if (!definition.isComponent) {
      throw PortableAppInstallException(
        '${definition.key} 不是组件定义（缺少 surfaces: [component]）',
      );
    }
    final state = await installer.install(
      definition,
      platform: platform,
      arch: arch,
      onProgress: onProgress,
    );
    await _reloadPlugins();
    return state;
  }

  Future<void> _reloadPlugins() async {
    try {
      await PluginCatalogService.instance.reload();
    } catch (_) {
      // 插件目录尚未初始化或加载失败时不影响组件安装结果。
    }
  }

  List<String> _dependentPlugins(String componentId) {
    return <String>[
      for (final entry in PluginCatalogService.instance.entries)
        if (entry.manifest.requiresComponents.contains(componentId))
          entry.manifest.id,
    ];
  }

  /// 卸载组件。
  ///
  /// 默认带反向依赖检查：仍有插件/应用声明依赖它时拒绝，避免装上后被悄悄删掉。
  /// 传入 [registry] 时用它做检查；不传时只检查 [others] 里声明的依赖。
  Future<bool> uninstall(
    AppDefinition definition, {
    AppRegistry? registry,
    Iterable<AppDefinition> others = const <AppDefinition>[],
    bool force = false,
  }) async {
    final dependentPlugins = _dependentPlugins(definition.id);
    if (dependentPlugins.isNotEmpty && !force) {
      throw PortableAppInstallException(
        '${definition.key} 仍被插件 ${dependentPlugins.join('、')} 依赖，已拒绝卸载',
      );
    }
    final removed = await installer.uninstall(
      definition.id,
      definition.version,
      registry:
          registry ??
          AppRegistry(
            builtin: <AppDefinition>[
              for (final other in others)
                if (other.source == AppSource.builtin) other,
            ],
            adminPublic: <AppDefinition>[
              for (final other in others)
                if (other.source == AppSource.adminPublic) other,
            ],
            personal: <AppDefinition>[
              for (final other in others)
                if (other.source == AppSource.personal) other,
            ],
          ),
      force: force,
    );
    if (removed) {
      await _reloadPlugins();
    }
    return removed;
  }
}
