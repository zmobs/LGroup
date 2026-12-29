import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lgroup_plugin_engine/lgroup_plugin_engine.dart';
import 'package:path/path.dart' as p;

import 'support/plugin_source.dart';

final class _FakeBrowserDispatcher implements PluginActionDispatcher {
  final List<String> calls = <String>[];
  final List<Map<String, Object?>> callParams = <Map<String, Object?>>[];
  bool opened = false;
  String url = '';

  @override
  Future<PluginActionResult> dispatch(
    String action,
    Map<String, Object?> params, {
    PluginActionReporter? reporter,
  }) async {
    calls.add(action);
    callParams.add(Map<String, Object?>.of(params));
    switch (action) {
      case 'browser.status':
        return const PluginActionResult(
          state: <String, Object?>{'engine': 'CEF', 'cefAvailable': true},
        );
      case 'browser.state':
        return PluginActionResult(
          state: <String, Object?>{
            'opened': opened,
            'url': url,
            'title': opened ? '示例' : '',
            'isLoading': false,
            'canGoBack': opened,
            'canGoForward': false,
          },
        );
      case 'browser.open':
        opened = true;
        url = '${params['url'] ?? ''}';
        return PluginActionResult(
          state: <String, Object?>{
            'opened': true,
            'url': url,
            'title': 'LGroup 浏览器',
            'engine': 'CEF',
          },
        );
      case 'browser.navigate':
        url = '${params['url'] ?? ''}';
        return PluginActionResult(
          state: <String, Object?>{'navigated': true, 'url': url},
        );
      case 'browser.history':
        return PluginActionResult(
          state: <String, Object?>{'op': params['op'], 'navigated': true},
        );
      case 'browser.close':
        opened = false;
        return const PluginActionResult(
          state: <String, Object?>{'closed': true},
        );
    }
    return PluginActionResult.failure('未知动作：$action', code: 'action_unknown');
  }
}

void main() {
  if (!pluginSourceAvailable) {
    test('缺少 ../../lg-plugin', () {}, skip: 'lg-plugin 未检出，跳过官方插件包用例');
    return;
  }

  late Directory data;
  late _FakeBrowserDispatcher host;
  late QuickJsPluginScriptEngine engine;

  setUp(() {
    data = Directory.systemTemp.createTempSync('dobuilder_browser_plugin_');
    host = _FakeBrowserDispatcher();
    final source = File(
      p.join(pluginSourcePath('com.dobuilder.browser'), 'main.js'),
    ).readAsStringSync();
    engine = QuickJsPluginScriptEngine(
      PluginScriptConfig(
        pluginId: 'com.dobuilder.browser',
        source: source,
        hostActions: <String>{
          'browser.status',
          'browser.open',
          'browser.close',
          'browser.navigate',
          'browser.history',
          'browser.state',
        },
        scriptActions: <String>{
          'browser_ui.load',
          'browser_ui.go',
          'browser_ui.back',
          'browser_ui.forward',
          'browser_ui.reload',
          'browser_ui.refresh',
          'browser_ui.close',
          'browser_ui.on_event',
        },
        permissions: const <String>{'component.browser'},
        dataDirectory: data,
        hostDispatcher: host,
      ),
    );
  });

  tearDown(() {
    engine.dispose();
    if (data.existsSync()) {
      data.deleteSync(recursive: true);
    }
  });

  test('load 返回引擎与未打开状态', () async {
    if (!engine.isAvailable) {
      return;
    }
    final result = await engine.invoke(
      'browser_ui.load',
      const <String, Object?>{},
    );
    expect(result.ok, isTrue, reason: result.message);
    expect(result.state['engine'], 'CEF');
    expect(result.state['cefAvailable'], isTrue);
    expect(result.state['opened'], isFalse);
  });

  test('go 自动补全 https 并首次打开窗口，之后跳转复用会话', () async {
    if (!engine.isAvailable) {
      return;
    }
    final first = await engine.invoke('browser_ui.go', <String, Object?>{
      'url': 'example.com',
    });
    expect(first.ok, isTrue, reason: first.message);
    expect(host.calls, contains('browser.open'));
    expect(host.callParams.last['url'], 'https://example.com');
    expect(first.form['url'], 'https://example.com');

    final second = await engine.invoke('browser_ui.go', <String, Object?>{
      'url': 'https://example.org/page',
    });
    expect(second.ok, isTrue, reason: second.message);
    expect(host.calls, contains('browser.navigate'));
    expect(second.form['url'], 'https://example.org/page');

    final invalid = await engine.invoke('browser_ui.go', <String, Object?>{
      'url': 'javascript:alert(1)',
    });
    expect(invalid.ok, isFalse);
    expect(invalid.code, 'invalid_url');
  });

  test('on_event 把 browser.session 状态同步到 state 与地址栏表单', () async {
    if (!engine.isAvailable) {
      return;
    }
    final result = await engine.invoke('browser_ui.on_event', <String, Object?>{
      'event': <String, Object?>{
        'name': 'state',
        'data': <String, Object?>{
          'url': 'https://example.com/next',
          'title': '下一页',
          'isLoading': false,
          'canGoBack': true,
          'canGoForward': false,
        },
      },
    });
    expect(result.ok, isTrue, reason: result.message);
    expect(result.state['url'], 'https://example.com/next');
    expect(result.state['title'], '下一页');
    expect(result.state['canGoBack'], isTrue);
    expect(result.form['url'], 'https://example.com/next');

    final closed = await engine.invoke('browser_ui.on_event', <String, Object?>{
      'event': <String, Object?>{'name': 'closed', 'data': <String, Object?>{}},
    });
    expect(closed.ok, isTrue, reason: closed.message);
    expect(closed.state['opened'], isFalse);
  });
}
