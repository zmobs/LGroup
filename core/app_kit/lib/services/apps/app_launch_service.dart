import 'package:dobuilder_app_core/app_core.dart';

import 'app_catalog_store.dart';

/// 应用启动分派：**便携包装的走便携执行器，系统装的走旧目录**。
///
/// 两条路的差别不能混：
/// - `jdk21` / `jadx` 解压在数据目录 `apps/store/`，入口与依赖环境由
///   [PortableAppExecutor] 解析（例如 `JAVA_HOME`），旧 `detectPaths` 是空的；
/// - 微信 / WorkBuddy 这类系统安装的应用仍靠 [AppCatalog.open] 走 `detectPaths`
///   与 `pathCommand`。
class AppLaunchService {
  AppLaunchService({
    required AppCatalogStore store,
    PortableAppExecutor? portableExecutor,
  }) : _store = store,
       _portableExecutor = portableExecutor ?? store.buildPortableExecutor();

  final AppCatalogStore _store;
  final PortableAppExecutor _portableExecutor;

  Future<AppOpenResult> open(AppDefinition definition) {
    if (!definition.launchable) {
      return Future<AppOpenResult>.value(
        const AppOpenResult(ok: false, message: '这个应用没有开放启动动作'),
      );
    }
    if (_store.hostArtifactOf(definition) != null ||
        _store.isPortableInstalled(definition)) {
      return _portableExecutor.launch(
        definition,
        platform: _store.hostPlatform,
        arch: _store.hostArch,
      );
    }
    return AppCatalog.open(
      managedAppView(definition),
      platform: AppManagerPlatformKey.of(_store.hostPlatform),
    );
  }
}

/// 把能力契约的平台 id（`windows` / `macos` / `linux`）映射成旧目录平台键。
abstract final class AppManagerPlatformKey {
  const AppManagerPlatformKey._();

  static String? of(String platform) => AppPlatforms.keyForWire(platform);
}
