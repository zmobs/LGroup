/// 脚本 UI 树的硬限额。
///
/// 这些值保护宿主：插件返回的树在解析和渲染前必须先过一遍限额，避免递归、
/// 超大节点树或超长文本把 UI 线程拖死。
final class PluginUiScriptLimits {
  const PluginUiScriptLimits({
    this.maxNodes = 2000,
    this.maxDepth = 32,
    this.maxChildren = 200,
    this.maxTextRunes = 4000,
    this.maxProps = 64,
    this.maxValueBytes = 8 * 1024,
    this.maxTotalBytes = 512 * 1024,
  });

  static const PluginUiScriptLimits standard = PluginUiScriptLimits();

  final int maxNodes;
  final int maxDepth;
  final int maxChildren;
  final int maxTextRunes;
  final int maxProps;
  final int maxValueBytes;
  final int maxTotalBytes;
}
