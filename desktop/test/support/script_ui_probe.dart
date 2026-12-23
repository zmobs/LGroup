import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:lgroup_plugin_core/plugin_core.dart';

final class ScriptUiProbePlugin {
  const ScriptUiProbePlugin({
    required this.id,
    required this.source,
    this.state = const <String, Object?>{},
    this.form = const <String, Object?>{},
  });

  final String id;
  final String source;
  final Map<String, Object?> state;
  final Map<String, Object?> form;

  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'source': source,
    if (state.isNotEmpty) 'state': state,
    if (form.isNotEmpty) 'form': form,
  };
}

final class ScriptUiProbeResult {
  const ScriptUiProbeResult({
    required this.id,
    this.tree,
    this.state = const <String, Object?>{},
    this.form = const <String, Object?>{},
    this.error,
    this.skipped = false,
    this.reason,
  });

  final String id;
  final Object? tree;
  final Map<String, Object?> state;
  final Map<String, Object?> form;
  final String? error;
  final bool skipped;
  final String? reason;

  factory ScriptUiProbeResult.fromJson(Map<String, Object?> map) {
    final rawTree = map['tree'];
    final rawState = map['state'];
    final rawForm = map['form'];
    return ScriptUiProbeResult(
      id: map['id']! as String,
      tree: rawTree is String ? jsonDecode(rawTree) : null,
      state: rawState is String
          ? (jsonDecode(rawState) as Map<String, Object?>)
          : const <String, Object?>{},
      form: rawForm is String
          ? (jsonDecode(rawForm) as Map<String, Object?>)
          : const <String, Object?>{},
      error: map['error'] as String?,
      skipped: map['skipped'] == true,
      reason: map['reason'] as String?,
    );
  }
}

final class ScriptUiProbeException implements Exception {
  const ScriptUiProbeException(this.message);

  final String message;

  @override
  String toString() => message;
}

String? resolveScriptUiNode() {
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

bool get scriptUiRenderRequired =>
    Platform.environment['DOBUILDER_SCRIPT_UI_RENDER_REQUIRED'] == '1' ||
    Platform.environment['CI'] == 'true';

/// 依次尝试：显式环境变量 → 本地工作区布局（LBuilder 同级）→ CI 检出布局
/// （`lg-plugin` 检到 LGroup 仓库根）。
String? findPluginSourceRoot() {
  final explicit = Platform.environment['DOBUILDER_PLUGIN_SOURCE_ROOT'];
  final candidates = <String>[
    if (explicit != null && explicit.trim().isNotEmpty) explicit,
    '../../lg-plugin',
    '../lg-plugin',
  ];
  for (final candidate in candidates) {
    if (Directory(candidate).existsSync()) {
      return candidate;
    }
  }
  return null;
}

Future<List<ScriptUiProbeResult>> runScriptUiProbe({
  required List<ScriptUiProbePlugin> plugins,
  String? nodeExecutable,
  Duration timeout = const Duration(seconds: 30),
}) async {
  if (plugins.isEmpty) {
    return const <ScriptUiProbeResult>[];
  }
  final node = nodeExecutable ?? resolveScriptUiNode();
  if (node == null) {
    throw const ScriptUiProbeException(
      '未找到 Node（NODE_EXE 或 PATH）。脚本 UI 的 render 校验依赖 Node。',
    );
  }
  final temp = Directory.systemTemp.createTempSync('dobuilder_ui_probe_');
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
        'plugins': <Object?>[for (final plugin in plugins) plugin.toJson()],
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
      throw const ScriptUiProbeException('render 校验脚本执行超时');
    }
    final stdoutText = await stdoutFuture;
    final stderrText = await stderrFuture;
    if (exitCode != 0) {
      throw ScriptUiProbeException(
        'render 校验脚本失败（exit=$exitCode）：'
        '${stderrText.trim().isEmpty ? stdoutText.trim() : stderrText.trim()}',
      );
    }
    final lines = stdoutText
        .split(RegExp(r'\r?\n'))
        .where((line) => line.trim().isNotEmpty)
        .toList(growable: false);
    final results = <ScriptUiProbeResult>[];
    for (final line in lines) {
      final decoded = jsonDecode(line);
      if (decoded is! Map<String, Object?>) {
        throw const ScriptUiProbeException('render 校验脚本返回了非对象结果');
      }
      results.add(ScriptUiProbeResult.fromJson(decoded));
    }
    if (results.length != plugins.length) {
      throw ScriptUiProbeException(
        '校验结果数量与插件数量不一致：${results.length} != ${plugins.length}',
      );
    }
    return results;
  } on TimeoutException {
    process?.kill();
    throw const ScriptUiProbeException('render 校验脚本执行超时');
  } finally {
    process?.kill();
    if (temp.existsSync()) {
      temp.deleteSync(recursive: true);
    }
  }
}
