import 'package:dobuilder_plugin_core/plugin_core.dart';

import 'patch.dart';

/// 两棵脚本 UI 组件树的比较结果。
///
/// 每次 `pluginUi.render` 都会返回一棵新树；宿主真正需要的只有两件事：
///
/// - [changed]：渲染结果是否真的变了。没变就不该通知整页重建。
/// - [root]：可以直接交给渲染器的根节点；未变的子树复用旧实例。
///
/// 比较按「类型 + `key`/`id` + `testKey`」判断节点身份，按位置+身份配对
/// children，因此增删、重排兄弟节点都会被视为变化，而只改顺序不会误判成
/// 未变。
final class PluginUiTreeDiff {
  const PluginUiTreeDiff({
    required this.root,
    required this.changed,
    required this.reusedNodes,
    this.patches = const <PluginUiPatch>[],
  });

  /// 可安全渲染的根：未变时就是 [previous] 原实例。
  final PluginUiNode root;

  final bool changed;

  /// 因完全未变而复用旧实例的节点数（含根）。
  final int reusedNodes;

  /// 变化时需要应用的补丁；MVP 只有整树替换，未变时为空。
  final List<PluginUiPatch> patches;
}

/// 比较上一棵渲染树与本次解析结果。
PluginUiTreeDiff diffPluginUiTrees({
  required PluginUiNode previous,
  required PluginUiNode next,
}) {
  final stats = _DiffStats();
  final root = _diffNode(previous, next, stats);
  if (!stats.changed) {
    return PluginUiTreeDiff(
      root: previous,
      changed: false,
      reusedNodes: stats.reused,
    );
  }
  return PluginUiTreeDiff(
    root: root,
    changed: true,
    reusedNodes: stats.reused - (identical(root, previous) ? 1 : 0),
    patches: <PluginUiPatch>[PluginUiReplaceRoot(root: root)],
  );
}

final class _DiffStats {
  bool changed = false;
  int reused = 0;
}

PluginUiNode _diffNode(
  PluginUiNode previous,
  PluginUiNode next,
  _DiffStats stats,
) {
  if (!_sameIdentity(previous, next)) {
    stats.changed = true;
    return next;
  }
  final sameProps = _jsonEquals(previous.props, next.props);
  final sameVisible = _sameCondition(previous.visibleIf, next.visibleIf);
  final children = _diffChildren(previous.children, next.children, stats);
  final sameChildren =
      children.length == previous.children.length &&
      _sameOrder(children, previous.children);
  final sameUnknown = previous.unknown == next.unknown;
  if (!sameProps || !sameVisible || !sameUnknown) {
    stats.changed = true;
  }
  if (sameProps && sameVisible && sameUnknown && sameChildren) {
    stats.reused++;
    return previous;
  }
  return PluginUiNode(
    type: next.type,
    id: next.id,
    key: next.key,
    children: children,
    props: next.props,
    visibleIf: next.visibleIf,
    testKey: next.testKey,
    unknown: next.unknown,
  );
}

/// children 按「有身份按身份、无身份按位置」配对，保留旧实例供复用。
List<PluginUiNode> _diffChildren(
  List<PluginUiNode> previous,
  List<PluginUiNode> next,
  _DiffStats stats,
) {
  if (previous.length != next.length) {
    stats.changed = true;
  }
  final byIdentity = <String, PluginUiNode>{};
  for (final child in previous) {
    final identity = _identityOf(child);
    if (identity != null) {
      byIdentity.putIfAbsent(identity, () => child);
    }
  }
  final used = <String>{};
  final result = <PluginUiNode>[];
  for (var index = 0; index < next.length; index++) {
    final child = next[index];
    final identity = _identityOf(child);
    PluginUiNode? match;
    if (identity != null) {
      final candidate = byIdentity[identity];
      if (candidate != null && used.add(identity)) {
        match = candidate;
      }
    } else if (index < previous.length &&
        _identityOf(previous[index]) == null) {
      match = previous[index];
    }
    if (match == null) {
      stats.changed = true;
      result.add(child);
      continue;
    }
    if (index >= previous.length || !identical(match, previous[index])) {
      // 位置变了：渲染结果顺序不同，算变化。
      stats.changed = true;
    }
    result.add(_diffNode(match, child, stats));
  }
  return result;
}

String? _identityOf(PluginUiNode node) {
  final key = node.key?.trim();
  if (key != null && key.isNotEmpty) {
    return '${node.type}/$key';
  }
  final id = node.id;
  if (id != null && id.isNotEmpty) {
    return '${node.type}/$id';
  }
  return null;
}

bool _sameIdentity(PluginUiNode a, PluginUiNode b) {
  return a.type == b.type && a.key == b.key && a.id == b.id;
}

bool _sameOrder(List<PluginUiNode> a, List<PluginUiNode> b) {
  if (a.length != b.length) {
    return false;
  }
  for (var index = 0; index < a.length; index++) {
    if (!identical(a[index], b[index])) {
      return false;
    }
  }
  return true;
}

bool _sameCondition(PluginUiCondition? a, PluginUiCondition? b) {
  if (identical(a, b)) {
    return true;
  }
  if (a == null || b == null) {
    return false;
  }
  return a.path == b.path && a.op == b.op && _jsonEquals(a.value, b.value);
}

bool _jsonEquals(Object? a, Object? b) {
  if (identical(a, b)) {
    return true;
  }
  if (a is Map && b is Map) {
    if (a.length != b.length) {
      return false;
    }
    for (final entry in a.entries) {
      if (!b.containsKey(entry.key)) {
        return false;
      }
      if (!_jsonEquals(entry.value, b[entry.key])) {
        return false;
      }
    }
    return true;
  }
  if (a is List && b is List) {
    if (a.length != b.length) {
      return false;
    }
    for (var index = 0; index < a.length; index++) {
      if (!_jsonEquals(a[index], b[index])) {
        return false;
      }
    }
    return true;
  }
  return a == b;
}
