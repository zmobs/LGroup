import 'cleanup.dart';
import 'compatibility.dart';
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
      (manifest!.isCapability || manifest!.isScriptUi || document != null);
}

/// 校验插件仓库根目录里的 `manifest.json`、`ui.json` 与可选的 `cleanup.json`。
///
/// `ui.json` 的 `allowedActions` 取自 manifest 的 `uses + actions`；两边都合法
/// 才算通过。能力插件与脚本界面没有 `ui.json`，只校验 manifest。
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

  if (manifest != null &&
      (manifest.isCapability || !manifest.isDeclarativeUi)) {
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

/// 新发布校验：在普通包校验之上，把宿主边界相关的警告升级为错误。
///
/// 普通 [validatePluginPackage] 只收集警告，保证已发布旧包仍可读；发布新包时
/// 用本函数拒绝 `satellite` 角色声明与非桌面平台声明，避免继续产出宿主永远
/// 不会加载的包。客户端侧仍有宿主门禁兜底（见 `plugin-host-boundary.md`）。
PluginPackageValidation validatePluginPackageForPublish({
  required Object? manifestJson,
  required Object? uiJson,
  Object? cleanupJson,
}) {
  final result = validatePluginPackage(
    manifestJson: manifestJson,
    uiJson: uiJson,
    cleanupJson: cleanupJson,
  );
  final compatibility = result.manifest?.compatibility;
  if (compatibility == null) {
    return result;
  }
  final issues = <PluginIssue>[
    for (final issue in result.issues)
      if (!issue.isError && issue.path.startsWith('manifest.permissions'))
        PluginIssue(
          issue.path,
          issue.message,
          severity: PluginIssueSeverity.error,
        )
      else
        issue,
  ];
  if (compatibility.roles.any((role) => role.isDeprecated)) {
    issues.add(
      const PluginIssue(
        'manifest.compatibility.roles',
        '新发布不接受已废弃角色「satellite」：插件只在桌面主终端承载',
      ),
    );
  }
  for (final platform in compatibility.platforms) {
    if (kPluginHostDesktopPlatformIds.contains(platform)) {
      continue;
    }
    issues.add(
      PluginIssue(
        'manifest.compatibility.platforms',
        '新发布不接受非桌面平台「$platform」：只允许 windows / macos / linux',
      ),
    );
  }
  return PluginPackageValidation(
    manifest: result.manifest,
    document: result.document,
    cleanup: result.cleanup,
    issues: issues,
  );
}
