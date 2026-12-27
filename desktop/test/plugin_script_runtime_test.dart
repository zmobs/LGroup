import 'dart:io';

import 'package:lgroup_app_kit/services/plugins/plugin_action.dart';
import 'package:lgroup_app_kit/services/plugins/plugin_dispatchers.dart';
import 'package:lgroup_app_kit/services/plugins/plugin_script_runtime.dart';
import 'package:lgroup_app_kit/services/plugins/plugin_storage.dart';
import 'package:lgroup_plugin_core/plugin_core.dart';
import 'package:lgroup_plugin_ui_runtime/lgroup_plugin_ui_runtime.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/plugin_source.dart';

final class _FakeHostDispatcher implements PluginActionDispatcher {
  final List<String> calls = <String>[];
  final List<PluginActionReporter?> reporters = <PluginActionReporter?>[];

  @override
  Future<PluginActionResult> dispatch(
    String action,
    Map<String, Object?> params, {
    PluginActionReporter? reporter,
  }) async {
    reporters.add(reporter);
    calls.add(action);
    if (action == 'host.echo') {
      return PluginActionResult(state: <String, Object?>{'echo': params['x']});
    }
    return PluginActionResult.failure('未知动作：$action', code: 'action_unknown');
  }
}

final class _FakeScriptEngine implements PluginScriptEngine {
  final List<String> actions = <String>[];
  bool disposed = false;

  @override
  Future<PluginActionResult> invoke(
    String action,
    Map<String, Object?> params, {
    PluginActionReporter? reporter,
  }) async {
    actions.add(action);
    return PluginActionResult(
      state: <String, Object?>{'script': action, 'value': params['x']},
    );
  }

  @override
  void dispose() {
    disposed = true;
  }
}

void main() {
  if (!pluginSourceAvailable) {
    test('缺少 ../../lg-plugin', () {}, skip: 'lg-plugin 未检出，跳过官方插件包用例');
    return;
  }
  test('脚本动作与宿主动作按来源分派', () async {
    final host = _FakeHostDispatcher();
    final engine = _FakeScriptEngine();
    final dispatcher = PluginScriptActionDispatcher(
      host: host,
      scriptHost: host,
      engine: engine,
      hostActions: <String>{'host.echo'},
      scriptActions: <String>{'calc'},
    );

    final scriptResult = await dispatcher.dispatch('calc', <String, Object?>{
      'x': 3,
    });
    expect(scriptResult.ok, isTrue);
    expect(scriptResult.state['value'], 3);
    expect(engine.actions, <String>['calc']);
    expect(host.calls, isEmpty);

    final hostResult = await dispatcher.dispatch('host.echo', <String, Object?>{
      'x': 9,
    });
    expect(hostResult.state['echo'], 9);
    expect(host.calls, <String>['host.echo']);

    final unknown = await dispatcher.dispatch(
      'other.action',
      const <String, Object?>{},
    );
    expect(unknown.ok, isFalse);
    expect(unknown.code, 'action_unknown');

    dispatcher.dispose();
    expect(engine.disposed, isTrue);
    final afterDispose = await dispatcher.dispatch(
      'calc',
      const <String, Object?>{},
    );
    expect(afterDispose.code, 'disposed');
  });

  test('插件存储按插件隔离并持久化', () async {
    final data = Directory.systemTemp.createTempSync('dobuilder_storage');
    addTearDown(() {
      if (data.existsSync()) {
        data.deleteSync(recursive: true);
      }
    });
    final first = PluginStorage(dataDirectory: data, pluginId: 'a');
    await first.set('answer', 42);
    await first.set('name', '插件');
    expect(await first.get('answer'), 42);
    expect(await first.get('missing'), isNull);

    final reloaded = PluginStorage(dataDirectory: data, pluginId: 'a');
    expect(await reloaded.get('name'), '插件');
    await reloaded.remove('answer');
    expect(await reloaded.get('answer'), isNull);

    final other = PluginStorage(dataDirectory: data, pluginId: 'b');
    expect(await other.get('name'), isNull);
  });

  test('QuickJS 脚本动作能调用宿主动作并返回 state', () async {
    final data = Directory.systemTemp.createTempSync('dobuilder_script');
    addTearDown(() {
      if (data.existsSync()) {
        data.deleteSync(recursive: true);
      }
    });
    final host = _FakeHostDispatcher();
    final engine = QuickJsPluginScriptEngine(
      PluginScriptConfig(
        pluginId: 'com.example.script',
        source: r'''
globalThis.pluginActions = {
  async calc(params) {
    const result = await plugin.call('host.echo', { x: params.x });
    return { state: { echo: result.state.echo } };
  }
};
''',
        hostActions: <String>{'host.echo'},
        permissions: const <String>{},
        dataDirectory: data,
        hostDispatcher: host,
      ),
    );
    if (!engine.isAvailable) {
      // CI 没有 QuickJS 原生库时跳过真实执行；调度层仍由上一条测试覆盖。
      engine.dispose();
      return;
    }
    try {
      final result = await engine.invoke('calc', <String, Object?>{'x': 7});
      expect(result.ok, isTrue, reason: result.message);
      expect(result.state['echo'], 7);
      expect(host.calls, <String>['host.echo']);
    } finally {
      engine.dispose();
    }
  });

  test('QuickJS 脚本按 manifest.vision.dependsOn 读取千里眼观测点', () async {
    final data = Directory.systemTemp.createTempSync('dobuilder_script_vision');
    addTearDown(() {
      if (data.existsSync()) {
        data.deleteSync(recursive: true);
      }
    });
    final requests = <String>[];
    final engine = QuickJsPluginScriptEngine(
      PluginScriptConfig(
        pluginId: 'com.example.script_vision',
        source: r'''
globalThis.pluginActions = {
  async read(params) {
    const payload = await plugin.vision.get('builtin.workday.calendar', {
      refresh: params.refresh === true
    });
    return { state: { title: payload.title, version: payload.data.version } };
  },
  async readUndeclared() {
    try {
      await plugin.vision.get('builtin.other');
      return { state: { blocked: false } };
    } catch (error) {
      return { state: { blocked: true } };
    }
  }
};
''',
        hostActions: const <String>{},
        permissions: const <String>{},
        visionDependsOn: const <String>{'builtin.workday.calendar'},
        visionReader: (pointId, refresh) async {
          requests.add('$pointId:$refresh');
          return <String, Object?>{
            'pointId': pointId,
            'title': '法定工作日',
            'data': <String, Object?>{'version': '2026-2027'},
          };
        },
        dataDirectory: data,
        hostDispatcher: _FakeHostDispatcher(),
      ),
    );
    if (!engine.isAvailable) {
      engine.dispose();
      return;
    }
    try {
      final result = await engine.invoke('read', <String, Object?>{
        'refresh': true,
      });
      expect(result.ok, isTrue, reason: result.message);
      expect(result.state['title'], '法定工作日');
      expect(result.state['version'], '2026-2027');
      expect(requests, <String>['builtin.workday.calendar:true']);

      final blocked = await engine.invoke(
        'readUndeclared',
        const <String, Object?>{},
      );
      expect(blocked.ok, isTrue, reason: blocked.message);
      expect(blocked.state['blocked'], isTrue);
      expect(requests, hasLength(1));
    } finally {
      engine.dispose();
    }
  });

  test('QuickJS 脚本 UI 返回组件树，非法树会被拒绝', () async {
    final data = Directory.systemTemp.createTempSync('dobuilder_script_ui');
    addTearDown(() {
      if (data.existsSync()) {
        data.deleteSync(recursive: true);
      }
    });
    final engine = QuickJsPluginScriptEngine(
      PluginScriptConfig(
        pluginId: 'com.example.script_ui',
        source: r'''
globalThis.pluginUi = {
  title: '脚本页面',
  onLoad(ctx) {
    return { form: { keyword: 'hello' } };
  },
  render(ctx) {
    const count = ctx.state.count || 0;
    return ui.column({ gap: 'md' }, [
      ui.text({ text: '计数 ' + count }),
      ui.button({
        label: '加一',
        onTap: ui.action('host.echo', { x: count })
      })
    ]);
  }
};
''',
        hostActions: <String>{'host.echo'},
        permissions: const <String>{},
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
        const PluginUiRenderRequest(pluginId: 'com.example.script_ui'),
      );
      expect(loaded?.form['keyword'], 'hello');

      final result = await engine.render(
        const PluginUiRenderRequest(
          pluginId: 'com.example.script_ui',
          state: <String, Object?>{'count': 2},
        ),
      );
      expect(result.ok, isTrue, reason: result.message);
      expect(result.title, '脚本页面');
      expect(result.root!.type, 'column');
      expect(result.root!.children.first.props['text'], '计数 2');
    } finally {
      engine.dispose();
    }

    final bad = QuickJsPluginScriptEngine(
      PluginScriptConfig(
        pluginId: 'com.example.script_bad',
        source: r'''
globalThis.pluginUi = {
  render() { return { type: 'not_a_component' }; }
};
''',
        hostActions: const <String>{},
        permissions: const <String>{},
        dataDirectory: data,
        hostDispatcher: _FakeHostDispatcher(),
      ),
    );
    if (!bad.isAvailable) {
      bad.dispose();
      return;
    }
    try {
      final result = await bad.render(
        const PluginUiRenderRequest(pluginId: 'com.example.script_bad'),
      );
      expect(result.ok, isFalse);
      expect(result.message, contains('未知组件'));
    } finally {
      bad.dispose();
    }
  });

  test('QuickJS 脚本错误消息带出源码行号', () async {
    final data = Directory.systemTemp.createTempSync('dobuilder_script_line');
    addTearDown(() {
      if (data.existsSync()) {
        data.deleteSync(recursive: true);
      }
    });
    final engine = QuickJsPluginScriptEngine(
      PluginScriptConfig(
        pluginId: 'com.example.script_line',
        source: r'''
function boom() {
  throw new Error('炸了');
}
globalThis.actions = {
  boom() { boom(); }
};
''',
        hostActions: const <String>{},
        permissions: const <String>{},
        dataDirectory: data,
        hostDispatcher: _FakeHostDispatcher(),
      ),
    );
    if (!engine.isAvailable) {
      engine.dispose();
      return;
    }
    try {
      final result = await engine.invoke('boom', const <String, Object?>{});
      expect(result.ok, isFalse);
      expect(result.message, contains('炸了'));
      expect(result.message, matches(RegExp(r'main\.js:\d+:\d+')));
    } finally {
      engine.dispose();
    }
  });

  test('QuickJS 热重载重建上下文', () async {
    final data = Directory.systemTemp.createTempSync('dobuilder_script_reload');
    addTearDown(() {
      if (data.existsSync()) {
        data.deleteSync(recursive: true);
      }
    });
    final engine = QuickJsPluginScriptEngine(
      PluginScriptConfig(
        pluginId: 'com.example.script_reload',
        source: r'''
globalThis.actions = {
  bump() {
    globalThis.count = (globalThis.count || 0) + 1;
    return { state: { count: globalThis.count } };
  }
};
''',
        hostActions: const <String>{},
        permissions: const <String>{},
        dataDirectory: data,
        hostDispatcher: _FakeHostDispatcher(),
      ),
    );
    if (!engine.isAvailable) {
      engine.dispose();
      return;
    }
    try {
      final first = await engine.invoke('bump', const <String, Object?>{});
      expect(first.state['count'], 1);
      final second = await engine.invoke('bump', const <String, Object?>{});
      expect(second.state['count'], 2);

      await engine.reload();
      final after = await engine.invoke('bump', const <String, Object?>{});
      expect(after.ok, isTrue);
      expect(after.state['count'], 1, reason: '热重载后全局状态应重置');
    } finally {
      engine.dispose();
    }
  });

  test('QuickJS 脚本按 network 白名单访问网络', () async {
    final data = Directory.systemTemp.createTempSync('dobuilder_script_http');
    addTearDown(() {
      if (data.existsSync()) {
        data.deleteSync(recursive: true);
      }
    });
    final requested = <Uri>[];
    final engine = QuickJsPluginScriptEngine(
      PluginScriptConfig(
        pluginId: 'com.example.script',
        source: r'''
globalThis.pluginActions = {
  async fetch(params) {
    const result = await plugin.network.get('https://api.example.com/ping');
    return { state: { status: result.status, body: result.body } };
  }
};
''',
        hostActions: const <String>{},
        permissions: const <String>{'network'},
        networkHosts: const <String>['api.example.com'],
        dataDirectory: data,
        hostDispatcher: _FakeHostDispatcher(),
        httpFetcher: (uri, headers, timeout) async {
          requested.add(uri);
          return const PluginHttpResponse(
            statusCode: 200,
            headers: <String, String>{'content-type': 'text/plain'},
            body: 'pong',
          );
        },
      ),
    );
    if (!engine.isAvailable) {
      engine.dispose();
      return;
    }
    try {
      final result = await engine.invoke('fetch', const <String, Object?>{});
      expect(result.ok, isTrue, reason: result.message);
      expect(result.state['status'], 200);
      expect(result.state['body'], 'pong');
      expect(requested.single.host, 'api.example.com');
    } finally {
      engine.dispose();
    }
  });

  test('QuickJS 脚本不能访问白名单外的网络', () async {
    final data = Directory.systemTemp.createTempSync('dobuilder_script_http2');
    addTearDown(() {
      if (data.existsSync()) {
        data.deleteSync(recursive: true);
      }
    });
    var called = false;
    final engine = QuickJsPluginScriptEngine(
      PluginScriptConfig(
        pluginId: 'com.example.script',
        source: r'''
globalThis.pluginActions = {
  async fetch(params) {
    await plugin.network.get('https://evil.example.net/');
    return {};
  }
};
''',
        hostActions: const <String>{},
        permissions: const <String>{'network'},
        networkHosts: const <String>['api.example.com'],
        dataDirectory: data,
        hostDispatcher: _FakeHostDispatcher(),
        httpFetcher: (uri, headers, timeout) async {
          called = true;
          return const PluginHttpResponse(
            statusCode: 200,
            headers: <String, String>{},
            body: '',
          );
        },
      ),
    );
    if (!engine.isAvailable) {
      engine.dispose();
      return;
    }
    try {
      final result = await engine.invoke('fetch', const <String, Object?>{});
      expect(result.ok, isFalse);
      expect(result.message, contains('network_host_not_allowed'));
      expect(called, isFalse);
    } finally {
      engine.dispose();
    }
  });

  test('QuickJS 脚本按 notifications 权限触发通知', () async {
    final data = Directory.systemTemp.createTempSync('dobuilder_script_notify');
    addTearDown(() {
      if (data.existsSync()) {
        data.deleteSync(recursive: true);
      }
    });
    final notified = <String>[];
    final engine = QuickJsPluginScriptEngine(
      PluginScriptConfig(
        pluginId: 'com.example.script',
        source: r'''
globalThis.pluginActions = {
  async ping(params) {
    await plugin.notify('标题', '正文');
    return {};
  }
};
''',
        hostActions: const <String>{},
        permissions: const <String>{'notifications'},
        dataDirectory: data,
        hostDispatcher: _FakeHostDispatcher(),
        notifier: (pluginId, title, body) async {
          notified.add('$pluginId:$title:$body');
        },
      ),
    );
    if (!engine.isAvailable) {
      engine.dispose();
      return;
    }
    try {
      final result = await engine.invoke('ping', const <String, Object?>{});
      expect(result.ok, isTrue, reason: result.message);
      expect(notified, <String>['com.example.script:标题:正文']);
    } finally {
      engine.dispose();
    }
  });

  test('QuickJS 脚本不能触发未授权的通知', () async {
    final data = Directory.systemTemp.createTempSync(
      'dobuilder_script_notify2',
    );
    addTearDown(() {
      if (data.existsSync()) {
        data.deleteSync(recursive: true);
      }
    });
    final engine = QuickJsPluginScriptEngine(
      PluginScriptConfig(
        pluginId: 'com.example.script',
        source: r'''
globalThis.pluginActions = {
  async ping(params) {
    await plugin.notify('标题', '正文');
    return {};
  }
};
''',
        hostActions: const <String>{},
        permissions: const <String>{},
        dataDirectory: data,
        hostDispatcher: _FakeHostDispatcher(),
      ),
    );
    if (!engine.isAvailable) {
      engine.dispose();
      return;
    }
    try {
      final result = await engine.invoke('ping', const <String, Object?>{});
      expect(result.ok, isFalse);
      expect(result.message, contains('notifications'));
    } finally {
      engine.dispose();
    }
  });

  test('QuickJS 脚本通过 plugin.report 上报进度并感知取消', () async {
    final data = Directory.systemTemp.createTempSync('dobuilder_script_report');
    addTearDown(() {
      if (data.existsSync()) {
        data.deleteSync(recursive: true);
      }
    });
    final dispatcher = _FakeHostDispatcher();
    final engine = QuickJsPluginScriptEngine(
      PluginScriptConfig(
        pluginId: 'com.example.script',
        source: r'''
globalThis.pluginActions = {
  async scan(params) {
    await plugin.report({ state: { done: 1 }, toast: '扫描中' });
    var cancelled = await plugin.cancelled();
    await plugin.call('host.echo', { x: cancelled });
    return { state: { done: 2, cancelled: cancelled } };
  }
};
''',
        hostActions: const <String>{'host.echo'},
        permissions: const <String>{},
        dataDirectory: data,
        hostDispatcher: dispatcher,
      ),
    );
    if (!engine.isAvailable) {
      engine.dispose();
      return;
    }
    try {
      final received = <PluginActionProgress>[];
      final reporter = PluginActionReporter(
        action: 'scan',
        onProgress: received.add,
      );
      final result = await engine.invoke(
        'scan',
        const <String, Object?>{},
        reporter: reporter,
      );
      expect(result.ok, isTrue, reason: result.message);
      expect(received.single.state['done'], 1);
      expect(received.single.toast, '扫描中');
      expect(dispatcher.reporters.single, same(reporter));
      expect(result.state['cancelled'], isFalse);

      final cancelledReporter = PluginActionReporter(action: 'scan')..cancel();
      final cancelled = await engine.invoke(
        'scan',
        const <String, Object?>{},
        reporter: cancelledReporter,
      );
      expect(cancelled.ok, isTrue, reason: cancelled.message);
      expect(cancelled.state['cancelled'], isTrue);
      expect(dispatcher.reporters.last, same(cancelledReporter));
    } finally {
      engine.dispose();
    }
  });

  test('QuickJS 脚本不能调用未声明权限的存储', () async {
    final data = Directory.systemTemp.createTempSync('dobuilder_script_perm');
    addTearDown(() {
      if (data.existsSync()) {
        data.deleteSync(recursive: true);
      }
    });
    final engine = QuickJsPluginScriptEngine(
      PluginScriptConfig(
        pluginId: 'com.example.script',
        source: r'''
globalThis.pluginActions = {
  async write(params) {
    await plugin.storage.set('key', 'value');
    return {};
  }
};
''',
        hostActions: const <String>{},
        permissions: const <String>{},
        dataDirectory: data,
        hostDispatcher: _FakeHostDispatcher(),
      ),
    );
    if (!engine.isAvailable) {
      engine.dispose();
      return;
    }
    try {
      final result = await engine.invoke('write', const <String, Object?>{});
      expect(result.ok, isFalse);
      expect(result.message, contains('storage'));
    } finally {
      engine.dispose();
    }
  });

  test('音乐键盘包脚本能渲染 keyGrid 与曲目界面', () async {
    final data = Directory.systemTemp.createTempSync('dobuilder_keyboard_ui');
    addTearDown(() {
      if (data.existsSync()) {
        data.deleteSync(recursive: true);
      }
    });
    final source = File(
      '$pluginSourceRoot/com.dobuilder.keyboard_music/main.js',
    ).readAsStringSync();
    final engine = QuickJsPluginScriptEngine(
      PluginScriptConfig(
        pluginId: 'com.dobuilder.keyboard_music',
        source: source,
        hostActions: const <String>{
          'native.start',
          'native.call',
          'native.stop',
          'native.status',
          'audio.sequence.play',
          'audio.sequence.stop',
        },
        scriptActions: const <String>{
          'start_capture',
          'stop_capture',
          'handle_native_status',
          'diagnostics',
          'apply_style',
          'apply_volume',
          'play_song',
          'stop_song',
        },
        permissions: const <String>{'native', 'input.keyboard', 'audio.output'},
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
        const PluginUiRenderRequest(pluginId: 'com.dobuilder.keyboard_music'),
      );
      expect(loaded, isNotNull);
      expect(loaded!.form['song'], 'scale');

      final result = await engine.render(
        PluginUiRenderRequest(
          pluginId: 'com.dobuilder.keyboard_music',
          state: loaded.state,
          form: loaded.form,
        ),
      );
      expect(result.ok, isTrue, reason: result.message);
      expect(result.root, isNotNull);
      final types = <String>{};
      void walk(PluginUiNode node) {
        types.add(node.type);
        for (final child in node.children) {
          walk(child);
        }
      }

      walk(result.root!);
      expect(types, contains('keyGrid'));
      expect(types, contains('select'));
    } finally {
      engine.dispose();
    }
  });
}
