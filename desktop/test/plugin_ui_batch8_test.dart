import 'package:lgroup_plugin_engine/lgroup_plugin_engine.dart';
import 'package:lgroup_app_kit/widgets/plugin_ui/plugin_page_host.dart';
import 'package:lgroup_app_kit/widgets/plugin_ui/plugin_ui_controller.dart';
import 'package:lgroup_plugin_core/plugin_core.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _FakeDispatcher implements PluginActionDispatcher {
  @override
  Future<PluginActionResult> dispatch(
    String action,
    Map<String, Object?> params, {
    PluginActionReporter? reporter,
  }) async => const PluginActionResult();
}

PluginUiDocument _document(Map<String, Object?> root) {
  final result = parsePluginUiDocument(<String, Object?>{
    'schemaVersion': 1,
    'root': root,
  });
  expect(result.value, isNotNull, reason: result.issues.join('\n'));
  return result.value!;
}

void main() {
  testWidgets('heroTag 包裹 Hero 并支持绑定', (tester) async {
    final document = _document(<String, Object?>{
      'type': 'column',
      'children': <Object?>[
        <String, Object?>{
          'type': 'text',
          'text': '封面',
          'heroTag': 'cover',
        },
        <String, Object?>{
          'type': 'text',
          'text': '详情',
          'heroTag': <String, Object?>{'bind': 'state.tag'},
        },
      ],
    });
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: PluginPageHost(
            pluginId: 'test',
            document: document,
            dispatcher: _FakeDispatcher(),
            initialState: const <String, Object?>{'tag': 'detail-cover'},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final heroes = tester.widgetList<Hero>(find.byType(Hero)).toList();
    expect(heroes.map((hero) => hero.tag), contains('cover'));
    expect(heroes.map((hero) => hero.tag), contains('detail-cover'));
  });

  testWidgets('tabs 切换使用 AnimatedSwitcher 过渡', (tester) async {
    final document = _document(<String, Object?>{
      'type': 'tabs',
      'children': <Object?>[
        <String, Object?>{
          'type': 'tab',
          'label': '第一页',
          'children': <Object?>[
            <String, Object?>{'type': 'text', 'text': '内容 A'},
          ],
        },
        <String, Object?>{
          'type': 'tab',
          'label': '第二页',
          'children': <Object?>[
            <String, Object?>{'type': 'text', 'text': '内容 B'},
          ],
        },
      ],
    });
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: PluginPageHost(
            pluginId: 'test',
            document: document,
            dispatcher: _FakeDispatcher(),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('内容 A'), findsOneWidget);
    expect(find.byType(AnimatedSwitcher), findsWidgets);
    await tester.tap(find.text('第二页'));
    await tester.pumpAndSettle();
    expect(find.text('内容 B'), findsOneWidget);
  });

  test('debugSnapshot 包含 state/form/local 与结构树', () {
    final document = _document(<String, Object?>{
      'type': 'column',
      'children': <Object?>[
        <String, Object?>{
          'type': 'text',
          'text': <String, Object?>{'bind': 'state.name'},
        },
      ],
    });
    final controller = PluginUiController(
      pluginId: 'test',
      document: document,
      dispatcher: _FakeDispatcher(),
      initialState: const <String, Object?>{'name': 'Ada'},
      initialForm: const <String, Object?>{'q': 'x'},
    );
    final snapshot = controller.debugSnapshot();
    expect(snapshot['pluginId'], 'test');
    expect((snapshot['state'] as Map)['name'], 'Ada');
    expect((snapshot['form'] as Map)['q'], 'x');
    expect(snapshot['local'], isA<Map>());
    expect(snapshot['tree'], contains('{bind: state.name}'));
    controller.dispose();
  });
}
