import 'package:dobuilder_app_kit/services/plugins/app_plugin.dart';

/// 插件注册表：把目录里的「能力」绑定到主终端的界面入口。
///
/// 能力本身在 `services/plugins/plugin_descriptor.dart` 的 [PluginCatalog]；
/// 这里只补图标、页面与配置对话框。分身没有窗口，直接读目录与动作注册表，
/// 不经过这一层。新增插件时先登记目录，再在这里决定是否提供界面。
class PluginRegistry {
  PluginRegistry._();

  static final List<AppPlugin> all = <AppPlugin>[];

  static AppPlugin? byId(String id) {
    for (final plugin in all) {
      if (plugin.id == id) {
        return plugin;
      }
    }
    return null;
  }
}
