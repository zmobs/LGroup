import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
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
    'title': '测试插件页',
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
        <String, Object?>{
          'type': 'text',
          'text': '最小宽',
          'visibleIf': <String, Object?>{'path': 'env.minWidth', 'gte': 360},
        },
        <String, Object?>{
          'type': 'text',
          'text': '最小高',
          'visibleIf': <String, Object?>{'path': 'env.minHeight', 'gte': 480},
        },
        <String, Object?>{
          'type': 'text',
          'text': 'xs 视窗',
          'visibleIf': <String, Object?>{
            'path': 'env.viewportClass',
            'equals': 'xs',
          },
        },
        <String, Object?>{
          'type': 'text',
          'text': '有效宽度不低于 360',
          'visibleIf': <String, Object?>{'path': 'env.width', 'gte': 360},
        },
      ],
    },
  });
  expect(result.value, isNotNull, reason: result.issues.join('\n'));
  return result.value!;
}

Widget _host(
  double width, {
  double height = 500,
  VoidCallback? onClose,
  VoidCallback? onReload,
  bool useBackArrow = true,
}) => MaterialApp(
  home: Scaffold(
    body: Align(
      alignment: Alignment.topLeft,
      child: SizedBox(
        width: width,
        height: height,
        child: PluginPageHost(
          pluginId: 'test.pane',
          document: _document(),
          dispatcher: _FakeDispatcher(),
          onClose: onClose,
          onReload: onReload == null ? null : (_) => onReload(),
          useBackArrow: useBackArrow,
          autoLoad: onReload == null ? false : true,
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
    expect(find.text('最小宽'), findsOneWidget);
    expect(find.text('最小高'), findsOneWidget);
    expect(find.text('xs 视窗'), findsOneWidget);

    await tester.pumpWidget(_host(600));
    await tester.pumpAndSettle();
    expect(find.text('主屏'), findsOneWidget);

    await tester.pumpWidget(_host(820));
    await tester.pumpAndSettle();
    expect(find.text('宽屏'), findsOneWidget);
  });

  testWidgets('低于最小视窗时横向滚动兜底且 env 仍按 360 下发', (tester) async {
    await tester.pumpWidget(_host(200));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('有效宽度不低于 360'), findsOneWidget);
    expect(
      find.byWidgetPredicate(
        (widget) =>
            widget is SingleChildScrollView &&
            widget.scrollDirection == Axis.horizontal,
      ),
      findsOneWidget,
    );
  });

  testWidgets('主页面头部固定返回与重新加载，Esc 等价返回', (tester) async {
    var closeCalls = 0;
    var reloadCalls = 0;
    await tester.pumpWidget(
      _host(
        600,
        onClose: () => closeCalls += 1,
        onReload: () => reloadCalls += 1,
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byTooltip('返回'), findsOneWidget);
    expect(find.byTooltip('重新加载'), findsOneWidget);
    expect(find.byTooltip('关闭'), findsNothing);

    await tester.tap(find.byTooltip('重新加载'));
    await tester.pumpAndSettle();
    expect(reloadCalls, 1);

    await tester.tap(find.byTooltip('返回'));
    await tester.pumpAndSettle();
    expect(closeCalls, 1);

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(closeCalls, 2);
  });

  testWidgets('对话框宿主保留右上角关闭按钮', (tester) async {
    var closeCalls = 0;
    await tester.pumpWidget(
      _host(600, onClose: () => closeCalls += 1, useBackArrow: false),
    );
    await tester.pumpAndSettle();
    expect(find.byTooltip('关闭'), findsOneWidget);
    expect(find.byTooltip('返回'), findsNothing);
    await tester.tap(find.byTooltip('关闭'));
    await tester.pumpAndSettle();
    expect(closeCalls, 1);
  });
}
