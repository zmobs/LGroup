import 'dart:convert';
import 'dart:io';

import 'package:lgroup_plugin_publish_core/lgroup_plugin_publish_core.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

Future<Directory> _scriptPlugin({
  required String id,
  required String source,
}) async {
  final root = await Directory.systemTemp.createTemp('plugin_script_ui_');
  await File(p.join(root.path, 'main.js')).writeAsString(source);
  await File(p.join(root.path, 'manifest.json')).writeAsString(
    jsonEncode(<String, Object?>{
      'schemaVersion': 1,
      'apiVersion': 1,
      'id': id,
      'name': '脚本 UI 测试',
      'version': '1.0.0',
      'uiKind': 'script',
      'runtime': <String, Object?>{'entry': 'main.js'},
      'uses': <Object?>['ui.close'],
      'compatibility': <String, Object?>{
        'roles': <Object?>['primary'],
        'platforms': <Object?>['windows'],
      },
    }),
  );
  return root;
}

const String _validSource = '''
globalThis.pluginUi = {
  render() {
    return ui.column({ gap: 'md' }, [
      ui.text({ text: 'ok', size: 'large' })
    ]);
  }
};
''';

const String _invalidSource = '''
globalThis.pluginUi = {
  render() {
    return ui.column({ gap: 'md' }, [
      ui.text({ text: 'bad', size: 'lg' }),
      ui.keyGrid({
        columns: 15.1,
        rows: 1,
        keys: [{ id: 'a', label: 'A', x: 0, y: 0, w: 1, h: 1 }]
      })
    ]);
  }
};
''';

void main() {
  test('合法脚本 UI 通过 render 门禁', () async {
    final root = await _scriptPlugin(
      id: 'com.dobuilder.script_ok',
      source: _validSource,
    );
    addTearDown(() async {
      if (await root.exists()) {
        await root.delete(recursive: true);
      }
    });
    final package = await loadPluginPackage(root);
    expect(package.renderChecked, isTrue);
  });

  test('非法脚本 UI 在加载阶段被拒绝', () async {
    final root = await _scriptPlugin(
      id: 'com.dobuilder.script_bad',
      source: _invalidSource,
    );
    addTearDown(() async {
      if (await root.exists()) {
        await root.delete(recursive: true);
      }
    });
    await expectLater(
      loadPluginPackage(root),
      throwsA(
        isA<PluginPublishException>()
            .having((error) => error.code, 'code', 'ui_render_invalid')
            .having((error) => error.message, 'message', contains('size'))
            .having((error) => error.message, 'message', contains('columns')),
      ),
    );
  });

  test('缺少 Node 时给出可操作错误', () async {
    await expectLater(
      checkScriptUiRender(
        pluginId: 'com.dobuilder.script_ok',
        source: _validSource,
        allowedActions: const <String>{'ui.close'},
        nodeExecutable: 'definitely-not-a-node-binary',
      ),
      throwsA(
        isA<PluginPublishException>().having(
          (error) => error.code,
          'code',
          'node_missing',
        ),
      ),
    );
  });

  test('显式跳过 render 校验时仍可加载旧包', () async {
    final root = await _scriptPlugin(
      id: 'com.dobuilder.script_skip',
      source: _invalidSource,
    );
    addTearDown(() async {
      if (await root.exists()) {
        await root.delete(recursive: true);
      }
    });
    final package = await loadPluginPackage(root, skipScriptUiRender: true);
    expect(package.renderChecked, isFalse);
  });
}
