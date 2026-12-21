import 'package:dobuilder_plugin_core/plugin_core.dart';

/// 一次脚本 UI 渲染的上下文；传给 `pluginUi.render(ctx)` / `onLoad(ctx)`。
final class PluginUiRenderRequest {
  const PluginUiRenderRequest({
    required this.pluginId,
    this.state = const <String, Object?>{},
    this.form = const <String, Object?>{},
    this.env = const <String, Object?>{},
    this.meta = const <String, Object?>{},
  });

  final String pluginId;
  final Map<String, Object?> state;
  final Map<String, Object?> form;
  final Map<String, Object?> env;
  final Map<String, Object?> meta;

  Map<String, Object?> toJson() {
    return <String, Object?>{
      'state': state,
      'form': form,
      'env': env,
      'meta': <String, Object?>{'pluginId': pluginId, ...meta},
    };
  }
}

/// 一次脚本 UI 渲染的结果。
///
/// `root == null` 表示树无效；[issues] 里是可直接展示的错误原因。
final class PluginUiRenderResult {
  const PluginUiRenderResult({
    this.root,
    this.title,
    this.issues = const <PluginIssue>[],
  });

  final PluginUiNode? root;
  final String? title;
  final List<PluginIssue> issues;

  bool get ok => root != null && !issues.any((issue) => issue.isError);

  String get message {
    final errors = issues
        .where((issue) => issue.isError)
        .map((issue) => '${issue.path}: ${issue.message}')
        .toList(growable: false);
    return errors.isEmpty ? '' : errors.join('；');
  }
}
