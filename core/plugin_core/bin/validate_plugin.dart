import 'dart:convert';
import 'dart:io';

import 'package:lgroup_plugin_core/plugin_core.dart';

/// 校验一个插件仓库目录：
///
/// ```
/// dart run bin/validate_plugin.dart <插件目录>
/// ```
///
/// 目录里必须有 `manifest.json`，`manifest.ui` 指向的 UI 文档（默认 `ui.json`）
/// 也必须存在。任何 error 级问题都会让退出码为 1。
void main(List<String> args) {
  if (args.length != 1) {
    stderr.writeln('用法：dart run bin/validate_plugin.dart <插件目录>');
    exitCode = 2;
    return;
  }
  final directory = Directory(args.single);
  if (!directory.existsSync()) {
    stderr.writeln('目录不存在：${directory.path}');
    exitCode = 2;
    return;
  }

  final manifestFile = File(
    '${directory.path}${Platform.pathSeparator}manifest.json',
  );
  if (!manifestFile.existsSync()) {
    stderr.writeln('缺少 manifest.json：${manifestFile.path}');
    exitCode = 1;
    return;
  }

  Object? manifestJson;
  try {
    manifestJson = jsonDecode(manifestFile.readAsStringSync());
  } catch (error) {
    stderr.writeln('manifest.json 不是合法 JSON：$error');
    exitCode = 1;
    return;
  }

  final manifestMap = manifestJson is Map ? manifestJson : null;
  // 能力插件与脚本界面没有 ui.json；只有声明式界面要求 UI 文档。
  final manifestPreview = parsePluginManifest(manifestJson).value;
  final needsUiDocument =
      manifestPreview == null || manifestPreview.isDeclarativeUi;
  Object? uiJson;
  if (needsUiDocument) {
    final rawUiPath = manifestMap == null ? null : manifestMap['ui'];
    final uiPath = rawUiPath is String && rawUiPath.trim().isNotEmpty
        ? rawUiPath.trim()
        : 'ui.json';
    final uiFile = File(
      '${directory.path}${Platform.pathSeparator}'
      '${uiPath.replaceAll('/', Platform.pathSeparator)}',
    );
    if (!uiFile.existsSync()) {
      stderr.writeln('缺少 UI 文档：${uiFile.path}');
      exitCode = 1;
      return;
    }

    try {
      uiJson = jsonDecode(uiFile.readAsStringSync());
    } catch (error) {
      stderr.writeln('ui.json 不是合法 JSON：$error');
      exitCode = 1;
      return;
    }
  }

  Object? cleanupJson;
  final rawCleanupPath = manifestMap == null ? null : manifestMap['cleanup'];
  final cleanupPath =
      rawCleanupPath is String && rawCleanupPath.trim().isNotEmpty
      ? rawCleanupPath.trim()
      : null;
  if (cleanupPath != null) {
    final cleanupFile = File(
      '${directory.path}${Platform.pathSeparator}'
      '${cleanupPath.replaceAll('/', Platform.pathSeparator)}',
    );
    if (!cleanupFile.existsSync()) {
      stderr.writeln('缺少清理规则文件：${cleanupFile.path}');
      exitCode = 1;
      return;
    }
    try {
      cleanupJson = jsonDecode(cleanupFile.readAsStringSync());
    } catch (error) {
      stderr.writeln('$cleanupPath 不是合法 JSON：$error');
      exitCode = 1;
      return;
    }
  }

  final result = validatePluginPackage(
    manifestJson: manifestJson,
    uiJson: uiJson,
    cleanupJson: cleanupJson,
  );
  for (final issue in result.issues) {
    stdout.writeln(issue.toString());
  }
  if (!result.ok) {
    stderr.writeln(result.hasErrors ? '插件校验失败' : '插件结构不完整');
    exitCode = 1;
    return;
  }
  stdout.writeln('插件校验通过：${result.manifest!.id} ${result.manifest!.version}');
}
