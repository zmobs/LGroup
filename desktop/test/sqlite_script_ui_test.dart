import 'dart:convert';
import 'dart:io';

import 'package:dobuilder_app_kit/services/plugins/plugin_action.dart';
import 'package:dobuilder_app_kit/services/plugins/plugin_script_runtime.dart';
import 'package:dobuilder_plugin_core/plugin_core.dart';
import 'package:dobuilder_plugin_ui_runtime/dobuilder_plugin_ui_runtime.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/plugin_source.dart';

final class _FakeHostDispatcher implements PluginActionDispatcher {
  @override
  Future<PluginActionResult> dispatch(
    String action,
    Map<String, Object?> params, {
    PluginActionReporter? reporter,
  }) async {
    return const PluginActionResult();
  }
}

PluginUiNode? _find(PluginUiNode node, String type) {
  if (node.type == type) {
    return node;
  }
  for (final child in node.children) {
    final found = _find(child, type);
    if (found != null) {
      return found;
    }
  }
  return null;
}

void main() {
  if (!pluginSourceAvailable) {
    test('缺少 ../../lg-plugin', () {}, skip: 'lg-plugin 未检出，跳过官方插件包用例');
    return;
  }
  test('SQLite 试点脚本能返回组件树', () async {
    final directory = Directory(
      '$pluginSourceRoot/com.dobuilder.sqlite_editor',
    );
    final manifestResult = parsePluginManifest(
      jsonDecode(File('${directory.path}/manifest.json').readAsStringSync()),
    );
    expect(manifestResult.ok, isTrue, reason: manifestResult.issues.join('\n'));
    final manifest = manifestResult.value!;
    expect(manifest.uiKind, PluginUiKind.script);

    final runtimePath = manifest.runtimePath!;
    final source = File('${directory.path}/$runtimePath').readAsStringSync();
    final data = Directory.systemTemp.createTempSync('dobuilder_sqlite_ui_');
    addTearDown(() {
      if (data.existsSync()) {
        data.deleteSync(recursive: true);
      }
    });
    final engine = QuickJsPluginScriptEngine(
      PluginScriptConfig(
        pluginId: manifest.id,
        source: source,
        hostActions: manifest.uses.toSet(),
        scriptActions: manifest.scriptActions.toSet(),
        permissions: manifest.permissions.toSet(),
        dataDirectory: data,
        hostDispatcher: _FakeHostDispatcher(),
      ),
    );
    if (!engine.isAvailable) {
      engine.dispose();
      return;
    }
    try {
      final loaded = await engine.onLoad(
        PluginUiRenderRequest(pluginId: manifest.id),
      );
      expect(loaded?.form.containsKey('sql'), isTrue);

      final result = await engine.render(
        PluginUiRenderRequest(
          pluginId: manifest.id,
          state: <String, Object?>{
            'open': true,
            'sessionId': 'session-1',
            'dbPath': '/tmp/demo.db',
            'tableCount': 1,
            'tables': <Object?>[
              <String, Object?>{'name': 'users', 'countLabel': '3 行'},
            ],
            'table': 'users',
            'columns': <Object?>[
              <String, Object?>{'key': 'name', 'label': 'name'},
            ],
            'rows': <Object?>[
              <String, Object?>{'_rowid_': 1, 'name': 'alice'},
            ],
            'page': 0,
            'pageCount': 1,
            'total': 1,
            'hasPrev': false,
            'hasNext': false,
            'hasRowid': true,
          },
          form: <String, Object?>{'sql': 'select 1'},
        ),
      );
      expect(result.ok, isTrue, reason: result.message);
      expect(result.title, 'SQLite 编辑工具');
      expect(result.root!.type, 'column');
      expect(_find(result.root!, 'dataGrid'), isNotNull);
      expect(_find(result.root!, 'dynamicForm'), isNotNull);
      expect(_find(result.root!, 'codeEditor'), isNotNull);
      expect(
        result.root!.children.first.props['text'],
        contains('选择 SQLite 数据库'),
      );
    } finally {
      engine.dispose();
    }
  });
}
