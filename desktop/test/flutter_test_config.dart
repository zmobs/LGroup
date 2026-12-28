import 'dart:async';

import 'package:lgroup_app_kit/services/plugins/plugin_ui_action_registry.dart';
import 'package:lgroup_plugin_engine/lgroup_plugin_engine.dart';

Future<void> testExecutable(FutureOr<void> Function() testMain) async {
  PluginHostActionRegistry.defaultRegistry = PluginUiActionRegistry.instance;
  await testMain();
}
