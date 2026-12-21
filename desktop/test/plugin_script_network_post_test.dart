import 'dart:io';

import 'package:dobuilder_app_kit/services/plugins/plugin_action.dart';
import 'package:dobuilder_app_kit/services/plugins/plugin_script_runtime.dart';
import 'package:flutter_test/flutter_test.dart';

final class _NoopHostDispatcher implements PluginActionDispatcher {
  @override
  Future<PluginActionResult> dispatch(
    String action,
    Map<String, Object?> params, {
    PluginActionReporter? reporter,
  }) async {
    return const PluginActionResult();
  }
}

void main() {
  test('QuickJS 脚本通过 plugin.network.post 发送 POST 请求', () async {
    final data = Directory.systemTemp.createTempSync('dobuilder_script_post');
    addTearDown(() {
      if (data.existsSync()) {
        data.deleteSync(recursive: true);
      }
    });
    final requests = <String>[];
    final engine = QuickJsPluginScriptEngine(
      PluginScriptConfig(
        pluginId: 'com.dobuilder.test_post',
        source: r'''
globalThis.pluginActions = {
  async send(params) {
    const result = await plugin.network.post(
      'https://api.example.com/hook',
      '{"hello":"world"}',
      { 'content-type': 'application/json' },
    );
    return { state: { status: result.status, body: result.body } };
  }
};
''',
        hostActions: const <String>{},
        permissions: const <String>{'network'},
        networkHosts: const <String>['api.example.com'],
        dataDirectory: data,
        hostDispatcher: _NoopHostDispatcher(),
        httpPostFetcher: (uri, headers, body, timeout) async {
          requests.add('${uri.host}|$body|${headers['content-type']}');
          return const PluginHttpResponse(
            statusCode: 201,
            headers: <String, String>{'content-type': 'application/json'},
            body: '{"ok":true}',
          );
        },
      ),
    );
    if (!engine.isAvailable) {
      engine.dispose();
      return;
    }
    try {
      final result = await engine.invoke('send', const <String, Object?>{});
      expect(result.ok, isTrue, reason: '${result.code}: ${result.message}');
      expect(result.state['status'], 201);
      expect(result.state['body'], '{"ok":true}');
      expect(requests, <String>[
        'api.example.com|{"hello":"world"}|application/json',
      ]);
    } finally {
      engine.dispose();
    }
  });
}
