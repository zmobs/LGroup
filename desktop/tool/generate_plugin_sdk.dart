import 'dart:convert';
import 'dart:io';

import 'package:dobuilder_plugin_core/plugin_core.dart';
import 'package:path/path.dart' as p;

/// 生成插件 SDK 静态资产（schema / plugin.d.ts / Host API 文档）。
///
/// 在仓库根目录运行：
///
/// ```bash
/// dart run tool/generate_plugin_sdk.dart
/// ```
///
/// 生成结果由 `test/plugin_sdk_assets_test.dart` 守住漂移；改了
/// `manifest.dart` / `ui_schema.dart` / `host_api.dart` 后要重新生成再提交。
Future<List<String>> generatePluginSdk(Directory root) async {
  final template = Directory(p.join(root.path, 'plugin-template'));
  final schema = Directory(p.join(template.path, 'schema'));
  final docs = Directory(p.join(template.path, 'docs'));
  await schema.create(recursive: true);
  await docs.create(recursive: true);

  String json(Object? value) =>
      '${const JsonEncoder.withIndent('  ').convert(value)}\n';

  final files = <String, String>{
    p.join(schema.path, 'manifest.schema.json'): json(buildManifestSchema()),
    p.join(schema.path, 'ui.schema.json'): json(buildUiSchema()),
    p.join(schema.path, 'host-actions.json'): json(buildHostApiCatalog()),
    p.join(template.path, 'plugin.d.ts'): buildPluginDts(),
    p.join(docs.path, 'host-actions.md'): buildHostApiMarkdown(),
    p.join(root.path, 'doc', 'plugin-host-api.generated.md'):
        buildHostApiMarkdown(),
  };
  for (final entry in files.entries) {
    final file = File(entry.key);
    await file.parent.create(recursive: true);
    await file.writeAsString(entry.value, flush: true);
  }
  return files.keys.toList(growable: false);
}

Future<void> main(List<String> args) async {
  final root = args.isEmpty ? Directory.current : Directory(args.first);
  final files = await generatePluginSdk(root);
  stdout.writeln('✓ 插件 SDK 资产已生成：');
  for (final file in files) {
    stdout.writeln('  $file');
  }
}
