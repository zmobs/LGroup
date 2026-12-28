import 'package:lgroup_app_core/app_core.dart';

import 'package:lgroup_plugin_engine/lgroup_plugin_engine.dart';

import '../apps/app_catalog_store.dart';
import 'host_component_service.dart';

/// CEF 可选组件的稳定 id（与应用目录里的定义 id 一致）。
const String kCefComponentId = 'cef';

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
    return PluginActionResult(
      state: <String, Object?>{
        'componentId': status.id,
        'componentVersion': status.version,
        'installed': status.installed,
        'supported': status.supported,
        'sizeBytes': status.sizeBytes,
        'executable': status.executable?.uri.pathSegments.last ?? '',
        'message': status.statusLabel,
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
      return PluginActionResult(
        state: <String, Object?>{
          'installed': true,
          'componentVersion': state.version,
          'installDir': state.installDir,
          'installProgress': 100,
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
