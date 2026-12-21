import 'dart:collection';
import 'dart:convert';

import 'package:dobuilder_plugin_core/plugin_core.dart';

import 'limits.dart';
import 'script_ui.dart';

/// 把 `pluginUi.render` 返回的 Dart 值解析成受控组件树。
///
/// 支持两种返回形态：
///
/// - 直接返回节点：`{ type, props, children }`
/// - 返回页面包装：`{ title?, root: 节点 }`
///
/// 解析前先做 JSON 合法性、深度、节点数、文本与总大小限额检查；解析后再检查
/// 未知组件与 props 数量。任何 error 都会让 `root == null`。
PluginUiRenderResult parsePluginUiScriptRender(
  Object? raw, {
  required Set<String> allowedActions,
  PluginUiScriptLimits limits = PluginUiScriptLimits.standard,
}) {
  final issues = <PluginIssue>[];
  Object? rootRaw = raw;
  String? title;
  if (raw is Map && !raw.containsKey('type') && raw.containsKey('root')) {
    rootRaw = raw['root'];
    final rawTitle = raw['title'];
    if (rawTitle is String) {
      title = rawTitle.trim();
    }
  }
  if (rootRaw == null) {
    issues.add(const PluginIssue('ui.root', 'pluginUi.render 没有返回组件树'));
    return PluginUiRenderResult(issues: issues);
  }

  final budget = _ByteBudget(limits.maxTotalBytes);
  try {
    _walkRaw(
      rootRaw,
      'ui.root',
      depth: 0,
      limits: limits,
      issues: issues,
      budget: budget,
      seen: HashSet<Object>.identity(),
    );
  } on FormatException catch (error) {
    issues.add(PluginIssue('ui.root', error.message));
  }
  if (issues.any((issue) => issue.isError)) {
    return PluginUiRenderResult(issues: issues);
  }

  final parsed = parsePluginUiDocument(<String, Object?>{
    'schemaVersion': 1,
    if (title != null && title.isNotEmpty) 'title': title,
    'root': rootRaw,
  }, allowedActions: allowedActions);
  issues.addAll(parsed.issues);
  final root = parsed.value?.root;
  if (root == null) {
    return PluginUiRenderResult(title: title, issues: issues);
  }

  final counts = _NodeCounts();
  _walkNode(
    root,
    'ui.root',
    depth: 0,
    limits: limits,
    issues: issues,
    counts: counts,
  );
  final ok = !issues.any((issue) => issue.isError);
  return PluginUiRenderResult(
    root: ok ? root : null,
    title: title,
    issues: issues,
  );
}

void _walkRaw(
  Object? value,
  String path, {
  required int depth,
  required PluginUiScriptLimits limits,
  required List<PluginIssue> issues,
  required _ByteBudget budget,
  required Set<Object> seen,
}) {
  if (issues.any((issue) => issue.isError)) {
    return;
  }
  if (depth > limits.maxDepth) {
    issues.add(PluginIssue(path, '组件树深度超过 ${limits.maxDepth}'));
    return;
  }
  if (value is Map) {
    if (!seen.add(value)) {
      issues.add(PluginIssue(path, '组件树不能包含循环引用'));
      return;
    }
    if (value.length > limits.maxProps + 5) {
      issues.add(PluginIssue(path, '对象字段过多（最多 ${limits.maxProps + 5} 个）'));
      return;
    }
    for (final entry in value.entries) {
      final key = entry.key;
      if (key is! String) {
        issues.add(PluginIssue(path, '对象键必须是字符串'));
        continue;
      }
      budget.addKey(key);
      _walkRaw(
        entry.value,
        '$path.$key',
        depth: depth + 1,
        limits: limits,
        issues: issues,
        budget: budget,
        seen: seen,
      );
    }
    seen.remove(value);
    return;
  }
  if (value is List) {
    if (!seen.add(value)) {
      issues.add(PluginIssue(path, '组件树不能包含循环引用'));
      return;
    }
    if (value.length > limits.maxChildren) {
      issues.add(PluginIssue(path, '数组元素过多（最多 ${limits.maxChildren} 个）'));
      return;
    }
    for (var index = 0; index < value.length; index++) {
      _walkRaw(
        value[index],
        '$path[$index]',
        depth: depth + 1,
        limits: limits,
        issues: issues,
        budget: budget,
        seen: seen,
      );
    }
    seen.remove(value);
    return;
  }
  if (value is String) {
    final bytes = utf8.encode(value);
    if (bytes.length > limits.maxValueBytes) {
      issues.add(
        PluginIssue(path, '字符串超过 ${limits.maxValueBytes ~/ 1024} KiB'),
      );
      return;
    }
    budget.addBytes(bytes.length);
    return;
  }
  if (value is num || value is bool || value == null) {
    budget.addBytes(8);
    return;
  }
  // QuickJS 的 function / Promise / 宿主对象等不是 JSON，直接拒绝。
  issues.add(
    PluginIssue(path, '组件树只能包含 JSON 值（string/number/bool/array/object）'),
  );
}

void _walkNode(
  PluginUiNode node,
  String path, {
  required int depth,
  required PluginUiScriptLimits limits,
  required List<PluginIssue> issues,
  required _NodeCounts counts,
}) {
  counts.nodes += 1;
  if (counts.nodes > limits.maxNodes) {
    issues.add(PluginIssue(path, '组件节点数超过 ${limits.maxNodes}'));
    return;
  }
  if (depth > limits.maxDepth) {
    issues.add(PluginIssue(path, '组件树深度超过 ${limits.maxDepth}'));
    return;
  }
  if (node.unknown) {
    issues.add(PluginIssue(path, '未知组件「${node.type}」'));
  }
  if (node.children.length > limits.maxChildren) {
    issues.add(PluginIssue(path, '子节点过多（最多 ${limits.maxChildren} 个）'));
  }
  if (node.props.length > limits.maxProps) {
    issues.add(PluginIssue(path, '组件属性过多（最多 ${limits.maxProps} 个）'));
  }
  for (final entry in node.props.entries) {
    final value = entry.value;
    final valuePath = '$path.${entry.key}';
    if (value is String && value.runes.length > limits.maxTextRunes) {
      issues.add(PluginIssue(valuePath, '文本超过 ${limits.maxTextRunes} 个字符'));
    }
    _walkNodeValue(
      value,
      valuePath,
      depth: depth + 1,
      limits: limits,
      issues: issues,
    );
  }
  for (var index = 0; index < node.children.length; index++) {
    _walkNode(
      node.children[index],
      '$path.children[$index]',
      depth: depth + 1,
      limits: limits,
      issues: issues,
      counts: counts,
    );
  }
}

void _walkNodeValue(
  Object? value,
  String path, {
  required int depth,
  required PluginUiScriptLimits limits,
  required List<PluginIssue> issues,
}) {
  if (depth > limits.maxDepth + 8) {
    return;
  }
  if (value is String) {
    if (utf8.encode(value).length > limits.maxValueBytes) {
      issues.add(
        PluginIssue(path, '字符串超过 ${limits.maxValueBytes ~/ 1024} KiB'),
      );
    }
    return;
  }
  if (value is List) {
    for (var index = 0; index < value.length; index++) {
      _walkNodeValue(
        value[index],
        '$path[$index]',
        depth: depth + 1,
        limits: limits,
        issues: issues,
      );
    }
    return;
  }
  if (value is Map) {
    for (final entry in value.entries) {
      if (entry.key is String) {
        _walkNodeValue(
          entry.value,
          '$path.${entry.key}',
          depth: depth + 1,
          limits: limits,
          issues: issues,
        );
      }
    }
  }
}

final class _NodeCounts {
  int nodes = 0;
}

final class _ByteBudget {
  _ByteBudget(this.limit);

  final int limit;
  int _bytes = 0;
  bool _exceeded = false;

  void addKey(String key) {
    addBytes(utf8.encode(key).length + 2);
  }

  void addBytes(int value) {
    if (_exceeded) {
      return;
    }
    _bytes += value;
    if (_bytes > limit) {
      _exceeded = true;
      throw FormatException('组件树超过 ${limit ~/ 1024} KiB');
    }
  }
}
