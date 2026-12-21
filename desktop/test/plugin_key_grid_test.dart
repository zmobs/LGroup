import 'package:dobuilder_app_kit/services/plugins/plugin_action.dart';
import 'package:dobuilder_app_kit/widgets/plugin_ui/plugin_page_host.dart';
import 'package:dobuilder_app_kit/services/plugins/plugin_state_channel.dart';
import 'package:dobuilder_plugin_core/plugin_core.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

final class _FakeDispatcher
    implements PluginActionDispatcher, PluginStateChannelProvider {
  final List<String> calls = <String>[];
  final PluginValueStateChannel channel = PluginValueStateChannel(
    'pressed',
    initialValue: const <String>{},
  );

  @override
  Future<PluginActionResult> dispatch(
    String action,
    Map<String, Object?> params, {
    PluginActionReporter? reporter,
  }) async {
    calls.add(action);
    return const PluginActionResult();
  }

  @override
  PluginStateChannel? channelFor({
    required String pluginId,
    required String sessionId,
    String field = 'default',
  }) {
    if (sessionId == 'capture' && field == 'pressed') {
      return channel;
    }
    return null;
  }
}

Map<String, Object?> _keyGridDoc({Object? lifecycle}) {
  final doc = <String, Object?>{
    'schemaVersion': 1,
    'root': <String, Object?>{
      'type': 'keyGrid',
      'columns': 8,
      'rows': 2,
      'keys': <Object?>[
        <String, Object?>{
          'id': 'C4',
          'label': 'A',
          'x': 0,
          'y': 0,
          'w': 1,
          'h': 2,
          'kind': 'white',
        },
        <String, Object?>{
          'id': 'C#4',
          'label': 'W',
          'x': 0.7,
          'y': 0,
          'w': 0.6,
          'h': 1.2,
          'kind': 'black',
        },
      ],
      'active': <String, Object?>{'session': 'capture', 'field': 'pressed'},
    },
  };
  if (lifecycle != null) {
    doc['lifecycle'] = lifecycle;
  }
  return doc;
}

void main() {
  testWidgets('keyGrid 渲染键位并按状态通道更新高亮', (tester) async {
    final dispatcher = _FakeDispatcher();
    final document = parsePluginUiDocument(_keyGridDoc()).value!;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: PluginPageHost(
            pluginId: 'com.example.keys',
            document: document,
            dispatcher: dispatcher,
            autoLoad: false,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('A'), findsOneWidget);
    expect(
      find.byKey(const ValueKey<String>('plugin:keyGrid:C4:idle')),
      findsOneWidget,
    );

    dispatcher.channel.publish(const <String>{'C4'});
    await tester.pump();

    expect(
      find.byKey(const ValueKey<String>('plugin:keyGrid:C4:pressed')),
      findsOneWidget,
    );
  });

  testWidgets('插件页生命周期触发 show / hide / dispose', (tester) async {
    final dispatcher = _FakeDispatcher();
    final document = parsePluginUiDocument(
      _keyGridDoc(
        lifecycle: <String, Object?>{
          'show': <String, Object?>{'action': 'test.show'},
          'hide': <String, Object?>{'action': 'test.hide'},
          'dispose': <String, Object?>{'action': 'test.dispose'},
        },
      ),
      allowedActions: const <String>{'test.show', 'test.hide', 'test.dispose'},
    ).value!;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: PluginPageHost(
            pluginId: 'com.example.keys',
            document: document,
            dispatcher: dispatcher,
            autoLoad: false,
          ),
        ),
      ),
    );
    await tester.pump();
    expect(dispatcher.calls, contains('test.show'));

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump();
    expect(dispatcher.calls, contains('test.hide'));

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(
      dispatcher.calls.where((action) => action == 'test.show'),
      hasLength(2),
    );

    await tester.pumpWidget(const SizedBox());
    await tester.pump();
    expect(dispatcher.calls, contains('test.dispose'));
  });
}
