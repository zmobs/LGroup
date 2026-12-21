import 'dart:io';

import 'package:dobuilder_app_kit/services/plugins/plugin_action.dart';
import 'package:dobuilder_app_kit/services/plugins/plugin_session.dart';
import 'package:dobuilder_app_kit/services/plugins/plugin_ui_action_registry.dart';
import 'package:flutter_test/flutter_test.dart';

final class _OpenSessionHandler implements PluginActionHandler {
  @override
  String get id => 'demo.open';

  @override
  Future<PluginActionResult> invoke(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    final value = <String, Object?>{'path': params['path']};
    final handle = context.openSession(
      kind: 'sqlite',
      value: value,
      onDispose: () => value['closed'] = true,
    );
    return PluginActionResult(state: <String, Object?>{'sessionId': handle.id});
  }
}

final class _SessionHandler implements PluginActionHandler {
  _SessionHandler(this.id, this._invoke);

  @override
  final String id;

  final Future<PluginActionResult> Function(
    PluginInvocationContext context,
    Map<String, Object?> params,
  )
  _invoke;

  @override
  Future<PluginActionResult> invoke(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) => _invoke(context, params);
}

void main() {
  test('会话按插件隔离，关闭时释放资源', () async {
    final store = PluginSessionStore();
    var disposed = 0;
    final handle = store.open(
      pluginId: 'com.example.a',
      kind: 'sqlite',
      value: 'db-a',
      onDispose: () => disposed++,
    );

    expect(store.find('com.example.a', handle.id), same(handle));
    expect(store.find('com.example.b', handle.id), isNull);
    expect(
      store.value<String>('com.example.a', handle.id, kind: 'sqlite'),
      'db-a',
    );
    expect(
      store.value<String>('com.example.a', handle.id, kind: 'other'),
      isNull,
    );

    // 其他插件不能关闭不属于自己的会话。
    expect(await store.close('com.example.b', handle.id), isFalse);
    expect(store.countFor('com.example.a'), 1);

    expect(await store.close('com.example.a', handle.id), isTrue);
    expect(disposed, 1);
    expect(store.countFor('com.example.a'), 0);
    expect(await store.close('com.example.a', handle.id), isFalse);
    expect(disposed, 1);
  });

  test('单插件会话数量超过上限时拒绝打开', () async {
    final store = PluginSessionStore(maxSessionsPerPlugin: 2);
    store.open(pluginId: 'com.example.a', kind: 'k', value: 1);
    store.open(pluginId: 'com.example.b', kind: 'k', value: 2);
    store.open(pluginId: 'com.example.a', kind: 'k', value: 3);
    expect(
      () => store.open(pluginId: 'com.example.a', kind: 'k', value: 4),
      throwsA(isA<PluginSessionException>()),
    );
    expect(store.countFor('com.example.a'), 2);
  });

  test('closeAll 只关闭指定插件的会话', () async {
    final store = PluginSessionStore();
    final closed = <String>[];
    store.open(
      pluginId: 'com.example.a',
      kind: 'k',
      value: 1,
      onDispose: () => closed.add('a1'),
    );
    store.open(
      pluginId: 'com.example.a',
      kind: 'k',
      value: 2,
      onDispose: () => closed.add('a2'),
    );
    store.open(
      pluginId: 'com.example.b',
      kind: 'k',
      value: 3,
      onDispose: () => closed.add('b1'),
    );
    expect(await store.closeAll('com.example.a'), 2);
    expect(closed, <String>['a1', 'a2']);
    expect(store.countFor('com.example.a'), 0);
    expect(store.countFor('com.example.b'), 1);
    await store.dispose();
    expect(closed, <String>['a1', 'a2', 'b1']);
    expect(
      () => store.open(pluginId: 'com.example.b', kind: 'k', value: 4),
      throwsA(isA<PluginSessionException>()),
    );
  });

  test('宿主动作通过 context 打开、读取、关闭会话', () async {
    final registry = PluginUiActionRegistry(
      handlers: <PluginActionHandler>[
        _OpenSessionHandler(),
        _SessionHandler('demo.read', (context, params) async {
          final id = params['sessionId']! as String;
          final handle = context.findSession(id);
          if (handle == null) {
            return const PluginActionResult.failure('会话不存在');
          }
          final value = context.sessionValue<Map<String, Object?>>(
            id,
            kind: 'sqlite',
          );
          return PluginActionResult(
            state: <String, Object?>{'path': value?['path']},
          );
        }),
        _SessionHandler('demo.close', (context, params) async {
          final closed = await context.closeSession(
            params['sessionId']! as String,
          );
          return PluginActionResult(state: <String, Object?>{'closed': closed});
        }),
      ],
    );
    final dispatcher = registry.dispatcherFor(
      pluginId: 'com.example.a',
      dataDirectory: Directory.systemTemp,
    );
    final opened = await dispatcher.dispatch('demo.open', <String, Object?>{
      'path': 'a.db',
    });
    final sessionId = opened.state['sessionId']! as String;
    final read = await dispatcher.dispatch('demo.read', <String, Object?>{
      'sessionId': sessionId,
    });
    expect(read.state['path'], 'a.db');
    final closed = await dispatcher.dispatch('demo.close', <String, Object?>{
      'sessionId': sessionId,
    });
    expect(closed.state['closed'], isTrue);
  });

  test('调度器 dispose 时关闭该插件的全部会话', () async {
    final sessions = PluginSessionStore();
    var disposed = false;
    final registry = PluginUiActionRegistry(
      handlers: <PluginActionHandler>[
        _SessionHandler('demo.noop', (context, params) async {
          context.openSession(
            kind: 'temp',
            value: 1,
            onDispose: () {
              disposed = true;
            },
          );
          return const PluginActionResult();
        }),
      ],
    );
    final dispatcher = registry.dispatcherFor(
      pluginId: 'com.example.a',
      dataDirectory: Directory.systemTemp,
      sessions: sessions,
    );
    await dispatcher.dispatch('demo.noop', const <String, Object?>{});
    expect(sessions.handles, hasLength(1));
    (dispatcher as DisposablePluginActionDispatcher).dispose();
    await Future<void>.delayed(Duration.zero);
    expect(disposed, isTrue);
    expect(sessions.handles, isEmpty);
  });
}
