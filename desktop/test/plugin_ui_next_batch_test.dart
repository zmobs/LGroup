import 'package:lgroup_plugin_engine/lgroup_plugin_engine.dart';
import 'package:lgroup_app_kit/widgets/plugin_ui/plugin_page_host.dart';
import 'package:lgroup_app_kit/widgets/plugin_ui/plugin_ui_renderer.dart';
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

PluginUiDocument _document(
  Map<String, Object?> root, {
  Map<String, Object?>? onLoad,
}) {
  final result = parsePluginUiDocument(<String, Object?>{
    'schemaVersion': 1,
    'onLoad': ?onLoad,
    'root': root,
  });
  expect(result.value, isNotNull, reason: result.issues.join('\n'));
  return result.value!;
}

Future<void> _pump(
  WidgetTester tester, {
  required PluginUiDocument document,
  required PluginActionDispatcher dispatcher,
  Map<String, Object?> initialState = const <String, Object?>{},
  Map<String, Object?> initialForm = const <String, Object?>{},
}) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: PluginPageHost(
          pluginId: 'test',
          document: document,
          dispatcher: dispatcher,
          initialState: initialState,
          initialForm: initialForm,
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  test('PluginActionResult.fields 兼容 const 构造', () {
    const failure = PluginActionResult.failure(
      '校验失败',
      code: 'invalid',
      fields: <String, String>{'name': '名称已存在'},
    );
    expect(failure.ok, isFalse);
    expect(failure.code, 'invalid');
    expect(failure.fields['name'], '名称已存在');
    const result = PluginActionResult(fields: <String, String>{'a': 'b'});
    expect(result.ok, isTrue);
    expect(result.fields['a'], 'b');
    expect(const PluginActionResult().fields, isEmpty);
  });

  testWidgets('radioGroup 渲染绑定 options、点击写回 form 并触发 onChange', (tester) async {
    final dispatcher = _FakeDispatcher();
    final document = _document(<String, Object?>{
      'type': 'column',
      'children': <Object?>[
        <String, Object?>{
          'type': 'radioGroup',
          'bind': 'form.choice',
          'label': '选项',
          'options': <String, Object?>{'bind': 'state.options'},
          'required': true,
          'onChange': <String, Object?>{
            'action': 'test.radio',
            'params': <String, Object?>{'value': '{{event.value}}'},
          },
        },
        <String, Object?>{
          'type': 'text',
          'text': <String, Object?>{'bind': 'form.choice'},
        },
      ],
    });
    await _pump(
      tester,
      document: document,
      dispatcher: dispatcher,
      initialState: const <String, Object?>{
        'options': <Object?>[
          <String, Object?>{'value': 'a', 'label': '甲'},
          <String, Object?>{'value': 'b', 'label': '乙'},
        ],
      },
      initialForm: const <String, Object?>{'choice': 'a'},
    );
    expect(find.text('选项'), findsOneWidget);
    expect(find.text('甲'), findsOneWidget);
    expect(find.text('乙'), findsOneWidget);
    expect(find.byType(RadioListTile<String>), findsNWidgets(2));

    await tester.tap(find.text('乙'));
    await tester.pumpAndSettle();
    expect(dispatcher.calls.single.action, 'test.radio');
    expect(dispatcher.calls.single.params['value'], 'b');
    expect(find.text('b'), findsOneWidget);
  });

  testWidgets('badge 渲染 label 与 tone', (tester) async {
    final document = _document(<String, Object?>{
      'type': 'row',
      'children': <Object?>[
        <String, Object?>{'type': 'badge', 'label': '运行中', 'tone': 'success'},
        <String, Object?>{
          'type': 'badge',
          'label': <String, Object?>{'bind': 'state.label'},
          'tone': <String, Object?>{'bind': 'state.tone'},
        },
      ],
    });
    await _pump(
      tester,
      document: document,
      dispatcher: _FakeDispatcher(),
      initialState: const <String, Object?>{'label': '警告', 'tone': 'warning'},
    );
    expect(find.text('运行中'), findsOneWidget);
    expect(find.text('警告'), findsOneWidget);
  });

  testWidgets('datePicker/timePicker 渲染标签、placeholder 与当前值', (tester) async {
    final document = _document(<String, Object?>{
      'type': 'column',
      'children': <Object?>[
        <String, Object?>{
          'type': 'datePicker',
          'bind': 'form.date',
          'label': '日期',
          'placeholder': '选择日期',
        },
        <String, Object?>{
          'type': 'timePicker',
          'bind': 'form.time',
          'label': '时间',
          'placeholder': '选择时间',
        },
        <String, Object?>{
          'type': 'datePicker',
          'bind': 'form.emptyDate',
          'placeholder': '选择开始日期',
        },
      ],
    });
    await _pump(
      tester,
      document: document,
      dispatcher: _FakeDispatcher(),
      initialForm: const <String, Object?>{
        'date': '2026-01-02',
        'time': '09:30',
      },
    );
    expect(find.text('日期'), findsOneWidget);
    expect(find.text('时间'), findsOneWidget);
    expect(find.text('2026-01-02'), findsOneWidget);
    expect(find.text('09:30'), findsOneWidget);
    expect(find.text('选择开始日期'), findsOneWidget);
    expect(find.byIcon(Icons.calendar_today_outlined), findsNWidgets(2));
    expect(find.byIcon(Icons.access_time_rounded), findsOneWidget);
  });

  testWidgets('validateForm 把 radioGroup/datePicker/timePicker 必填纳入校验', (
    tester,
  ) async {
    final dispatcher = _FakeDispatcher();
    final document = _document(<String, Object?>{
      'type': 'column',
      'children': <Object?>[
        <String, Object?>{
          'type': 'radioGroup',
          'bind': 'form.role',
          'label': '角色',
          'required': true,
          'options': <Object?>[
            <String, Object?>{'value': 'admin', 'label': '管理员'},
          ],
        },
        <String, Object?>{
          'type': 'datePicker',
          'bind': 'form.date',
          'label': '日期',
          'placeholder': '选择日期',
          'required': true,
        },
        <String, Object?>{
          'type': 'timePicker',
          'bind': 'form.time',
          'label': '时间',
          'placeholder': '选择时间',
          'required': true,
        },
        <String, Object?>{
          'type': 'button',
          'label': '提交',
          'validate': true,
          'onTap': <String, Object?>{'action': 'test.submit'},
        },
      ],
    });
    await _pump(
      tester,
      document: document,
      dispatcher: dispatcher,
      initialForm: const <String, Object?>{},
    );
    expect(find.text('管理员'), findsOneWidget);
    expect(find.text('选择日期'), findsOneWidget);
    expect(find.text('选择时间'), findsOneWidget);

    await tester.tap(find.text('提交'));
    await tester.pumpAndSettle();
    expect(dispatcher.calls, isEmpty);
    expect(find.text('此项为必填项'), findsNWidgets(3));
  });

  testWidgets('section 折叠写回 collapsedBind 且 actions 独立触发动作', (tester) async {
    final dispatcher = _FakeDispatcher();
    final document = _document(<String, Object?>{
      'type': 'column',
      'children': <Object?>[
        <String, Object?>{
          'type': 'section',
          'title': '更多',
          'collapsible': true,
          'collapsedBind': 'form.open',
          'actions': <Object?>[
            <String, Object?>{
              'type': 'button',
              'label': '刷新',
              'onTap': <String, Object?>{'action': 'test.refresh'},
            },
          ],
          'children': <Object?>[
            <String, Object?>{'type': 'text', 'text': '折叠内容'},
          ],
        },
        <String, Object?>{
          'type': 'text',
          'text': <String, Object?>{'bind': 'form.open'},
        },
      ],
    });
    await _pump(
      tester,
      document: document,
      dispatcher: dispatcher,
      initialForm: const <String, Object?>{'open': false},
    );
    expect(find.text('折叠内容'), findsOneWidget);
    expect(find.text('否'), findsOneWidget);

    await tester.tap(find.text('刷新'));
    await tester.pumpAndSettle();
    expect(dispatcher.calls.single.action, 'test.refresh');
    expect(find.text('折叠内容'), findsOneWidget);

    await tester.tap(find.byIcon(Icons.expand_less_rounded));
    await tester.pumpAndSettle();
    expect(find.text('折叠内容'), findsNothing);
    expect(find.text('是'), findsOneWidget);

    await tester.tap(find.byIcon(Icons.expand_more_rounded));
    await tester.pumpAndSettle();
    expect(find.text('折叠内容'), findsOneWidget);
    expect(find.text('否'), findsOneWidget);
  });

  testWidgets('grid 按 columns 与 gap 计算单元宽度并排布', (tester) async {
    final document = _document(<String, Object?>{
      'type': 'grid',
      'columns': 3,
      'gap': 12,
      'children': <Object?>[
        <String, Object?>{'type': 'text', 'text': 'A'},
        <String, Object?>{'type': 'text', 'text': 'B'},
        <String, Object?>{'type': 'text', 'text': 'C'},
      ],
    });
    await _pump(tester, document: document, dispatcher: _FakeDispatcher());
    expect(find.byType(Wrap), findsOneWidget);
    final wrap = tester.widget<Wrap>(find.byType(Wrap));
    expect(wrap.spacing, 12);
    expect(wrap.runSpacing, 12);
    final wrapWidth = tester.getSize(find.byType(Wrap)).width;
    final expected = (wrapWidth - 12 * 2) / 3;
    final cellA = tester.widget<SizedBox>(
      find.ancestor(of: find.text('A'), matching: find.byType(SizedBox)).first,
    );
    expect(cellA.width, closeTo(expected, 0.01));
    expect(
      tester.getTopLeft(find.text('A')).dy,
      tester.getTopLeft(find.text('B')).dy,
    );
    expect(
      tester.getTopLeft(find.text('B')).dy,
      tester.getTopLeft(find.text('C')).dy,
    );
  });

  testWidgets('动作结果 fields 合并进 form.errors 并在字段下方展示', (tester) async {
    final dispatcher = _FakeDispatcher();
    dispatcher.handlers['test.save'] = (_) => const PluginActionResult.failure(
      '校验失败',
      code: 'invalid',
      fields: <String, String>{'name': '名称已存在', 'user.name': '名称重复'},
    );
    final document = _document(<String, Object?>{
      'type': 'column',
      'children': <Object?>[
        <String, Object?>{
          'type': 'textField',
          'bind': 'form.name',
          'label': '名称',
          'testKey': 'name',
        },
        <String, Object?>{
          'type': 'textField',
          'bind': 'form.user.name',
          'label': '用户名',
          'testKey': 'username',
        },
        <String, Object?>{
          'type': 'button',
          'label': '保存',
          'onTap': <String, Object?>{'action': 'test.save'},
        },
      ],
    });
    await _pump(
      tester,
      document: document,
      dispatcher: dispatcher,
      initialForm: const <String, Object?>{'name': 'abc'},
    );
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(find.text('校验失败'), findsOneWidget);
    expect(find.text('名称已存在'), findsOneWidget);
    expect(find.text('名称重复'), findsOneWidget);
  });

  testWidgets('kPluginUiRendererComponentTypes 包含新增组件', (tester) async {
    expect(
      kPluginUiRendererComponentTypes,
      containsAll(<String>[
        'radioGroup',
        'badge',
        'datePicker',
        'timePicker',
        'grid',
      ]),
    );
  });
}
