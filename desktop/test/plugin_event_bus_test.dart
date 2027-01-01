import 'dart:async';
import 'dart:io';

import 'package:lgroup_plugin_engine/lgroup_plugin_engine.dart';
import 'package:lgroup_app_kit/widgets/plugin_ui/plugin_page_host.dart';
import 'package:lgroup_app_kit/widgets/plugin_ui/plugin_ui_controller.dart';
import 'package:lgroup_plugin_core/plugin_core.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _FakeDispatcher implements PluginActionDispatcher {
  final List<({String action, Map<String, Object?> params})> calls =
      <({String action, Map<String, Object?> params})>[];
  final Map<String, PluginActionResult Function(Map<String, Object?>)>
  handlers = <String, PluginActionResult Function(Map<String, Object?>)>{};

  @override
  Future<PluginActionResult> dispatch(
    String action,
    Map<String, Object?> params, {
    PluginActionReporter? reporter,
  }) async {
    calls.add((action: action, params: params));
    final handler = handlers[action];
    return handler == null ? const PluginActionResult() : handler(params);
  }
}

PluginUiDocument _document({
  List<Object?>? subscriptions,
  Map<String, Object?>? onLoad,
}) {
  final result = parsePluginUiDocument(
    <String, Object?>{
      'schemaVersion': 1,
      'onLoad': ?onLoad,
      'subscriptions': ?subscriptions,
      'root': <String, Object?>{
        'type': 'column',
        'children': <Object?>[
          <String, Object?>{
            'type': 'text',
            'text': <String, Object?>{
              'bind': 'state.events.reminder.data.title',
            },
          },
          <String, Object?>{
            'type': 'text',
            'text': <String, Object?>{'bind': 'state.eventCount'},
          },
        ],
      },
    },
    allowedActions: <String>{'demo.handle', 'demo.load'},
  );
  expect(result.value, isNotNull, reason: result.issues.join('\n'));
  return result.value!;
}

void main() {
  group('PluginEventBus', () {
    test('订阅后能收到宿主推送的事件', () async {
      final bus = PluginEventBus();
      bus.declare('demo.source');
      final received = <PluginEvent>[];
      final subscription = bus.subscribe(
        pluginId: 'com.demo',
        sourceId: 'demo.source',
      );
      expect(subscription, isNotNull);
      final done = Completer<void>();
      subscription!.events.listen((event) {
        received.add(event);
        if (!done.isCompleted) {
          done.complete();
        }
      });
      bus.publish(
        'demo.source',
        name: 'ping',
        payload: <String, Object?>{'value': 1},
      );
      await done.future;
      expect(received.single.name, 'ping');
      expect(received.single.payload['value'], 1);
    });

    test('带频道的订阅只收同频道事件', () async {
      final bus = PluginEventBus();
      bus.declare('demo.source');
      final received = <PluginEvent>[];
      final subscription = bus.subscribe(
        pluginId: 'com.demo',
        sourceId: 'demo.source',
        channel: 'com.demo',
      );
      subscription!.events.listen(received.add);
      bus.publish('demo.source', name: 'x', channel: 'com.other');
      bus.publish('demo.source', name: 'y', channel: 'com.demo');
      await Future<void>.delayed(Duration.zero);
      expect(received.map((event) => event.name), <String>['y']);
    });

    test('不能订阅其他插件的频道', () {
      final bus = PluginEventBus();
      bus.declare(PluginEventBus.browserSessionSourceId);
      expect(
        bus.subscribe(
          pluginId: 'com.demo',
          sourceId: PluginEventBus.browserSessionSourceId,
          channel: 'com.other',
        ),
        isNull,
      );
    });

    test('事件源未知时订阅失败', () {
      final bus = PluginEventBus();
      expect(
        bus.subscribe(pluginId: 'com.demo', sourceId: 'missing.source'),
        isNull,
      );
    });

    test('取消订阅后不再收到事件', () async {
      final bus = PluginEventBus();
      bus.declare('demo.source');
      final received = <PluginEvent>[];
      final subscription = bus.subscribe(
        pluginId: 'com.demo',
        sourceId: 'demo.source',
      );
      subscription!.events.listen(received.add);
      subscription.cancel();
      expect(subscription.isCancelled, isTrue);
      expect(bus.subscriptionCount, 0);
      bus.publish('demo.source', name: 'ping');
      await Future<void>.delayed(Duration.zero);
      expect(received, isEmpty);
    });

    test('宿主注册的外部事件流会转发给订阅方', () async {
      final bus = PluginEventBus();
      final controller = StreamController<PluginEvent>();
      addTearDown(controller.close);
      bus.register(_StreamEventSource(controller.stream));
      final received = <PluginEvent>[];
      bus
          .subscribe(pluginId: 'com.demo', sourceId: 'demo.stream')
          ?.events
          .listen(received.add);
      controller.add(const PluginEvent(source: 'demo.stream', name: 'hello'));
      await Future<void>.delayed(Duration.zero);
      expect(received.single.name, 'hello');
    });
  });

  group('插件页接收宿主事件', () {
    test('事件落到 state.events 并刷新页面', () async {
      final controller = PluginUiController(
        pluginId: 'com.demo',
        document: _document(),
        dispatcher: _FakeDispatcher(),
      );
      await controller.applyEvent(
        const PluginEvent(
          source: 'demo.source',
          name: 'ping',
          payload: <String, Object?>{'title': '提醒内容'},
        ),
        subscriptionId: 'reminder',
      );
      final events = controller.state['events'];
      expect(events, isA<Map<String, Object?>>());
      final envelope = (events as Map<String, Object?>)['reminder'];
      expect(envelope, isA<Map<String, Object?>>());
      expect((envelope as Map<String, Object?>)['name'], 'ping');
      final data = envelope['data'];
      expect((data as Map<String, Object?>)['title'], '提醒内容');
      expect(controller.state['eventCount'], 1);
      expect(
        controller.resolvePath('state.events.reminder.data.title'),
        '提醒内容',
      );
    });

    test('订阅声明了处理动作时，事件会调用该动作', () async {
      final dispatcher = _FakeDispatcher();
      dispatcher.handlers['demo.handle'] = (params) {
        return PluginActionResult(state: <String, Object?>{'handled': true});
      };
      final controller = PluginUiController(
        pluginId: 'com.demo',
        document: _document(),
        dispatcher: dispatcher,
      );
      await controller.applyEvent(
        const PluginEvent(source: 'demo.source', name: 'ping'),
        subscriptionId: 'reminder',
        onEvent: const PluginUiActionRef(action: 'demo.handle'),
      );
      expect(dispatcher.calls.single.action, 'demo.handle');
      expect(
        (dispatcher.calls.single.params['event']
            as Map<String, Object?>)['name'],
        'ping',
      );
      expect(controller.state['handled'], isTrue);
    });

    testWidgets('页面宿主订阅事件源，宿主推送后页面状态更新', (tester) async {
      final bus = PluginEventBus();
      bus.declare('demo.source');
      final dispatcher = _FakeDispatcher();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: PluginPageHost(
              pluginId: 'com.demo',
              document: _document(
                subscriptions: <Object?>[
                  <String, Object?>{'id': 'reminder', 'source': 'demo.source'},
                ],
              ),
              dispatcher: dispatcher,
              events: bus,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      bus.publish(
        'demo.source',
        name: 'ping',
        payload: <String, Object?>{'title': '来自宿主'},
      );
      await tester.pumpAndSettle();

      expect(find.text('来自宿主'), findsOneWidget);
      expect(find.text('1'), findsOneWidget);
    });

    testWidgets('事件源不存在时页面给出提示', (tester) async {
      final bus = PluginEventBus();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: PluginPageHost(
              pluginId: 'com.demo',
              document: _document(
                subscriptions: <Object?>[
                  <String, Object?>{
                    'id': 'reminder',
                    'source': 'missing.source',
                  },
                ],
              ),
              dispatcher: _FakeDispatcher(),
              events: bus,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('事件源'), findsOneWidget);
    });
  });

  group('动作上下文推送事件', () {
    test('宿主动作可以往事件源推事件', () async {
      final bus = PluginEventBus();
      final context = PluginInvocationContext(
        pluginId: 'com.demo',
        dataDirectory: Directory.systemTemp,
        events: bus,
      );
      final received = <PluginEvent>[];
      bus
          .subscribe(pluginId: 'com.demo', sourceId: 'plugin.event')
          ?.events
          .listen(received.add);
      context.publishEvent(
        'refresh',
        payload: <String, Object?>{'from': 'action'},
      );
      await Future<void>.delayed(Duration.zero);
      expect(received.single.name, 'refresh');
      expect(received.single.payload['from'], 'action');
    });
  });
}

class _StreamEventSource implements PluginEventSource {
  _StreamEventSource(this._stream);

  final Stream<PluginEvent> _stream;

  @override
  String get id => 'demo.stream';

  @override
  Stream<PluginEvent> get events => _stream;
}
