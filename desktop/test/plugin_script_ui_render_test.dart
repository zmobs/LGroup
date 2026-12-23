import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lgroup_plugin_core/plugin_core.dart';
import 'package:lgroup_plugin_ui_runtime/lgroup_plugin_ui_runtime.dart';

import 'support/plugin_source.dart';

/// 依次尝试：显式环境变量 → 本地工作区布局（LBuilder 同级）→ CI 检出布局
/// （`lg-plugin` 检到 LGroup 仓库根）。
String? _findPluginRoot() {
  final explicit = Platform.environment['DOBUILDER_PLUGIN_SOURCE_ROOT'];
  final candidates = <String>[
    if (explicit != null && explicit.trim().isNotEmpty) explicit,
    pluginSourceRoot,
    '../lg-plugin',
  ];
  for (final candidate in candidates) {
    if (Directory(candidate).existsSync()) {
      return candidate;
    }
  }
  return null;
}

/// CI 与发布前置要求必须有 Node；本地缺少时允许跳过，避免影响纯 Flutter 开发。
bool get _nodeRequired =>
    Platform.environment['DOBUILDER_SCRIPT_UI_RENDER_REQUIRED'] == '1' ||
    Platform.environment['CI'] == 'true';

String? _resolveNode() {
  final candidate = Platform.environment['NODE_EXE'] ?? 'node';
  try {
    final probe = Process.runSync(candidate, <String>['--version']);
    if (probe.exitCode == 0) {
      return candidate;
    }
  } on ProcessException {
    return null;
  }
  return null;
}

void main() {
  final rootPath = _findPluginRoot();
  if (rootPath == null) {
    test('缺少官方插件源码', () {}, skip: '未找到 lg-plugin 检出，跳过');
    return;
  }
  final root = Directory(rootPath);

  final node = _resolveNode();
  final harness = File('tool/plugin_ui_harness.mjs');
  if (!harness.existsSync()) {
    test('缺少 render 校验脚本', () {}, skip: '${harness.path} 不存在');
    return;
  }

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

      final plugins = <Map<String, Object?>>[];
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
        plugins.add(<String, Object?>{
          'id': manifest.id,
          'source': scriptFile.readAsStringSync(),
        });
        allowed[manifest.id] = <String>{
          ...manifest.uses,
          ...manifest.scriptActions,
        };
      }
      expect(plugins, isNotEmpty, reason: '没有 uiKind=script 的插件可校验');

      final process = await Process.start(node, <String>[
        harness.absolute.path,
      ]);
      final stdoutFuture = process.stdout.transform(utf8.decoder).join();
      final stderrFuture = process.stderr.transform(utf8.decoder).join();
      process.stdin.write(
        jsonEncode(<String, Object?>{
          'uiTypes': kPluginComponents.keys.toList()..sort(),
          'plugins': plugins,
        }),
      );
      await process.stdin.close();
      final exitCode = await process.exitCode;
      final stdoutText = await stdoutFuture;
      final stderrText = await stderrFuture;
      expect(exitCode, 0, reason: 'render 校验脚本失败：$stderrText');
      final lines = stdoutText
          .split(RegExp(r'\r?\n'))
          .where((line) => line.trim().isNotEmpty)
          .toList(growable: false);
      expect(lines.length, plugins.length, reason: '校验结果数量与插件数量不一致');

      var checked = 0;
      for (final line in lines) {
        final item = jsonDecode(line) as Map<String, Object?>;
        final id = item['id']! as String;
        final error = item['error'];
        if (error != null) {
          fail('$id 渲染脚本失败：$error');
        }
        if (item['skipped'] == true) {
          continue;
        }
        final rawTree = item['tree'];
        expect(rawTree, isA<String>(), reason: '$id 没有返回组件树');
        final tree = jsonDecode(rawTree! as String);
        final parsed = parsePluginUiScriptRender(
          tree,
          allowedActions: allowed[id] ?? const <String>{},
        );
        expect(parsed.ok, isTrue, reason: '$id 渲染的 UI 树不合法：${parsed.message}');
        checked += 1;
      }
      expect(checked, greaterThan(0), reason: '没有可校验的脚本 UI 插件');
    },
    skip: node == null && !_nodeRequired
        ? '未找到 Node（本地开发允许跳过；CI/发布需设置 DOBUILDER_SCRIPT_UI_RENDER_REQUIRED=1）'
        : null,
  );
}
