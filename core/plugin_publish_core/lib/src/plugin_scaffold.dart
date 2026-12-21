import 'dart:convert';
import 'dart:io';

import 'package:dobuilder_plugin_core/plugin_core.dart';
import 'package:path/path.dart' as p;

import 'errors.dart';
import 'plugin_package.dart';

/// `init` 的结果。
final class ScaffoldResult {
  const ScaffoldResult({
    required this.pluginId,
    required this.directory,
    required this.template,
    required this.manifest,
  });

  final String pluginId;
  final Directory directory;
  final Directory template;
  final PluginManifest manifest;

  Map<String, Object?> toJson() => <String, Object?>{
    'pluginId': pluginId,
    'directory': directory.path,
    'template': template.path,
    'manifest': manifest.toJson(),
  };
}

/// 把本地模板目录复制成新插件目录，并改写 `manifest.json` 的 id/name/version。
///
/// 只做本地文件；不碰 git、不建远端。需要远端时先 `repo create` 再 `clone`，
/// 或在已有仓库目录里改完用 `push`。
Future<ScaffoldResult> initPluginDirectory({
  required String pluginId,
  required Directory target,
  required Directory template,
  String? name,
  String? description,
  String version = '1.0.0',
  bool force = false,
}) async {
  if (!isValidPluginId(pluginId)) {
    throw PluginPublishException(
      '插件 id 必须是反向域名（如 com.example.demo）：$pluginId',
      code: 'plugin_invalid',
      exitCode: 8,
    );
  }
  final templateManifest = File(p.join(template.path, 'manifest.json'));
  final templateUi = File(p.join(template.path, 'ui.json'));
  if (!await templateManifest.exists() || !await templateUi.exists()) {
    throw PluginPublishException(
      '模板目录必须包含 manifest.json 与 ui.json：${template.path}',
      code: 'usage',
      exitCode: 2,
    );
  }
  if (await target.exists()) {
    if (!await FileSystemEntity.isDirectory(target.path)) {
      throw PluginPublishException(
        '目标路径不是目录：${target.path}',
        code: 'usage',
        exitCode: 2,
      );
    }
    if (!force && (await target.list().toList()).isNotEmpty) {
      throw PluginPublishException(
        '目标目录非空：${target.path}；确认要覆盖时加 --force',
        code: 'target_not_empty',
        exitCode: 2,
      );
    }
  } else {
    await target.create(recursive: true);
  }

  await _copyDirectory(template, target);

  final manifestFile = File(p.join(target.path, 'manifest.json'));
  final Object? decoded;
  try {
    decoded = jsonDecode(await manifestFile.readAsString());
  } on FormatException catch (error) {
    throw PluginPublishException(
      '模板 manifest.json 不是合法 JSON：$error',
      code: 'plugin_invalid',
      exitCode: 8,
    );
  }
  if (decoded is! Map) {
    throw const PluginPublishException(
      '模板 manifest.json 根节点必须是对象',
      code: 'plugin_invalid',
      exitCode: 8,
    );
  }
  final canonical = <String, Object?>{
    for (final entry in decoded.entries)
      if (entry.key is String) '${entry.key}': entry.value,
    'id': pluginId,
    'name': (name ?? '').trim().isEmpty ? pluginId : name!.trim(),
    'description': (description ?? '').trim(),
    'version': version.trim(),
  };
  await manifestFile.writeAsString(
    const JsonEncoder.withIndent('  ').convert(canonical),
  );

  final package = await loadPluginPackage(target);
  return ScaffoldResult(
    pluginId: pluginId,
    directory: target,
    template: template,
    manifest: package.manifest,
  );
}

Future<void> _copyDirectory(Directory source, Directory target) async {
  const skipped = <String>{'.git', 'build', 'dist', '.dart_tool', '.idea'};
  await for (final entity in source.list(recursive: true, followLinks: false)) {
    final relative = p.relative(entity.path, from: source.path);
    final first = p.split(relative).first;
    if (skipped.contains(first)) {
      continue;
    }
    final destination = p.join(target.path, relative);
    if (entity is Directory) {
      await Directory(destination).create(recursive: true);
    } else if (entity is File) {
      await Directory(p.dirname(destination)).create(recursive: true);
      await entity.copy(destination);
    }
  }
}
