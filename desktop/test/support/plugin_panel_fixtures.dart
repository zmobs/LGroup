import 'dart:convert';
import 'dart:io';

import 'package:lgroup_plugin_core/plugin_core.dart';

import 'plugin_source.dart';

/// 读取官方插件源目录（`../lg-plugin`）声明的数据大盘面板。
///
/// 面板元数据已经搬到包内 manifest（`dashboard.panels`），测试不能再只看
/// `DashboardCatalog.panels`；这里提供与运行时同一套解析结果，供门禁断言用。
List<PluginDashboardPanel> builtinDeclaredPanels() {
  final result = <PluginDashboardPanel>[];
  for (final directory in pluginSourceDirectories()) {
    final manifestFile = File('${directory.path}/manifest.json');
    if (!manifestFile.existsSync()) {
      continue;
    }
    final manifest = parsePluginManifest(
      jsonDecode(manifestFile.readAsStringSync()),
    ).value;
    if (manifest == null) {
      continue;
    }
    result.addAll(manifest.dashboardPanels);
  }
  return result;
}

/// 官方插件包声明的观测点全局 id（`<插件 id>.<声明 id>`）。
Set<String> builtinDeclaredVisionPointIds() {
  final result = <String>{};
  for (final directory in pluginSourceDirectories()) {
    final manifestFile = File('${directory.path}/manifest.json');
    if (!manifestFile.existsSync()) {
      continue;
    }
    final manifest = parsePluginManifest(
      jsonDecode(manifestFile.readAsStringSync()),
    ).value;
    if (manifest == null) {
      continue;
    }
    for (final point in manifest.visionPoints) {
      result.add(
        point.id.startsWith('${manifest.id}.')
            ? point.id
            : '${manifest.id}.${point.id}',
      );
    }
  }
  return result;
}

/// 按面板 id 找官方插件包声明的面板；不存在时返回 null。
PluginDashboardPanel? builtinDeclaredPanel(String panelId) {
  for (final panel in builtinDeclaredPanels()) {
    if (panel.id == panelId) {
      return panel;
    }
  }
  return null;
}

/// 测试用最小声明式卡片：渲染一段固定文本。
PluginUiDocument testTextCard(String text) {
  final result = parsePluginUiDocument(<String, Object?>{
    'schemaVersion': 1,
    'root': <String, Object?>{'type': 'text', 'text': text},
  });
  final document = result.value;
  if (document == null) {
    throw StateError(result.issues.map((issue) => issue.toString()).join('; '));
  }
  return document;
}
