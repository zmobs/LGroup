import 'dart:io';

import 'package:lgroup_app_core/app_core.dart';
import 'package:path/path.dart' as p;

import 'package:lgroup_plugin_engine/lgroup_plugin_engine.dart';

import '../apps/app_catalog_store.dart';
import 'host_component_service.dart';

/// CEF 可选组件的稳定 id（与应用目录里的定义 id 一致）。
const String kCefComponentId = 'cef';

/// 已安装 CEF 组件内部的目录布局约定。
final class CefComponentLayout {
  const CefComponentLayout({required this.rootPath, required this.platform});

  final String rootPath;
  final String platform;

  bool get _macos => platform == 'macos';

  String get runtimeDir =>
      _macos ? 'Release/Chromium Embedded Framework.framework' : 'Release';

  String get libraryPath => _macos
      ? '$runtimeDir/Chromium Embedded Framework'
      : 'Release/${platform == 'windows' ? 'libcef.dll' : 'libcef.so'}';

  String get resourcesDir => _macos ? '$runtimeDir/Resources' : 'Resources';

  String get localesDir => '$resourcesDir/locales';

  String absolute(String relative) {
    return p.joinAll(<String>[rootPath, ...relative.split('/')]);
  }

  String get runtimeDirPath => absolute(runtimeDir);

  String get libraryFilePath => absolute(libraryPath);

  String get resourcesDirPath => absolute(resourcesDir);

  String get localesDirPath => absolute(localesDir);

  /// 原生宿主进程相对路径（与运行库同目录）。
  String get hostExecutablePath => platform == 'windows'
      ? 'Release/lgroup_cef_host.exe'
      : 'Release/lgroup_cef_host';

  String get hostExecutableFilePath => absolute(hostExecutablePath);

  /// 宿主进程是否已部署到组件内。
  bool hasHostExecutable() => File(hostExecutableFilePath).existsSync();

  /// 缺失的关键相对路径（库文件、资源目录）。
  List<String> missingPaths() {
    final missing = <String>[];
    if (!File(libraryFilePath).existsSync()) {
      missing.add(libraryPath);
    }
    if (!Directory(resourcesDirPath).existsSync()) {
      missing.add(resourcesDir);
    }
    return missing;
  }

  /// CEF 运行所需的关键文件是否齐全（库文件与资源目录）。
  bool isComplete() => missingPaths().isEmpty;
}

/// 把随应用分发的原生 CEF 宿主进程部署到已安装 CEF 组件的 `Release/` 目录。
///
/// 组件制品本身是官方 CEF minimal 包，不含宿主 exe；宿主随桌面应用安装在
/// `lgroup.exe` 同目录（或由 `LGROUP_CEF_HOST` 指定），在安装组件或打开 CEF
/// 前复制到组件内与 `libcef.dll` 同目录，保证 CEF 子进程按 exe 目录解析运行时。
/// 返回组件内宿主 exe 的绝对路径；平台不支持或找不到宿主/写入失败返回 null。
String? deployCefHostIntoComponent({
  required String installDir,
  required String platform,
  String? hostSource,
}) {
  if (platform != 'windows') {
    return null;
  }
  final target = File(
    p.joinAll(<String>[installDir, 'Release', 'lgroup_cef_host.exe']),
  );
  if (target.existsSync()) {
    return target.path;
  }
  String? source;
  if (hostSource != null && File(hostSource).existsSync()) {
    source = hostSource;
  }
  if (source == null) {
    final override = Platform.environment['LGROUP_CEF_HOST'];
    if (override != null &&
        override.trim().isNotEmpty &&
        File(override.trim()).existsSync()) {
      source = override.trim();
    }
  }
  if (source == null) {
    final exeDir = File(Platform.resolvedExecutable).parent.path;
    final bundled = p.join(exeDir, 'lgroup_cef_host.exe');
    if (File(bundled).existsSync()) {
      source = bundled;
    }
  }
  if (source == null) {
    return null;
  }
  try {
    target.parent.createSync(recursive: true);
    File(source).copySync(target.path);
    return target.path;
  } on FileSystemException {
    return null;
  }
}

const String _browserPermission = 'component.browser';

PluginActionResult _permissionDenied() {
  return const PluginActionResult.failure(
    '插件没有声明 component.browser 权限',
    code: 'permission_denied',
  );
}

/// 宿主侧的 CEF 组件定位：只从应用目录里取签名定义。
class BrowserCefComponentLocator {
  const BrowserCefComponentLocator();

  AppCatalogStore? get _store => AppCatalogRegistry.current;

  AppDefinition? definition() {
    final store = _store;
    if (store == null) {
      return null;
    }
    for (final definition in store.definitions) {
      if (definition.id == kCefComponentId && definition.isComponent) {
        return definition;
      }
    }
    return null;
  }

  HostComponentService? service() {
    final store = _store;
    if (store == null) {
      return null;
    }
    return HostComponentService(
      installer: store.portableInstaller,
      platform: store.hostPlatform,
      arch: store.hostArch,
    );
  }

  HostComponentStatus? status() {
    final def = definition();
    final service = this.service();
    if (def == null || service == null) {
      return null;
    }
    return service.status(def);
  }

  String get _platform {
    final store = _store;
    if (store != null && store.hostPlatform.trim().isNotEmpty) {
      return store.hostPlatform.trim().toLowerCase();
    }
    if (Platform.isWindows) {
      return 'windows';
    }
    if (Platform.isMacOS) {
      return 'macos';
    }
    if (Platform.isLinux) {
      return 'linux';
    }
    return Platform.operatingSystem.toLowerCase();
  }

  /// 已安装 CEF 组件的内部布局；未安装时为空。
  CefComponentLayout? layout() {
    final dir = status()?.installDir;
    if (dir == null || dir.trim().isEmpty) {
      return null;
    }
    final platform = _platform;
    deployCefHostIntoComponent(installDir: dir, platform: platform);
    return CefComponentLayout(rootPath: dir, platform: platform);
  }
}

/// `browser.cef.status`
final class BrowserCefStatusHandler implements PluginActionHandler {
  BrowserCefStatusHandler({this.locator = const BrowserCefComponentLocator()});

  final BrowserCefComponentLocator locator;

  @override
  String get id => 'browser.cef.status';

  @override
  Future<PluginActionResult> invoke(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    if (!context.hasPermission(_browserPermission)) {
      return _permissionDenied();
    }
    final status = locator.status();
    if (status == null) {
      return const PluginActionResult.failure(
        '应用目录未就绪或没有 cef 组件定义，暂时无法查询 CEF 内核状态',
        code: 'component_unavailable',
      );
    }
    final layout = locator.layout();
    return PluginActionResult(
      state: <String, Object?>{
        'componentId': status.id,
        'componentVersion': status.version,
        'installed': status.installed,
        'supported': status.supported,
        'sizeBytes': status.sizeBytes,
        'executable': status.executable?.uri.pathSegments.last ?? '',
        'message': status.statusLabel,
        if (layout != null) 'runtimeDir': layout.runtimeDir,
        if (layout != null) 'runtimeReady': layout.isComplete(),
        if (layout != null) 'hostReady': layout.hasHostExecutable(),
        if (layout != null) 'missingPaths': layout.missingPaths(),
      },
    );
  }
}

/// `browser.cef.install`
final class BrowserCefInstallHandler
    implements PluginActionHandler, PluginActionTimeoutAware {
  BrowserCefInstallHandler({this.locator = const BrowserCefComponentLocator()});

  final BrowserCefComponentLocator locator;

  @override
  String get id => 'browser.cef.install';

  @override
  Duration get timeout => const Duration(seconds: 600);

  @override
  Future<PluginActionResult> invoke(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    if (!context.hasPermission(_browserPermission)) {
      return _permissionDenied();
    }
    final definition = locator.definition();
    final service = locator.service();
    if (definition == null || service == null) {
      return const PluginActionResult.failure(
        '应用目录里没有 cef 组件定义',
        code: 'component_unavailable',
      );
    }
    try {
      final state = await service.install(
        definition,
        onProgress: (phase, done, total) {
          final percent = total <= 0 ? -1 : (done * 100 / total).round();
          context.report(
            state: <String, Object?>{
              'installPhase': phase,
              'installProgress': percent,
            },
          );
        },
      );
      final layout = CefComponentLayout(
        rootPath: state.installDir,
        platform: service.platform,
      );
      deployCefHostIntoComponent(
        installDir: state.installDir,
        platform: service.platform,
      );
      return PluginActionResult(
        state: <String, Object?>{
          'installed': true,
          'componentVersion': state.version,
          'installDir': state.installDir,
          'installProgress': 100,
          'runtimeDir': layout.runtimeDir,
          'runtimeReady': layout.isComplete(),
          'hostReady': layout.hasHostExecutable(),
          'missingPaths': layout.missingPaths(),
        },
      );
    } on Object catch (error) {
      return PluginActionResult.failure(
        '安装 CEF 组件失败：$error',
        code: 'install_failed',
      );
    }
  }
}
