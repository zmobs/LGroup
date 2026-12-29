import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:lgroup_plugin_core/plugin_core.dart';
import 'package:path/path.dart' as p;

import 'errors.dart';
import 'plugin_package.dart';
import 'plugin_pack.dart';

/// 宿主内建的 `ui.*` / `plugin.*` 动作，不需要写进 `manifest.uses` / `actions`。
const Set<String> kPluginBuiltinUiActions = <String>{
  'ui.close',
  'ui.cancel',
  'ui.set_form',
  'ui.navigate',
  'ui.back',
  'plugin.reload',
};

final RegExp _hostCallPattern = RegExp(
  r'''plugin\.call\(\s*(['"])([^'"]+)\1\s*[,)]''',
);
final RegExp _uiActionPattern = RegExp(
  r'''ui\.action\(\s*(['"])([^'"]+)\1\s*[,)]''',
);
final RegExp _stringLiteralPattern = RegExp(r'''(['"])([^'"\r\n]+)\1''');

/// 扫描 `main.js` 里字面量形式的宿主调用与界面动作，检查声明一致性。
///
/// 只检查能静态确定的字符串字面量；动态拼接的调用留给 Node 测试的
/// fake host 覆盖检查兜底。
List<String> scanPluginDeclarationIssues({
  required PluginManifest manifest,
  required String source,
}) {
  final issues = <String>[];
  final declaredUses = manifest.uses.toSet();
  final declaredActions = <String>{
    ...manifest.scriptActions,
    ...manifest.uses,
    ...kPluginBuiltinUiActions,
  };

  final calledHostActions = <String>{};
  // 既检查直接 plugin.call('x') 的字面量，也检查包装函数里出现的已知宿主
  // 动作字符串（如 callHost('audio.playback.play', ...)）。
  for (final match in _stringLiteralPattern.allMatches(source)) {
    final id = match.group(2)!.trim();
    if (pluginHostActionById(id) == null) {
      continue;
    }
    calledHostActions.add(id);
  }
  for (final match in _hostCallPattern.allMatches(source)) {
    final id = match.group(2)!.trim();
    if (id.isEmpty) {
      continue;
    }
    if (pluginHostActionById(id) == null) {
      issues.add('main.js 调用了未注册的宿主动作「$id」');
      continue;
    }
    calledHostActions.add(id);
  }
  for (final id in calledHostActions) {
    if (!declaredUses.contains(id)) {
      issues.add('main.js 调用了未在 manifest.uses 声明的宿主动作「$id」');
    }
  }

  final referencedActions = <String>{};
  for (final match in _uiActionPattern.allMatches(source)) {
    final id = match.group(2)!.trim();
    if (id.isEmpty) {
      continue;
    }
    referencedActions.add(id);
    if (!declaredActions.contains(id)) {
      issues.add('main.js 引用了未在 manifest.actions / uses 声明的动作「$id」');
    }
  }

  return <String>[...issues.toSet()];
}

final class PluginTestReport {
  const PluginTestReport({
    required this.pluginId,
    required this.version,
    required this.renderChecked,
    required this.hostCalls,
    required this.declarationIssues,
    required this.tests,
    required this.pack,
  });

  final String pluginId;
  final String version;
  final bool renderChecked;
  final List<String> hostCalls;
  final List<String> declarationIssues;
  final Map<String, Object?> tests;
  final Map<String, Object?> pack;

  Map<String, Object?> toJson() => <String, Object?>{
    'id': pluginId,
    'version': version,
    'renderChecked': renderChecked,
    'declarations': <String, Object?>{
      'ok': declarationIssues.isEmpty,
      'hostCalls': hostCalls,
      'issues': declarationIssues,
    },
    'pack': pack,
    'tests': tests,
  };
}

/// 运行一个插件的完整本地测试：
///
/// 1. `loadPluginPackage`：manifest / ui / cleanup 与脚本 UI render 校验；
/// 2. 静态声明一致性：`plugin.call` / `ui.action` 与 manifest 对照；
/// 3. 若存在 `tests/`，用 `node --test` 运行其中的插件自测。
Future<PluginTestReport> runPluginTestSuite(
  Directory directory, {
  bool requireTests = false,
  bool updateSnapshots = false,
  Duration timeout = const Duration(seconds: 120),
  String? nodeExecutable,
}) async {
  final package = await loadPluginPackage(directory);
  final manifest = package.manifest;
  final issues = <String>[];
  final hostCalls = <String>{};

  final runtimePath = manifest.runtimePath;
  if (runtimePath != null) {
    final scriptFile = File(p.join(directory.path, runtimePath));
    if (await scriptFile.exists()) {
      final source = await scriptFile.readAsString();
      issues.addAll(
        scanPluginDeclarationIssues(manifest: manifest, source: source),
      );
      for (final match in _stringLiteralPattern.allMatches(source)) {
        final id = match.group(2)!.trim();
        if (pluginHostActionById(id) != null) {
          hostCalls.add(id);
        }
      }
    }
  }
  if (issues.isNotEmpty) {
    throw PluginPublishException(
      '插件声明一致性校验失败（${manifest.id}）：${issues.join('；')}',
      code: 'declaration_invalid',
      exitCode: 8,
    );
  }

  final packSmoke = await _runPackRoundtrip(directory, manifest);

  final testsDirectory = Directory(p.join(directory.path, 'tests'));
  final testFiles = <String>[];
  if (await testsDirectory.exists()) {
    await for (final entity in testsDirectory.list(recursive: true)) {
      if (entity is File && entity.path.endsWith('.test.mjs')) {
        testFiles.add(
          p.relative(entity.path, from: directory.path).replaceAll('\\', '/'),
        );
      }
    }
    testFiles.sort();
  }

  Map<String, Object?> testsJson;
  if (testFiles.isEmpty) {
    if (requireTests) {
      throw PluginPublishException(
        '插件 ${manifest.id} 缺少自动化测试：请在 ${p.join(directory.path, 'tests')} '
        '下添加 *.test.mjs',
        code: 'tests_missing',
        exitCode: 8,
      );
    }
    testsJson = <String, Object?>{
      'passed': true,
      'skipped': true,
      'reason': '未找到 tests/*.test.mjs',
      'files': const <String>[],
    };
  } else {
    final output = await _runNodeTests(
      directory: directory,
      testFiles: testFiles,
      updateSnapshots: updateSnapshots,
      timeout: timeout,
      nodeExecutable: nodeExecutable,
    );
    testsJson = <String, Object?>{
      'passed': true,
      'skipped': false,
      'files': testFiles,
      'output': output,
    };
  }

  return PluginTestReport(
    pluginId: manifest.id,
    version: manifest.version.toString(),
    renderChecked: package.renderChecked,
    hostCalls: hostCalls.toList()..sort(),
    declarationIssues: issues,
    tests: testsJson,
    pack: packSmoke,
  );
}

/// 打包往返冒烟：生成可发布 zip → 确认测试目录未进包 → 解包 → 重新校验包。
Future<Map<String, Object?>> _runPackRoundtrip(
  Directory directory,
  PluginManifest manifest,
) async {
  final packed = await packPluginPackage(
    directory: directory,
    version: manifest.version.toString(),
  );
  final archive = ZipDecoder().decodeBytes(packed.bytes);
  final names = <String>[];
  final temp = Directory.systemTemp.createTempSync('dobuilder_pack_smoke_');
  try {
    for (final file in archive.files) {
      if (!file.isFile) {
        continue;
      }
      final normalized = file.name.replaceAll('\\', '/');
      if (normalized == 'tests' ||
          normalized.startsWith('tests/') ||
          normalized == '_testkit' ||
          normalized.startsWith('_testkit/')) {
        throw PluginPublishException(
          '插件 ${manifest.id} 的发布包包含了测试文件：$normalized',
          code: 'pack_invalid',
          exitCode: 8,
        );
      }
      names.add(normalized);
      final segments = normalized.split('/').where((part) => part.isNotEmpty);
      final target = File(p.joinAll(<String>[temp.path, ...segments]));
      await target.parent.create(recursive: true);
      await target.writeAsBytes(file.content, flush: true);
    }
    final unpacked = await loadPluginPackage(temp, skipScriptUiRender: true);
    if (unpacked.manifest.id != manifest.id ||
        unpacked.manifest.version.toString() != manifest.version.toString()) {
      throw PluginPublishException(
        '插件 ${manifest.id} 解包后 manifest 与源目录不一致',
        code: 'pack_invalid',
        exitCode: 8,
      );
    }
  } on PluginPublishException {
    rethrow;
  } on Object catch (error) {
    throw PluginPublishException(
      '插件 ${manifest.id} 打包往返校验失败：$error',
      code: 'pack_invalid',
      exitCode: 8,
    );
  } finally {
    if (temp.existsSync()) {
      temp.deleteSync(recursive: true);
    }
  }
  names.sort();
  return <String, Object?>{
    'passed': true,
    'files': names,
    'sha256': packed.sha256,
    'size': packed.size,
  };
}

Future<String> _runNodeTests({
  required Directory directory,
  required List<String> testFiles,
  required bool updateSnapshots,
  required Duration timeout,
  String? nodeExecutable,
}) async {
  final node = _resolveNode(nodeExecutable);
  final environment = <String, String>{
    ...Platform.environment,
    if (updateSnapshots) 'UPDATE_SNAPSHOTS': '1',
  };
  Process process;
  try {
    process = await Process.start(
      node,
      <String>['--test', ...testFiles],
      workingDirectory: directory.path,
      environment: environment,
    );
  } on ProcessException catch (error) {
    throw PluginPublishException(
      '无法启动 Node 运行插件测试：$error',
      code: 'node_missing',
      exitCode: 8,
    );
  }
  final stdoutFuture = process.stdout.transform(utf8.decoder).join();
  final stderrFuture = process.stderr.transform(utf8.decoder).join();
  final exitCode = await process.exitCode.timeout(
    timeout,
    onTimeout: () {
      process.kill();
      return -1;
    },
  );
  final stdoutText = await stdoutFuture;
  final stderrText = await stderrFuture;
  if (exitCode != 0) {
    final detail = _tail(
      stderrText.trim().isEmpty
          ? stdoutText.trim()
          : '${stdoutText.trim()}\n${stderrText.trim()}'.trim(),
    );
    throw PluginPublishException(
      '插件测试失败（${directory.path}，exit=$exitCode）：$detail',
      code: 'tests_failed',
      exitCode: 8,
    );
  }
  return _tail(
    stdoutText.trim().isEmpty ? stderrText.trim() : stdoutText.trim(),
  );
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
    '插件测试需要 Node（当前：$candidate）。'
    '请安装 Node 并确认 node 在 PATH 中，或设置 NODE_EXE。',
    code: 'node_missing',
    exitCode: 8,
  );
}

String _tail(String text, {int limit = 4000}) {
  if (text.length <= limit) {
    return text;
  }
  return text.substring(text.length - limit);
}
