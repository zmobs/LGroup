import 'dart:convert';
import 'dart:io';

import 'package:dobuilder_plugin_core/plugin_core.dart';
import 'package:path/path.dart' as p;

/// `pluginctl sdk` 写出的文件与路径。
final class PluginSdkAssetsResult {
  const PluginSdkAssetsResult({
    required this.outputDirectory,
    required this.files,
  });

  final String outputDirectory;
  final List<String> files;

  Map<String, Object?> toJson() => <String, Object?>{
    'output': outputDirectory,
    'files': files,
  };
}

String _json(Object? value) =>
    '${const JsonEncoder.withIndent('  ').convert(value)}\n';

/// 把 SDK 静态资产写到 [output]（通常传 `plugin-template` 目录）。
Future<PluginSdkAssetsResult> writePluginSdkAssets(Directory output) async {
  final schemaDirectory = Directory(p.join(output.path, 'schema'));
  final docsDirectory = Directory(p.join(output.path, 'docs'));
  await schemaDirectory.create(recursive: true);
  await docsDirectory.create(recursive: true);

  final files = <File>[
    File(p.join(schemaDirectory.path, 'manifest.schema.json')),
    File(p.join(schemaDirectory.path, 'ui.schema.json')),
    File(p.join(schemaDirectory.path, 'host-actions.json')),
    File(p.join(output.path, 'plugin.d.ts')),
    File(p.join(docsDirectory.path, 'host-actions.md')),
  ];
  await files[0].writeAsString(_json(buildManifestSchema()), flush: true);
  await files[1].writeAsString(_json(buildUiSchema()), flush: true);
  await files[2].writeAsString(_json(buildHostApiCatalog()), flush: true);
  await files[3].writeAsString(buildPluginDts(), flush: true);
  await files[4].writeAsString(buildHostApiMarkdown(), flush: true);

  return PluginSdkAssetsResult(
    outputDirectory: output.path,
    files: <String>[for (final file in files) file.path],
  );
}

/// 生成仓库里随模板分发的 SDK 资产，并额外写一份文档目录下的 Host API 文档。
Future<PluginSdkAssetsResult> writeRepositorySdkAssets(
  Directory repositoryRoot,
) async {
  final template = Directory(p.join(repositoryRoot.path, 'plugin-template'));
  final result = await writePluginSdkAssets(template);
  final doc = File(
    p.join(repositoryRoot.path, 'doc', 'plugin-host-api.generated.md'),
  );
  await Directory(p.dirname(doc.path)).create(recursive: true);
  await doc.writeAsString(buildHostApiMarkdown(), flush: true);
  return PluginSdkAssetsResult(
    outputDirectory: result.outputDirectory,
    files: <String>[...result.files, doc.path],
  );
}
