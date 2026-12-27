import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lgroup_app_kit/services/plugins/plugin_action.dart';
import 'package:lgroup_app_kit/widgets/plugin_ui/plugin_page_host.dart';
import 'package:lgroup_plugin_core/plugin_core.dart';

class _FakeDispatcher implements PluginActionDispatcher {
  @override
  Future<PluginActionResult> dispatch(
    String action,
    Map<String, Object?> params, {
    PluginActionReporter? reporter,
  }) async => const PluginActionResult();
}

PluginUiDocument _document() {
  final result = parsePluginUiDocument(<String, Object?>{
    'schemaVersion': 1,
    'root': <String, Object?>{
      'type': 'column',
      'children': <Object?>[
        <String, Object?>{
          'type': 'text',
          'text': '窄栏',
          'visibleIf': <String, Object?>{
            'path': 'env.layoutClass',
            'equals': 'compact',
          },
        },
        <String, Object?>{
          'type': 'text',
          'text': '主屏',
          'visibleIf': <String, Object?>{
            'path': 'env.layoutClass',
            'equals': 'medium',
          },
        },
        <String, Object?>{
          'type': 'text',
          'text': '宽屏',
          'visibleIf': <String, Object?>{
            'path': 'env.layoutClass',
            'equals': 'expanded',
          },
        },
      ],
    },
  });
  expect(result.value, isNotNull, reason: result.issues.join('\n'));
  return result.value!;
}

Widget _host(double width) => MaterialApp(
  home: Scaffold(
    body: Align(
      alignment: Alignment.topLeft,
      child: SizedBox(
        width: width,
        height: 500,
        child: PluginPageHost(
          pluginId: 'test.pane',
          document: _document(),
          dispatcher: _FakeDispatcher(),
        ),
      ),
    ),
  ),
);

void main() {
  testWidgets('PluginPageHost 按分栏宽度注入 env.layoutClass 并随尺寸切换', (tester) async {
    await tester.pumpWidget(_host(380));
    await tester.pumpAndSettle();
    expect(find.text('窄栏'), findsOneWidget);
    expect(find.text('主屏'), findsNothing);

    await tester.pumpWidget(_host(600));
    await tester.pumpAndSettle();
    expect(find.text('主屏'), findsOneWidget);

    await tester.pumpWidget(_host(820));
    await tester.pumpAndSettle();
    expect(find.text('宽屏'), findsOneWidget);
  });
}
