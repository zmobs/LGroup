import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lgroup_plugin_core/plugin_core.dart';
import 'package:lgroup_plugin_ui_runtime/lgroup_plugin_ui_runtime.dart';

import 'support/script_ui_probe.dart';

void main() {
  final rootPath = findPluginSourceRoot();
  if (rootPath == null) {
    test('缺少官方插件源码', () {}, skip: '未找到 lg-plugin 检出，跳过');
    return;
  }
  final root = Directory(rootPath);
  final node = resolveScriptUiNode();

  test(
    '官方脚本 UI 插件 render 输出通过协议校验',
    () async {
      if (node == null) {
        fail('未找到 Node（NODE_EXE 或 PATH）。脚本 UI 的发布前 render 校验依赖 Node。');
      }
      final manifests = <File>[];
      for (final entity in root.listSync(followLinks: false)) {
        if (entity is! Directory) {
          continue;
        }
        final manifest = File('${entity.path}/manifest.json');
        if (manifest.existsSync()) {
          manifests.add(manifest);
        }
      }
      manifests.sort((a, b) => a.path.compareTo(b.path));
      expect(manifests, isNotEmpty, reason: '$rootPath 下没有插件目录');

      final plugins = <ScriptUiProbePlugin>[];
      final allowed = <String, Set<String>>{};
      for (final manifestFile in manifests) {
        final parsed = parsePluginManifest(
          jsonDecode(manifestFile.readAsStringSync()),
        );
        expect(
          parsed.hasErrors,
          isFalse,
          reason: '${manifestFile.path}: ${summarizeIssues(parsed.issues)}',
        );
        final manifest = parsed.value!;
        if (manifest.uiKind != PluginUiKind.script) {
          continue;
        }
        final entry = manifest.runtimePath;
        expect(entry, isNotNull, reason: '${manifest.id} 缺少 runtime.entry');
        final scriptFile = File(
          '${manifestFile.parent.path}${Platform.pathSeparator}$entry',
        );
        expect(
          scriptFile.existsSync(),
          isTrue,
          reason: '${manifest.id} 缺少脚本入口 $entry',
        );
        plugins.add(
          ScriptUiProbePlugin(
            id: manifest.id,
            source: scriptFile.readAsStringSync(),
          ),
        );
        allowed[manifest.id] = <String>{
          ...manifest.uses,
          ...manifest.scriptActions,
        };
      }
      expect(plugins, isNotEmpty, reason: '没有 uiKind=script 的插件可校验');

      final results = await runScriptUiProbe(
        plugins: plugins,
        nodeExecutable: node,
      );
      var checked = 0;
      for (final result in results) {
        final id = result.id;
        final error = result.error;
        if (error != null) {
          fail('$id 渲染脚本失败：$error');
        }
        if (result.skipped) {
          continue;
        }
        expect(result.tree, isNotNull, reason: '$id 没有返回组件树');
        final parsed = parsePluginUiScriptRender(
          result.tree,
          allowedActions: allowed[id] ?? const <String>{},
        );
        expect(parsed.ok, isTrue, reason: '$id 渲染的 UI 树不合法：${parsed.message}');
        checked += 1;
      }
      expect(checked, greaterThan(0), reason: '没有可校验的脚本 UI 插件');
    },
    skip: node == null && !scriptUiRenderRequired
        ? '未找到 Node（本地开发允许跳过；CI/发布需设置 DOBUILDER_SCRIPT_UI_RENDER_REQUIRED=1）'
        : null,
  );
}
