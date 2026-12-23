import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lgroup_app_kit/services/plugins/plugin_action.dart';
import 'package:lgroup_app_kit/widgets/plugin_ui/plugin_ui_controller.dart';
import 'package:lgroup_app_kit/widgets/plugin_ui/plugin_ui_renderer.dart';
import 'package:lgroup_plugin_core/plugin_core.dart';

class _RecordingDispatcher implements PluginActionDispatcher {
  final List<String> actions = <String>[];
  Map<String, Object?> lastParams = const <String, Object?>{};

  @override
  Future<PluginActionResult> dispatch(
    String action,
    Map<String, Object?> params, {
    PluginActionReporter? reporter,
  }) async {
    actions.add(action);
    lastParams = params;
    return const PluginActionResult();
  }
}

PluginUiDocument _parse(
  Map<String, Object?> root, {
  Set<String> actions = const <String>{'demo.hit', 'demo.save'},
}) {
  final result = parsePluginUiDocument(<String, Object?>{
    'schemaVersion': 1,
    'root': root,
  }, allowedActions: actions);
  expect(result.issues.where((issue) => issue.isError), isEmpty);
  return result.value!;
}

Widget _host(PluginUiController controller, Widget Function() build) {
  return MaterialApp(
    home: Scaffold(
      body: SizedBox(
        width: 640,
        height: 720,
        child: ListenableBuilder(
          listenable: controller,
          builder: (context, _) => build(),
        ),
      ),
    ),
  );
}

void main() {
  group('字符串模板', () {
    late PluginUiController controller;

    setUp(() {
      controller = PluginUiController(
        pluginId: 'demo',
        document: _parse(<String, Object?>{'type': 'text', 'text': '模板'}),
        dispatcher: _RecordingDispatcher(),
        initialState: <String, Object?>{
          'name': 'ada',
          'count': 2,
          'items': <String>['a', 'b'],
          'missing': null,
        },
      );
    });

    tearDown(() => controller.dispose());

    test('整串单占位符保留原始类型', () {
      expect(controller.resolveValue('{{state.count}}'), 2);
      expect(controller.resolveValue('{{state.items}}'), <String>['a', 'b']);
    });

    test('混排与转换函数', () {
      expect(
        controller.resolveValue('x-{{state.name | upper}}-{{state.count}}'),
        'x-ADA-2',
      );
      expect(controller.resolveValue('{{state.items | len}}'), 2);
      expect(controller.resolveValue("{{state.items | join('/')}}"), 'a/b');
      expect(controller.resolveValue("{{state.missing | default('空')}}"), '空');
      expect(controller.resolveValue('{{state.name | trim}}'), 'ada');
      expect(controller.resolveValue('{{state.count | int}}'), 2);
    });

    test('未知路径返回 null，原样文本不受影响', () {
      expect(controller.resolveValue('{{state.nope}}'), isNull);
      expect(controller.resolveValue('普通文字'), '普通文字');
    });
  });

  testWidgets('任意节点可以挂 onTap 并解析 item/state 参数', (tester) async {
    final dispatcher = _RecordingDispatcher();
    final document = _parse(<String, Object?>{
      'type': 'column',
      'children': <Object?>[
        <String, Object?>{
          'type': 'row',
          'onTap': <String, Object?>{
            'action': 'demo.hit',
            'params': <String, Object?>{'id': '{{state.id}}'},
          },
          'children': <Object?>[
            <String, Object?>{'type': 'text', 'text': '点我'},
          ],
        },
      ],
    });
    final controller = PluginUiController(
      pluginId: 'demo',
      document: document,
      dispatcher: dispatcher,
      initialState: const <String, Object?>{'id': '42'},
    );
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      _host(
        controller,
        () => PluginUiRenderer(
          pluginId: 'demo',
          controller: controller,
          node: controller.document.root,
        ),
      ),
    );
    await tester.tap(find.text('点我'));
    await tester.pumpAndSettle();

    expect(dispatcher.actions, contains('demo.hit'));
    expect(dispatcher.lastParams['id'], '42');
  });

  testWidgets('展示属性支持绑定（按钮文案 / 文本字号）', (tester) async {
    final document = _parse(<String, Object?>{
      'type': 'column',
      'children': <Object?>[
        <String, Object?>{
          'type': 'button',
          'label': <String, Object?>{'bind': 'state.actionLabel'},
          'onTap': <String, Object?>{'action': 'demo.hit'},
        },
        <String, Object?>{
          'type': 'text',
          'text': '正文',
          'fontSize': <String, Object?>{'bind': 'state.size'},
        },
      ],
    });
    final controller = PluginUiController(
      pluginId: 'demo',
      document: document,
      dispatcher: _RecordingDispatcher(),
      initialState: const <String, Object?>{'actionLabel': '动态按钮', 'size': 23},
    );
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      _host(
        controller,
        () => PluginUiRenderer(
          pluginId: 'demo',
          controller: controller,
          node: controller.document.root,
        ),
      ),
    );
    expect(find.text('动态按钮'), findsOneWidget);
    final text = tester.widget<Text>(find.text('正文'));
    expect(text.style?.fontSize, 23);
  });

  testWidgets('select 的选项可以来自 state 绑定', (tester) async {
    final document = _parse(<String, Object?>{
      'type': 'select',
      'bind': 'form.pick',
      'label': '选择',
      'options': <String, Object?>{'bind': 'state.options'},
    });
    final controller = PluginUiController(
      pluginId: 'demo',
      document: document,
      dispatcher: _RecordingDispatcher(),
      initialState: const <String, Object?>{
        'options': <Object?>[
          <String, Object?>{'value': 'a', 'label': '选项 A'},
          <String, Object?>{'value': 'b', 'label': '选项 B'},
        ],
      },
      initialForm: const <String, Object?>{'pick': 'b'},
    );
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      _host(
        controller,
        () => PluginUiRenderer(
          pluginId: 'demo',
          controller: controller,
          node: controller.document.root,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('选项 B'), findsOneWidget);
  });

  testWidgets('transition 对象形式决定时长与曲线', (tester) async {
    final document = _parse(<String, Object?>{
      'type': 'text',
      'text': '内容',
      'transition': <String, Object?>{
        'type': 'slide',
        'durationMs': 300,
        'curve': 'linear',
        'offset': 0.2,
        'direction': 'left',
      },
    });
    final controller = PluginUiController(
      pluginId: 'demo',
      document: document,
      dispatcher: _RecordingDispatcher(),
    );
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      _host(
        controller,
        () => PluginUiRenderer(
          pluginId: 'demo',
          controller: controller,
          node: controller.document.root,
        ),
      ),
    );
    final switcher = tester.widget<AnimatedSwitcher>(
      find.byType(AnimatedSwitcher),
    );
    expect(switcher.duration, const Duration(milliseconds: 300));
    expect(switcher.switchInCurve, Curves.linear);
  });

  testWidgets('列表增删有过渡：删除时旧行先淡出再移除', (tester) async {
    final document = _parse(<String, Object?>{
      'type': 'list',
      'items': <String, Object?>{'bind': 'state.rows'},
      'keyField': 'id',
      'item': <String, Object?>{
        'type': 'text',
        'text': <String, Object?>{'bind': 'item.title'},
      },
    });
    final controller = PluginUiController(
      pluginId: 'demo',
      document: document,
      dispatcher: _RecordingDispatcher(),
      initialState: const <String, Object?>{
        'rows': <Object?>[
          <String, Object?>{'id': 'a', 'title': '第一行'},
        ],
      },
    );
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      _host(
        controller,
        () => PluginUiRenderer(
          pluginId: 'demo',
          controller: controller,
          node: controller.document.root,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('第一行'), findsOneWidget);

    controller.state['rows'] = <Object?>[
      <String, Object?>{'id': 'a', 'title': '第一行'},
      <String, Object?>{'id': 'b', 'title': '第二行'},
    ];
    controller.notifyStateChanged();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    expect(find.text('第二行'), findsOneWidget);

    controller.state['rows'] = <Object?>[
      <String, Object?>{'id': 'b', 'title': '第二行'},
    ];
    controller.notifyStateChanged();
    await tester.pump();
    // 反向动画期间旧行仍在树上，高度逐步收起。
    await tester.pump(const Duration(milliseconds: 60));
    expect(find.text('第一行'), findsOneWidget);
    await tester.pumpAndSettle();
    expect(find.text('第一行'), findsNothing);
    expect(find.text('第二行'), findsOneWidget);
  });
}
