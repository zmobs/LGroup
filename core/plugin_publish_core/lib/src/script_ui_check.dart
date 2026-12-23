import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:lgroup_plugin_core/plugin_core.dart';
import 'package:lgroup_plugin_ui_runtime/lgroup_plugin_ui_runtime.dart';

import 'errors.dart';

/// 在 Node 隔离上下文里执行脚本 UI 的 `onLoad` + `render`，并用客户端同一套
/// 协议校验组件树。
///
/// 只校验，不执行宿主动作：`plugin.*` 在 harness 里全是空实现。Node 是发布
/// 机的显式依赖；缺失时失败并提示安装，或设置
/// `DOBUILDER_SKIP_SCRIPT_UI_RENDER=1` 应急跳过。
Future<void> checkScriptUiRender({
  required String pluginId,
  required String source,
  required Set<String> allowedActions,
  String? nodeExecutable,
  Duration timeout = const Duration(seconds: 30),
}) async {
  final node = _resolveNode(nodeExecutable);
  final temp = Directory.systemTemp.createTempSync('dobuilder_script_ui_');
  final harness = File('${temp.path}${Platform.pathSeparator}harness.mjs');
  Process? process;
  try {
    harness.writeAsStringSync(kPluginUiRenderHarnessSource);
    process = await Process.start(node, <String>[harness.path]);
    final stdoutFuture = process.stdout.transform(utf8.decoder).join();
    final stderrFuture = process.stderr.transform(utf8.decoder).join();
    process.stdin.write(
      jsonEncode(<String, Object?>{
        'uiTypes': kPluginComponents.keys.toList()..sort(),
        'plugins': <Object?>[
          <String, Object?>{'id': pluginId, 'source': source},
        ],
      }),
    );
    await process.stdin.close();
    final exitCode = await process.exitCode.timeout(
      timeout,
      onTimeout: () {
        process?.kill();
        return -1;
      },
    );
    if (exitCode == -1) {
      throw PluginPublishException(
        '脚本 UI 渲染校验超时：$pluginId（${timeout.inSeconds}s）',
        code: 'ui_render_timeout',
        exitCode: 8,
      );
    }
    final stdoutText = await stdoutFuture;
    final stderrText = await stderrFuture;
    if (exitCode != 0) {
      throw PluginPublishException(
        '脚本 UI 渲染校验执行失败：$pluginId：'
        '${stderrText.trim().isEmpty ? stdoutText.trim() : stderrText.trim()}',
        code: 'ui_render_invalid',
        exitCode: 8,
      );
    }
    final lines = stdoutText
        .split(RegExp(r'\r?\n'))
        .where((line) => line.trim().isNotEmpty)
        .toList(growable: false);
    if (lines.length != 1) {
      throw PluginPublishException(
        '脚本 UI 渲染校验返回了 ${lines.length} 条结果：$pluginId',
        code: 'ui_render_invalid',
        exitCode: 8,
      );
    }
    final decoded = jsonDecode(lines.first);
    if (decoded is! Map<String, Object?>) {
      throw PluginPublishException(
        '脚本 UI 渲染校验返回了非对象结果：$pluginId',
        code: 'ui_render_invalid',
        exitCode: 8,
      );
    }
    final error = decoded['error'];
    if (error is String && error.isNotEmpty) {
      throw PluginPublishException(
        '脚本 UI 渲染失败：$pluginId：$error',
        code: 'ui_render_invalid',
        exitCode: 8,
      );
    }
    if (decoded['skipped'] == true) {
      // onLoad 返回 close=true：页面首屏不渲染。允许通过，但不是一个正常
      // 页面插件的行为，发布侧只能依赖插件作者自查。
      return;
    }
    final rawTree = decoded['tree'];
    if (rawTree is! String) {
      throw PluginPublishException(
        '脚本 UI 没有返回组件树：$pluginId',
        code: 'ui_render_invalid',
        exitCode: 8,
      );
    }
    final tree = jsonDecode(rawTree);
    final parsed = parsePluginUiScriptRender(
      tree,
      allowedActions: allowedActions,
    );
    if (!parsed.ok) {
      throw PluginPublishException(
        '脚本 UI 组件树不合法：$pluginId：${parsed.message}',
        code: 'ui_render_invalid',
        exitCode: 8,
      );
    }
  } on TimeoutException {
    process?.kill();
    throw PluginPublishException(
      '脚本 UI 渲染校验超时：$pluginId（${timeout.inSeconds}s）',
      code: 'ui_render_timeout',
      exitCode: 8,
    );
  } finally {
    process?.kill();
    if (temp.existsSync()) {
      temp.deleteSync(recursive: true);
    }
  }
}

String _resolveNode(String? explicit) {
  final configured = explicit?.trim();
  final candidate = configured != null && configured.isNotEmpty
      ? configured
      : (Platform.environment['NODE_EXE']?.trim().isNotEmpty == true
            ? Platform.environment['NODE_EXE']!.trim()
            : 'node');
  try {
    final probe = Process.runSync(candidate, <String>['--version']);
    if (probe.exitCode == 0) {
      return candidate;
    }
  } on ProcessException {
    // fall through
  }
  throw PluginPublishException(
    '脚本 UI 渲染校验需要 Node（当前：$candidate）。'
    '请安装 Node 并确保 node 在 PATH 中，或设置 NODE_EXE；'
    '确需跳过时设置 DOBUILDER_SKIP_SCRIPT_UI_RENDER=1。',
    code: 'node_missing',
    exitCode: 8,
  );
}
