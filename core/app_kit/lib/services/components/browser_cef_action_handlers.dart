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
    return CefComponentLayout(rootPath: dir, platform: _platform);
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
      return PluginActionResult(
        state: <String, Object?>{
          'installed': true,
          'componentVersion': state.version,
          'installDir': state.installDir,
          'installProgress': 100,
          'runtimeDir': layout.runtimeDir,
          'runtimeReady': layout.isComplete(),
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
