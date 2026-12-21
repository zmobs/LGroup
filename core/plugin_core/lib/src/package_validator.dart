import 'cleanup.dart';
import 'manifest.dart';
import 'ui_document.dart';
import 'validation.dart';

/// 一个插件包的完整校验结果：manifest + ui.json + 可选 cleanup.json。
final class PluginPackageValidation {
  const PluginPackageValidation({
    this.manifest,
    this.document,
    this.cleanup,
    this.issues = const <PluginIssue>[],
  });

  final PluginManifest? manifest;
  final PluginUiDocument? document;
  final PluginCleanupSpec? cleanup;
  final List<PluginIssue> issues;

  bool get hasErrors => issues.any((issue) => issue.isError);

  bool get ok =>
      manifest != null &&
      !hasErrors &&
      (manifest!.uiKind == PluginUiKind.builtin || document != null);
}

/// 校验插件仓库根目录里的 `manifest.json`、`ui.json` 与可选的 `cleanup.json`。
///
/// `ui.json` 的 `allowedActions` 取自 manifest 的 `uses + actions`；两边都合法
/// 才算通过。`uiKind=builtin` 的包没有 ui.json，只校验 manifest。
PluginPackageValidation validatePluginPackage({
  required Object? manifestJson,
  required Object? uiJson,
  Object? cleanupJson,
}) {
  final manifestResult = parsePluginManifest(manifestJson);
  final issues = <PluginIssue>[...manifestResult.issues];
  final manifest = manifestResult.value;

  PluginCleanupSpec? cleanup;
  if (manifest != null && manifest.cleanupPath != null) {
    if (cleanupJson == null) {
      issues.add(PluginIssue('cleanup', '缺少清理规则文件 ${manifest.cleanupPath}'));
    } else {
      final cleanupResult = parsePluginCleanupSpec(cleanupJson);
      issues.addAll(cleanupResult.issues);
      cleanup = cleanupResult.value;
    }
  }

  if (manifest != null && manifest.uiKind == PluginUiKind.builtin) {
    return PluginPackageValidation(
      manifest: manifest,
      cleanup: cleanup,
      issues: issues,
    );
  }
  final uiResult = parsePluginUiDocument(
    uiJson,
    allowedActions: manifest == null
        ? null
        : <String>{...manifest.uses, ...manifest.scriptActions},
  );
  issues.addAll(uiResult.issues);
  return PluginPackageValidation(
    manifest: manifest,
    document: uiResult.value,
    cleanup: cleanup,
    issues: issues,
  );
}
