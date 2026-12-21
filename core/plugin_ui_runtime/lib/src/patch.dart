import 'package:dobuilder_plugin_core/plugin_core.dart';

/// 脚本 UI 的更新补丁。
///
/// MVP 只支持整棵树替换；后续可以在不破坏协议的前提下增加
/// `updateProps` / `insert` / `remove`。
sealed class PluginUiPatch {
  const PluginUiPatch();
}

final class PluginUiReplaceRoot extends PluginUiPatch {
  const PluginUiReplaceRoot({required this.root, this.title});

  final PluginUiNode root;
  final String? title;
}
