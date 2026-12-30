import 'package:flutter/foundation.dart';

import '../chat/inventory_service.dart';

/// 账号插件清单的只读内存视图：顶部快捷入口据此「跟随账号」。
///
/// 账号数据由 `AccountController` 的 `AccountDataStore` 维护（本地缓存 +
/// 远端刷新），这里只保存它最后一次下发的插件清单并广播变化；未登录、清单
/// 尚未加载或服务端旧版本不支持时为空，调用方回落到本机安装态。
final class PluginAccountInventory extends ChangeNotifier {
  PluginAccountInventory._();

  static final PluginAccountInventory instance = PluginAccountInventory._();

  Map<String, CloudPlugin> _plugins = const <String, CloudPlugin>{};
  bool _loaded = false;

  /// 是否已经拿到过账号清单（未登录时为 false）。
  bool get loaded => _loaded;

  /// 账号登记的全部插件（含停用项）。
  List<CloudPlugin> get plugins =>
      List<CloudPlugin>.unmodifiable(_plugins.values);

  CloudPlugin? pluginFor(String pluginId) => _plugins[pluginId];

  bool isAccountEnabled(String pluginId) => _plugins[pluginId]?.enabled == true;

  /// 用最新账号清单替换当前快照；null 表示账号已登出或清单不可用。
  void applyInventory(CloudInventory? inventory) {
    final next = <String, CloudPlugin>{
      if (inventory != null)
        for (final plugin in inventory.plugins) plugin.id: plugin,
    };
    final nextLoaded = inventory != null;
    if (_loaded == nextLoaded && _samePlugins(_plugins, next)) {
      return;
    }
    _plugins = Map<String, CloudPlugin>.unmodifiable(next);
    _loaded = nextLoaded;
    notifyListeners();
  }

  @visibleForTesting
  void resetForTest() {
    _plugins = const <String, CloudPlugin>{};
    _loaded = false;
    notifyListeners();
  }

  static bool _samePlugins(
    Map<String, CloudPlugin> left,
    Map<String, CloudPlugin> right,
  ) {
    if (left.length != right.length) {
      return false;
    }
    for (final entry in left.entries) {
      final other = right[entry.key];
      if (other == null ||
          other.enabled != entry.value.enabled ||
          other.installedVersion != entry.value.installedVersion ||
          other.source != entry.value.source) {
        return false;
      }
    }
    return true;
  }
}
