import 'dart:convert';
import 'dart:io';

import 'package:dobuilder_plugin_core/plugin_core.dart';

/// 读取内置插件包（`assets/plugins`）与官方插件源目录（`plugins/official`）
/// 声明的数据大盘面板。
///
/// 面板元数据已经搬到包内 manifest（`dashboard.panels`），测试不能再只看
/// `DashboardCatalog.panels`；这里提供与运行时同一套解析结果，供门禁断言用。
List<PluginDashboardPanel> builtinDeclaredPanels() {
  final result = <PluginDashboardPanel>[];
  final sources = <File>[
    File('assets/plugins/index.json'),
    File('plugins/official/index.json'),
  ];
  for (final source in sources) {
    if (!source.existsSync()) {
      continue;
    }
    final decoded = jsonDecode(source.readAsStringSync());
    if (decoded is! Map) {
      continue;
    }
    final root = source.path.contains('plugins/official')
        ? 'plugins/official'
        : 'assets/plugins';
    for (final raw in decoded['plugins'] as List? ?? const <Object?>[]) {
      final String? id;
      if (raw is String) {
        id = raw;
      } else if (raw is Map && raw['path'] is String) {
        id = raw['path'] as String;
      } else {
        id = null;
      }
      if (id == null) {
        continue;
      }
      final manifestFile = File('$root/$id/manifest.json');
      if (!manifestFile.existsSync()) {
        continue;
      }
      final parsed = parsePluginManifest(
        jsonDecode(manifestFile.readAsStringSync()),
      );
      final manifest = parsed.value;
      if (manifest == null) {
        continue;
      }
      result.addAll(manifest.dashboardPanels);
    }
  }
  return result;
}

/// 按面板 id 找内置插件包声明的面板；不存在时返回 null。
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
