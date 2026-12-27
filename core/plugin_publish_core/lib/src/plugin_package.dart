import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:lgroup_plugin_core/plugin_core.dart';
import 'package:path/path.dart' as p;

import 'errors.dart';
import 'script_ui_check.dart';

/// 一个通过本地校验的插件包（manifest + 已解析的 UI 文档 + 原始 JSON）。
final class PluginPackageInfo {
  const PluginPackageInfo({
    required this.manifest,
    required this.ui,
    required this.manifestJson,
    required this.uiJson,
    this.renderChecked = false,
  });

  final PluginManifest manifest;

  /// 声明式 UI 文档；脚本 UI（`uiKind=script`）没有。
  final PluginUiDocument? ui;

  /// 原始 manifest.json / ui.json 内容，本地直传市场时原样上送。
  /// 脚本 UI 的 `uiJson` 是空对象，manifest 才是入口。
  final Map<String, Object?> manifestJson;
  final Map<String, Object?> uiJson;

  /// 脚本 UI 是否真实执行过 render 并过了协议校验。
  final bool renderChecked;
}

/// 用与客户端同一套 `plugin_core` 规则读取并校验插件目录。
///
/// 失败抛 [PluginPublishException]（`exitCode=8`），消息可直接展示。
Future<PluginPackageInfo> loadPluginPackage(
  Directory directory, {
  bool? skipScriptUiRender,
}) async {
  final manifestFile = File(p.join(directory.path, 'manifest.json'));
  if (!await manifestFile.exists()) {
    throw PluginPublishException(
      '${directory.path} 里没有 manifest.json',
      code: 'plugin_invalid',
      exitCode: 8,
    );
  }
  final Object? manifestJson;
  try {
    manifestJson = jsonDecode(await manifestFile.readAsString());
  } on FormatException catch (error) {
    throw PluginPublishException(
      'manifest.json 不是合法 JSON：$error',
      code: 'plugin_invalid',
      exitCode: 8,
    );
  }
  final manifestResult = parsePluginManifest(manifestJson);
  final manifest = manifestResult.value;
  if (manifest == null || manifestResult.hasErrors) {
    throw PluginPublishException(
      'manifest 校验失败：${summarizeIssues(manifestResult.issues)}',
      code: 'plugin_invalid',
      exitCode: 8,
    );
  }
  final uiPath = manifest.uiPath;
  PluginUiDocument? ui;
  Map<String, Object?> uiJson = const <String, Object?>{};
  var renderChecked = false;
  if (manifest.isCapability) {
    final runtimePath = manifest.runtimePath;
    if (runtimePath != null) {
      final scriptFile = File(p.join(directory.path, runtimePath));
      if (!await scriptFile.exists()) {
        throw PluginPublishException(
          '缺少脚本入口 $runtimePath',
          code: 'plugin_invalid',
          exitCode: 8,
        );
      }
    }
  } else if (manifest.isScriptUi) {
    final runtimePath = manifest.runtimePath;
    if (runtimePath == null) {
      throw PluginPublishException(
        'render=script 缺少 runtime.entry',
        code: 'plugin_invalid',
        exitCode: 8,
      );
    }
    final scriptFile = File(p.join(directory.path, runtimePath));
    if (!await scriptFile.exists()) {
      throw PluginPublishException(
        '缺少脚本入口 $runtimePath',
        code: 'plugin_invalid',
        exitCode: 8,
      );
    }
    final skip =
        skipScriptUiRender ??
        Platform.environment['DOBUILDER_SKIP_SCRIPT_UI_RENDER'] == '1';
    if (!skip) {
      await checkScriptUiRender(
        pluginId: manifest.id,
        source: await scriptFile.readAsString(),
        allowedActions: <String>{...manifest.uses, ...manifest.scriptActions},
      );
      renderChecked = true;
    }
  } else {
    if (uiPath == null) {
      throw PluginPublishException(
        'manifest 没有声明 ui',
        code: 'plugin_invalid',
        exitCode: 8,
      );
    }
    final uiFile = File(p.join(directory.path, uiPath));
    if (!await uiFile.exists()) {
      throw PluginPublishException(
        '缺少 UI 文档 $uiPath',
        code: 'plugin_invalid',
        exitCode: 8,
      );
    }
    final Object? rawUiJson;
    try {
      rawUiJson = jsonDecode(await uiFile.readAsString());
    } on FormatException catch (error) {
      throw PluginPublishException(
        '$uiPath 不是合法 JSON：$error',
        code: 'plugin_invalid',
        exitCode: 8,
      );
    }
    final uiResult = parsePluginUiDocument(
      rawUiJson,
      allowedActions: <String>{...manifest.uses, ...manifest.scriptActions},
    );
    ui = uiResult.value;
    if (ui == null || uiResult.hasErrors) {
      throw PluginPublishException(
        'UI 文档校验失败：${summarizeIssues(uiResult.issues)}',
        code: 'plugin_invalid',
        exitCode: 8,
      );
    }
    uiJson = _jsonMap(rawUiJson, uiPath);
  }
  final Object? cleanupJson;
  final cleanupPath = manifest.cleanupPath;
  if (cleanupPath != null) {
    final cleanupFile = File(p.join(directory.path, cleanupPath));
    if (!await cleanupFile.exists()) {
      throw PluginPublishException(
        '缺少清理规则文件 $cleanupPath',
        code: 'plugin_invalid',
        exitCode: 8,
      );
    }
    try {
      cleanupJson = jsonDecode(await cleanupFile.readAsString());
    } on FormatException catch (error) {
      throw PluginPublishException(
        '$cleanupPath 不是合法 JSON：$error',
        code: 'plugin_invalid',
        exitCode: 8,
      );
    }
    final cleanupResult = parsePluginCleanupSpec(cleanupJson);
    if (cleanupResult.value == null || cleanupResult.hasErrors) {
      throw PluginPublishException(
        '清理规则校验失败：${summarizeIssues(cleanupResult.issues)}',
        code: 'plugin_invalid',
        exitCode: 8,
      );
    }
  }
  final publishedManifest = _jsonMap(manifestJson, 'manifest.json');
  await _injectNativeSha(directory, manifest, publishedManifest);
  return PluginPackageInfo(
    manifest: manifest,
    ui: ui,
    manifestJson: publishedManifest,
    uiJson: uiJson,
    renderChecked: renderChecked,
  );
}

/// 发布前把本地原生文件的真实 SHA256 注入 manifest；源码仓库可以留空。
Future<void> _injectNativeSha(
  Directory directory,
  PluginManifest manifest,
  Map<String, Object?> manifestJson,
) async {
  final native = manifest.native;
  if (native == null) {
    return;
  }
  final rawNative = manifestJson['native'];
  if (rawNative is! Map) {
    return;
  }
  final rawArtifacts = rawNative['artifacts'];
  if (rawArtifacts is! List) {
    return;
  }
  final artifacts = <Object?>[];
  for (final raw in rawArtifacts) {
    if (raw is! Map) {
      artifacts.add(raw);
      continue;
    }
    final artifact = <String, Object?>{
      for (final entry in raw.entries)
        if (entry.key is String) entry.key as String: entry.value,
    };
    final entry = artifact['entry'];
    if (entry is String && entry.trim().isNotEmpty) {
      final file = File(p.join(directory.path, entry.trim()));
      if (await file.exists()) {
        final digest = await sha256.bind(file.openRead()).first;
        artifact['sha256'] = digest.toString();
      }
    }
    artifacts.add(artifact);
  }
  manifestJson['native'] = <String, Object?>{
    for (final entry in rawNative.entries)
      if (entry.key is String) entry.key as String: entry.value,
    'artifacts': artifacts,
  };
}

Map<String, Object?> _jsonMap(Object? value, String name) {
  if (value is Map) {
    final result = <String, Object?>{};
    for (final entry in value.entries) {
      final key = entry.key;
      if (key is String) {
        result[key] = entry.value;
      }
    }
    return result;
  }
  throw PluginPublishException(
    '$name 顶层必须是 JSON 对象',
    code: 'plugin_invalid',
    exitCode: 8,
  );
}
