import 'dart:convert';
import 'dart:io';

import 'package:lgroup_plugin_core/plugin_core.dart';
import 'package:lgroup_plugin_publish_core/lgroup_plugin_publish_core.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'fakes.dart';

Directory _writeScriptPlugin({
  String id = 'com.example.script_demo',
  String source = _validScriptSource,
  bool withTests = true,
}) {
  final root = tempDir('plugin_test');
  File(p.join(root.path, 'manifest.json')).writeAsStringSync(
    jsonEncode(<String, Object?>{
      'schemaVersion': 1,
      'apiVersion': 1,
      'id': id,
      'name': '脚本测试插件',
      'version': '1.0.0',
      'uiKind': 'script',
      'runtime': <String, Object?>{'entry': 'main.js'},
      'uses': <Object?>['ui.close'],
      'actions': <Object?>['refresh'],
      'compatibility': <String, Object?>{
        'roles': <Object?>['primary'],
        'platforms': <Object?>['windows'],
      },
    }),
  );
  File(p.join(root.path, 'main.js')).writeAsStringSync(source);
  if (withTests) {
    final testsDir = Directory(p.join(root.path, 'tests'))..createSync();
    File(p.join(testsDir.path, 'smoke.test.mjs')).writeAsStringSync('''
import test from 'node:test';
import assert from 'node:assert/strict';

test('smoke', () => {
  assert.equal(1 + 1, 2);
});
''');
  }
  return root;
}

const String _validScriptSource = '''
globalThis.pluginActions = {
  async refresh() {
    return { ok: true, state: { count: 1 } };
  }
};

globalThis.pluginUi = {
  render() {
    return ui.column({ gap: 'sm' }, [
      ui.text({ text: 'ok' }),
      ui.button({ label: '关闭', onTap: ui.action('ui.close') })
    ]);
  }
};
''';

const String _invalidDeclarationSource = '''
globalThis.pluginActions = {
  async refresh() {
    await plugin.call('library.items.list', {});
    return { ok: true, state: {} };
  }
};

globalThis.pluginUi = {
  render() {
    return ui.column({ gap: 'sm' }, [
      ui.button({ label: '刷新', onTap: ui.action('refresh') }),
      ui.button({ label: '丢失', onTap: ui.action('not_declared') })
    ]);
  }
};
''';

const String _undeclaredHostSource = '''
globalThis.pluginActions = {
  async refresh() {
    await plugin.call('library.items.list', {});
    return { ok: true, state: {} };
  }
};

globalThis.pluginUi = {
  render() {
    return ui.column({ gap: 'sm' }, [
      ui.button({ label: '刷新', onTap: ui.action('refresh') })
    ]);
  }
};
''';

void main() {
  test('声明扫描：缺 uses / actions 会报出具体动作', () {
    final manifest = parsePluginManifest(<String, Object?>{
      'schemaVersion': 1,
      'apiVersion': 1,
      'id': 'com.example.declare',
      'name': '声明测试',
      'version': '1.0.0',
      'uiKind': 'script',
      'runtime': <String, Object?>{'entry': 'main.js'},
      'uses': <Object?>['ui.close'],
      'actions': <Object?>['refresh'],
      'compatibility': <String, Object?>{
        'roles': <Object?>['primary'],
        'platforms': <Object?>['windows'],
      },
    }).value!;
    final issues = scanPluginDeclarationIssues(
      manifest: manifest,
      source: _invalidDeclarationSource,
    );
    expect(
      issues,
      contains('main.js 调用了未在 manifest.uses 声明的宿主动作「library.items.list」'),
    );
    expect(
      issues,
      contains('main.js 引用了未在 manifest.actions / uses 声明的动作「not_declared」'),
    );
  });

  test('test 命令：通过校验与 tests/*.test.mjs', () async {
    final root = _writeScriptPlugin();
    addTearDown(() => root.deleteSync(recursive: true));
    final out = StringBuffer();
    final err = StringBuffer();
    final code = await runPluginPublishCli(
      <String>['test', root.path, '--json'],
      out: out,
      err: err,
      config: testConfig(tempDir('plugin_test_cfg')),
    );
    expect(code, exitOk, reason: '$out\n$err');
    final decoded = jsonDecode('$out') as Map<String, Object?>;
    expect(decoded['ok'], isTrue);
    final data = decoded['data'] as Map<String, Object?>;
    final plugins = data['plugins'] as List<Object?>;
    final report = plugins.single as Map<String, Object?>;
    expect(report['id'], 'com.example.script_demo');
    final tests = report['tests'] as Map<String, Object?>;
    expect(tests['passed'], isTrue);
    expect(tests['skipped'], isFalse);
    expect(tests['files'], contains('tests/smoke.test.mjs'));
  });

  test('test --require-tests：没有测试目录时失败', () async {
    final root = _writeScriptPlugin(withTests: false);
    addTearDown(() => root.deleteSync(recursive: true));
    final out = StringBuffer();
    final err = StringBuffer();
    final code = await runPluginPublishCli(
      <String>['test', root.path, '--require-tests', '--json'],
      out: out,
      err: err,
      config: testConfig(tempDir('plugin_test_cfg')),
    );
    expect(code, exitPluginInvalid);
    final decoded = jsonDecode('$out') as Map<String, Object?>;
    expect(decoded['code'], 'tests_missing');
  });

  test('test 命令：声明不一致直接失败', () async {
    final root = _writeScriptPlugin(source: _undeclaredHostSource);
    addTearDown(() => root.deleteSync(recursive: true));
    final out = StringBuffer();
    final err = StringBuffer();
    final code = await runPluginPublishCli(
      <String>['test', root.path, '--json'],
      out: out,
      err: err,
      config: testConfig(tempDir('plugin_test_cfg')),
    );
    expect(code, exitPluginInvalid);
    final decoded = jsonDecode('$out') as Map<String, Object?>;
    expect(decoded['code'], 'declaration_invalid');
    expect('${decoded['error']}', contains('library.items.list'));
  });
}
