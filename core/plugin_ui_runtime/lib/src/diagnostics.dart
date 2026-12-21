import 'package:dobuilder_plugin_core/plugin_core.dart';

import 'limits.dart';
import 'script_ui.dart';

/// 统计组件树节点数（含根）；用于日志与调试。
int countPluginUiNodes(PluginUiNode root) {
  var total = 0;
  void walk(PluginUiNode node, PluginUiScriptLimits limits, int depth) {
    total++;
    if (depth > limits.maxDepth || total > limits.maxNodes) {
      return;
    }
    for (final child in node.children) {
      walk(child, limits, depth + 1);
    }
  }

  walk(root, PluginUiScriptLimits.standard, 0);
  return total;
}

/// 把一次渲染结果摘要成一行日志文本。
String summarizePluginUiRender(PluginUiRenderResult result, int elapsedMs) {
  final root = result.root;
  return '${root == null ? '-' : countPluginUiNodes(root)} 节点，'
      '$elapsedMs ms，${result.issues.length} 条提示';
}
