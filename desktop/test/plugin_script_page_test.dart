import 'package:lgroup_plugin_engine/lgroup_plugin_engine.dart';
import 'package:lgroup_app_kit/widgets/plugin_ui/plugin_script_page_host.dart';
import 'package:lgroup_app_kit/widgets/plugin_ui/plugin_ui_controller.dart';
import 'package:lgroup_plugin_core/plugin_core.dart';
import 'package:lgroup_plugin_ui_runtime/lgroup_plugin_ui_runtime.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

final class _FakeUiEngine implements PluginUiScriptEngine {
  _FakeUiEngine({this.declaredSubscriptions = const <PluginUiSubscription>[]});

  final List<PluginUiSubscription> declaredSubscriptions;
  int renders = 0;
  int loads = 0;

  @override
  Future<List<PluginUiSubscription>> subscriptions() async =>
      declaredSubscriptions;

  @override
  Future<PluginActionResult?> onLoad(PluginUiRenderRequest request) async {
    loads += 1;
    return const PluginActionResult(
      form: <String, Object?>{'keyword': 'hello'},
    );
  }

  @override
  Future<PluginUiRenderResult> render(PluginUiRenderRequest request) async {
    renders += 1;
    final count = request.state['count'] ?? 0;
    return PluginUiRenderResult(
      title: '脚本页面',
      root: PluginUiNode(
        type: 'column',
        props: const <String, Object?>{'gap': 'md'},
        children: <PluginUiNode>[
          PluginUiNode(
            type: 'text',
            props: <String, Object?>{'text': '计数 $count'},
          ),
          PluginUiNode(
            type: 'button',
            props: <String, Object?>{
              'label': '加一',
              'onTap': <String, Object?>{'action': 'demo.inc'},
            },
          ),
        ],
      ),
    );
  }
}

final class _FakeDispatcher implements PluginActionDispatcher {
  @override
  Future<PluginActionResult> dispatch(
    String action,
    Map<String, Object?> params, {
    PluginActionReporter? reporter,
  }) async {
    return const PluginActionResult(state: <String, Object?>{'count': 1});
  }
}

/// 按 `ctx.meta.page` 返回不同页面的假引擎。
final class _PagedUiEngine implements PluginUiScriptEngine {
  final List<Map<String, Object?>> metas = <Map<String, Object?>>[];

  @override
  Future<PluginUiRenderResult> render(PluginUiRenderRequest request) async {
    metas.add(Map<String, Object?>.of(request.meta));
    final page = request.meta['page'];
    return PluginUiRenderResult(
      root: PluginUiNode(
        type: 'column',
        children: <PluginUiNode>[
          PluginUiNode(
            type: 'text',
            props: <String, Object?>{'text': page == null ? '首页' : '页面:$page'},
          ),
          if (page == null)
            PluginUiNode(
              type: 'button',
              props: <String, Object?>{
                'label': '去详情',
                'onTap': <String, Object?>{
                  'action': 'ui.navigate',
                  'params': <String, Object?>{'page': 'detail'},
                },
              },
            ),
        ],
      ),
    );
  }

  @override
  Future<PluginActionResult?> onLoad(PluginUiRenderRequest request) async =>
      null;

  @override
  Future<List<PluginUiSubscription>> subscriptions() async =>
      const <PluginUiSubscription>[];
}

void main() {
  test('脚本 UI 会话加载后渲染，并在动作后重渲染', () async {
    final engine = _FakeUiEngine();
    final controller = PluginUiController(
      pluginId: 'com.example.script',
      document: const PluginUiDocument(
        schemaVersion: 1,
        root: PluginUiNode(type: 'column'),
      ),
      dispatcher: _FakeDispatcher(),
    );
    addTearDown(controller.dispose);
    final session = PluginScriptUiSession(
      pluginId: 'com.example.script',
      engine: engine,
      env: const <String, Object?>{},
      fallbackTitle: '插件',
    );
    addTearDown(session.dispose);

    session.attach(controller);
    await session.load();
    expect(engine.loads, 1);
    expect(engine.renders, 1);
    expect(controller.form['keyword'], 'hello');
    expect(controller.document.title, '脚本页面');
    expect(controller.document.root.children.first.props['text'], '计数 0');

    await controller.dispatch(const PluginUiActionRef(action: 'demo.inc'));
    expect(engine.renders, 2);
    expect(controller.state['count'], 1);
    expect(controller.document.root.children.first.props['text'], '计数 1');
  });

  test('脚本 UI 订阅宿主事件并刷新 state', () async {
    final bus = PluginEventBus()..declare('test.source');
    final engine = _FakeUiEngine(
      declaredSubscriptions: const <PluginUiSubscription>[
        PluginUiSubscription(
          id: 'status',
          source: 'test.source',
          onEvent: PluginUiActionRef(action: 'demo.event'),
        ),
      ],
    );
    final controller = PluginUiController(
      pluginId: 'com.example.script',
      document: const PluginUiDocument(
        schemaVersion: 1,
        root: PluginUiNode(type: 'column'),
      ),
      dispatcher: _FakeDispatcher(),
    );
    addTearDown(controller.dispose);
    final session = PluginScriptUiSession(
      pluginId: 'com.example.script',
      engine: engine,
      env: const <String, Object?>{},
      fallbackTitle: '插件',
      events: bus,
    );
    addTearDown(session.dispose);

    session.attach(controller);
    await session.load();
    expect(bus.subscriptionCount, 1);

    bus.publish(
      'test.source',
      name: 'changed',
      payload: <String, Object?>{'value': 7},
    );
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);

    expect(controller.state['eventCount'], 1);
    final events = controller.state['events'] as Map<String, Object?>;
    expect(events['status'], isNotNull);
    expect(controller.state['count'], 1);
  });

  test('plugin.reload 走页面的重载回调', () async {
    var reloads = 0;
    final controller = PluginUiController(
      pluginId: 'com.example.script',
      document: const PluginUiDocument(
        schemaVersion: 1,
        root: PluginUiNode(type: 'column'),
      ),
      dispatcher: _FakeDispatcher(),
    );
    addTearDown(controller.dispose);
    controller.onReloadRequested = () {
      reloads += 1;
    };
    await controller.dispatch(
      const PluginUiActionRef(action: pluginReloadActionId),
    );
    expect(reloads, 1);
  });

  test('渲染结果未变化时不替换整页文档', () async {
    final engine = _FakeUiEngine();
    final controller = PluginUiController(
      pluginId: 'com.example.script',
      document: const PluginUiDocument(
        schemaVersion: 1,
        root: PluginUiNode(type: 'column'),
      ),
      dispatcher: _FakeDispatcher(),
    );
    addTearDown(controller.dispose);
    final session = PluginScriptUiSession(
      pluginId: 'com.example.script',
      engine: engine,
      env: const <String, Object?>{},
      fallbackTitle: '插件',
    );
    addTearDown(session.dispose);

    session.attach(controller);
    await session.load();
    final document = controller.document;
    expect(engine.renders, 1);

    await session.reload();
    expect(engine.renders, 2);
    expect(identical(controller.document, document), isTrue);
  });

  test('ui.navigate / ui.back 走会话页面栈', () async {
    final engine = _PagedUiEngine();
    final controller = PluginUiController(
      pluginId: 'com.example.paged',
      document: const PluginUiDocument(
        schemaVersion: 1,
        root: PluginUiNode(type: 'column'),
      ),
      dispatcher: _FakeDispatcher(),
    );
    addTearDown(controller.dispose);
    final session = PluginScriptUiSession(
      pluginId: 'com.example.paged',
      engine: engine,
      env: const <String, Object?>{},
      fallbackTitle: '插件',
    );
    addTearDown(session.dispose);
    session.attach(controller);
    await session.load();

    expect(session.currentPage, isNull);
    expect(session.canGoBack, isFalse);
    expect(engine.metas.last['page'], isNull);

    final dispatcher = session.dispatcherFor(_FakeDispatcher());
    final nav = await dispatcher.dispatch('ui.navigate', <String, Object?>{
      'page': 'detail',
      'params': <String, Object?>{'id': 7},
    });
    expect(nav.ok, isTrue);
    expect(session.currentPage, 'detail');
    expect(session.canGoBack, isTrue);
    expect(engine.metas.last['page'], 'detail');
    expect((engine.metas.last['params'] as Map)['id'], 7);
    expect(controller.document.root.children.first.props['text'], '页面:detail');

    final back = await dispatcher.dispatch(
      'ui.back',
      const <String, Object?>{},
    );
    expect(back.ok, isTrue);
    expect(session.currentPage, isNull);
    expect(session.canGoBack, isFalse);
    expect(controller.document.root.children.first.props['text'], '首页');
  });

  testWidgets('页面内 ui.navigate 按钮经宿主会话切换到下一页', (tester) async {
    final engine = _PagedUiEngine();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: PluginScriptPageHost(
            pluginId: 'com.example.paged',
            fallbackTitle: '插件',
            engine: engine,
            dispatcher: _FakeDispatcher(),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 20));
    expect(find.text('首页'), findsOneWidget);

    await tester.tap(find.text('去详情'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 20));

    expect(find.text('页面:detail'), findsOneWidget);
    expect(engine.metas.last['page'], 'detail');
  });

  testWidgets('脚本页返回箭头先退页面栈，栈空后再退出插件页', (tester) async {
    final engine = _PagedUiEngine();
    var closeCalls = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: PluginScriptPageHost(
            pluginId: 'com.example.paged',
            fallbackTitle: '插件',
            engine: engine,
            dispatcher: _FakeDispatcher(),
            onClose: () => closeCalls += 1,
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 20));
    expect(find.text('首页'), findsOneWidget);
    expect(find.byTooltip('返回'), findsOneWidget);
    expect(find.byTooltip('重新加载'), findsOneWidget);

    await tester.tap(find.text('去详情'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 20));
    expect(find.text('页面:detail'), findsOneWidget);

    await tester.tap(find.byTooltip('返回'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 20));
    expect(find.text('首页'), findsOneWidget);
    expect(closeCalls, 0);

    await tester.tap(find.byTooltip('返回'));
    await tester.pump();
    expect(closeCalls, 1);
  });

  testWidgets('宿主重建引擎与调度器后页面不再持有已关闭的旧实例', (tester) async {
    final oldDispatcher = _DisposableDispatcher();
    Widget build(_FakeUiEngine engine, _DisposableDispatcher dispatcher) {
      return MaterialApp(
        home: Scaffold(
          body: PluginScriptPageHost(
            pluginId: 'com.example.script',
            fallbackTitle: '插件',
            engine: engine,
            dispatcher: dispatcher,
          ),
        ),
      );
    }

    final engineA = _FakeUiEngine();
    await tester.pumpWidget(build(engineA, oldDispatcher));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 20));
    expect(find.text('计数 0'), findsOneWidget);

    // 宿主再次打开同一插件：旧调度器被释放，传入新引擎与新调度器。
    oldDispatcher.dispose();
    final engineB = _FakeUiEngine();
    final newDispatcher = _DisposableDispatcher();
    await tester.pumpWidget(build(engineB, newDispatcher));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 20));
    expect(find.text('计数 0'), findsOneWidget);
    expect(engineB.loads, 1);

    await tester.tap(find.text('加一'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 20));
    expect(find.text('计数 1'), findsOneWidget);
    expect(find.textContaining('插件调度器已关闭'), findsNothing);
    expect(newDispatcher.disposed, isFalse);
  });

  testWidgets('脚本 UI 页面宿主会渲染首屏树', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: PluginScriptPageHost(
            pluginId: 'com.example.script',
            fallbackTitle: '插件',
            engine: _FakeUiEngine(),
            dispatcher: _FakeDispatcher(),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 20));
    expect(find.text('脚本页面'), findsOneWidget);
    expect(find.text('计数 0'), findsOneWidget);
  });

  test('脚本导航包装层保留状态通道、超时与释放能力', () {
    final channel = PluginValueStateChannel('pressed');
    final inner = _ChannelDispatcher(channel);
    final session = PluginScriptUiSession(
      pluginId: 'com.example.script',
      engine: _FakeUiEngine(),
      env: const <String, Object?>{},
      fallbackTitle: '插件',
    );
    addTearDown(session.dispose);
    final wrapped = session.dispatcherFor(inner);
    expect(wrapped, isA<PluginStateChannelProvider>());
    expect(
      (wrapped as PluginStateChannelProvider).channelFor(
        pluginId: 'com.example.script',
        sessionId: 's1',
      ),
      same(channel),
    );
    expect(
      (wrapped as PluginActionTimeoutProvider).timeoutFor('start'),
      const Duration(seconds: 7),
    );
    (wrapped as DisposablePluginActionDispatcher).dispose();
    expect(inner.disposed, isTrue);
  });
}

final class _DisposableDispatcher implements DisposablePluginActionDispatcher {
  bool disposed = false;

  @override
  Future<PluginActionResult> dispatch(
    String action,
    Map<String, Object?> params, {
    PluginActionReporter? reporter,
  }) async {
    if (disposed) {
      return PluginActionResult.failure(
        '插件调度器已关闭',
        code: 'disposed',
      );
    }
    return const PluginActionResult(state: <String, Object?>{'count': 1});
  }

  @override
  void dispose() {
    disposed = true;
  }
}

final class _ChannelDispatcher
    implements
        DisposablePluginActionDispatcher,
        PluginActionTimeoutProvider,
        PluginStateChannelProvider {
  _ChannelDispatcher(this.channel);

  final PluginStateChannel channel;
  bool disposed = false;

  @override
  Future<PluginActionResult> dispatch(
    String action,
    Map<String, Object?> params, {
    PluginActionReporter? reporter,
  }) async {
    return const PluginActionResult();
  }

  @override
  PluginStateChannel? channelFor({
    required String pluginId,
    required String sessionId,
    String field = 'default',
  }) {
    return channel;
  }

  @override
  Duration? timeoutFor(String action) => const Duration(seconds: 7);

  @override
  void dispose() {
    disposed = true;
  }
}
