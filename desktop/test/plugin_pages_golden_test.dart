import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lgroup_app_kit/core/theme.dart';
import 'package:lgroup_app_kit/services/plugins/plugin_action.dart';
import 'package:lgroup_app_kit/widgets/plugin_ui/plugin_page_host.dart';
import 'package:lgroup_plugin_core/plugin_core.dart';
import 'package:lgroup_plugin_ui_runtime/lgroup_plugin_ui_runtime.dart';

import 'support/plugin_page_fixtures.dart';
import 'support/script_ui_probe.dart';

final class _NoopDispatcher implements PluginActionDispatcher {
  @override
  Future<PluginActionResult> dispatch(
    String action,
    Map<String, Object?> params, {
    PluginActionReporter? reporter,
  }) async {
    return const PluginActionResult();
  }
}

final class _PluginPage {
  const _PluginPage({
    required this.id,
    required this.name,
    required this.document,
    required this.state,
    required this.form,
  });

  final String id;
  final String name;
  final PluginUiDocument document;
  final Map<String, Object?> state;
  final Map<String, Object?> form;
}

PluginUiDocument _declarativeDocument(
  PluginManifest manifest,
  Directory directory,
) {
  final uiPath = manifest.uiPath;
  expect(uiPath, isNotNull, reason: '${manifest.id} 缺少 ui');
  final file = File('${directory.path}${Platform.pathSeparator}$uiPath');
  expect(file.existsSync(), isTrue, reason: '${manifest.id} 缺少 $uiPath');
  final parsed = parsePluginUiDocument(
    jsonDecode(file.readAsStringSync()),
    allowedActions: <String>{...manifest.uses, ...manifest.scriptActions},
  );
  expect(
    parsed.value,
    isNotNull,
    reason: '${manifest.id} UI 文档不合法：${summarizeIssues(parsed.issues)}',
  );
  return parsed.value!;
}

Future<_PluginPage> _scriptPage(
  PluginManifest manifest,
  Directory directory,
  PluginPageFixture fixture,
) async {
  final entry = manifest.runtimePath;
  expect(entry, isNotNull, reason: '${manifest.id} 缺少 runtime.entry');
  final script = File('${directory.path}${Platform.pathSeparator}$entry');
  expect(script.existsSync(), isTrue, reason: '${manifest.id} 缺少 $entry');
  final results = await runScriptUiProbe(
    plugins: <ScriptUiProbePlugin>[
      ScriptUiProbePlugin(
        id: manifest.id,
        source: script.readAsStringSync(),
        state: fixture.state,
        form: fixture.form,
      ),
    ],
  );
  final result = results.single;
  expect(result.error, isNull, reason: '${manifest.id}：${result.error}');
  expect(result.skipped, isFalse, reason: '${manifest.id} onLoad 直接关闭了页面');
  final parsed = parsePluginUiScriptRender(
    result.tree,
    allowedActions: <String>{...manifest.uses, ...manifest.scriptActions},
  );
  expect(parsed.ok, isTrue, reason: '${manifest.id} 组件树不合法：${parsed.message}');
  return _PluginPage(
    id: manifest.id,
    name: manifest.name,
    document: PluginUiDocument(
      schemaVersion: PluginUiDocument.supportedSchemaVersion,
      title: manifest.name,
      root: parsed.root!,
    ),
    state: result.state,
    form: result.form,
  );
}

Future<void> _pumpPage(WidgetTester tester, _PluginPage page) async {
  tester.view.physicalSize = const Size(1000, 800);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });
  final theme = buildAppTheme(Brightness.light);
  await tester.pumpWidget(
    MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: theme,
      home: Scaffold(
        backgroundColor: theme.scaffoldBackgroundColor,
        body: SizedBox(
          width: 1000,
          height: 800,
          child: PluginPageHost(
            pluginId: page.id,
            document: page.document,
            dispatcher: _NoopDispatcher(),
            initialState: page.state,
            initialForm: page.form,
            autoLoad: false,
          ),
        ),
      ),
    ),
  );
  // 不用 pumpAndSettle：插件页可能包含持续动画（状态灯、进度条），
  // 固定泵两帧到列表入场动画（180ms）结束即可得到稳定基线。
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 250));
  expect(tester.takeException(), isNull, reason: '${page.id} 渲染出现异常');
}

void main() {
  if (!Platform.isWindows) {
    test(
      '插件页面 golden 仅在 Windows 维护',
      () {},
      skip: '字体与渲染差异较大，golden 只在 Windows 生成与校验',
    );
    return;
  }
  final rootPath = findPluginSourceRoot();
  if (rootPath == null) {
    test('缺少官方插件源码', () {}, skip: '未找到 lg-plugin 检出，跳过');
    return;
  }
  final node = resolveScriptUiNode();
  if (node == null) {
    test('缺少 Node', () {}, skip: '脚本 UI 页面 golden 需要 Node');
    return;
  }
  final root = Directory(rootPath);
  Directory('test/goldens/plugin_pages').createSync(recursive: true);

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
  if (manifests.isEmpty) {
    test('缺少插件目录', () {
      fail('$rootPath 下没有插件目录');
    });
    return;
  }

  late final Map<String, PluginPageFixture> fixtures;
  setUpAll(() async {
    fixtures = await loadPluginPageFixtures();
  });

  for (final manifestFile in manifests) {
    final directory = manifestFile.parent;
    final parsed = parsePluginManifest(
      jsonDecode(manifestFile.readAsStringSync()),
    );
    if (parsed.value == null || parsed.hasErrors) {
      final issues = summarizeIssues(parsed.issues);
      test('插件 manifest 不合法：${manifestFile.path}', () {
        fail('${manifestFile.path}: $issues');
      });
      continue;
    }
    final manifest = parsed.value!;

    testWidgets('插件主页面 golden：${manifest.id}', (tester) async {
      final fixture = fixtures[manifest.id] ?? const PluginPageFixture();
      final _PluginPage page;
      if (manifest.uiKind == PluginUiKind.script) {
        // testWidgets 运行在 FakeAsync 里，真实进程 I/O 必须走 runAsync，
        // 否则 stdin/exitCode 的 Future 永远等不到完成。
        final probed = await tester.runAsync(
          () => _scriptPage(manifest, directory, fixture),
        );
        page = probed!;
      } else {
        page = _PluginPage(
          id: manifest.id,
          name: manifest.name,
          document: _declarativeDocument(manifest, directory),
          state: fixture.state,
          form: fixture.form,
        );
      }
      await _pumpPage(tester, page);
      await expectLater(
        find.byType(Scaffold),
        matchesGoldenFile('goldens/plugin_pages/${manifest.id}.png'),
      );
    });
  }
}
