import 'package:dobuilder_plugin_ui_runtime/dobuilder_plugin_ui_runtime.dart';
import 'package:test/test.dart';

void main() {
  Map<String, Object?> node(
    String type, {
    Map<String, Object?> props = const <String, Object?>{},
    List<Object?> children = const <Object?>[],
    String? id,
  }) {
    return <String, Object?>{
      'type': type,
      if (id != null) 'id': id,
      ...props,
      if (children.isNotEmpty) 'children': children,
    };
  }

  test('解析节点树与动作白名单', () {
    final result = parsePluginUiScriptRender(
      <String, Object?>{
        'title': '示例',
        'root': node(
          'column',
          children: <Object?>[
            node('text', props: <String, Object?>{'text': 'hello'}),
            node(
              'button',
              props: <String, Object?>{
                'label': '刷新',
                'onTap': <String, Object?>{
                  'action': 'system_info.load',
                  'params': <String, Object?>{},
                },
              },
            ),
          ],
        ),
      },
      allowedActions: const <String>{'system_info.load', 'ui.close'},
    );
    expect(result.ok, isTrue, reason: result.message);
    expect(result.title, '示例');
    expect(result.root!.type, 'column');
    expect(result.root!.children, hasLength(2));
  });

  test('未知组件与未声明动作会被拒绝', () {
    final unknown = parsePluginUiScriptRender(
      node('not_a_component'),
      allowedActions: const <String>{},
    );
    expect(unknown.ok, isFalse);
    expect(unknown.message, contains('未知组件'));

    final action = parsePluginUiScriptRender(
      node(
        'button',
        props: <String, Object?>{
          'label': '危险',
          'onTap': <String, Object?>{'action': 'exec.anything'},
        },
      ),
      allowedActions: const <String>{'ui.close'},
    );
    expect(action.ok, isFalse);
    expect(action.message, contains('exec.anything'));
  });

  test('深度、节点数与文本限额', () {
    Map<String, Object?> deep(int depth) {
      var current = node('text', props: <String, Object?>{'text': 'x'});
      for (var i = 0; i < depth; i++) {
        current = node('column', children: <Object?>[current]);
      }
      return current;
    }

    final tooDeep = parsePluginUiScriptRender(
      deep(8),
      allowedActions: const <String>{},
      limits: const PluginUiScriptLimits(maxDepth: 4),
    );
    expect(tooDeep.ok, isFalse);
    expect(tooDeep.message, contains('深度'));

    final tooLong = parsePluginUiScriptRender(
      node('text', props: <String, Object?>{'text': 'a' * 20}),
      allowedActions: const <String>{},
      limits: const PluginUiScriptLimits(maxTextRunes: 10),
    );
    expect(tooLong.ok, isFalse);
    expect(tooLong.message, contains('文本'));
  });

  test('节点 key 与 list.keyField', () {
    final keyed = parsePluginUiScriptRender(
      node(
        'column',
        children: <Object?>[
          <String, Object?>{'type': 'text', 'key': 'a', 'text': 'A'},
          <String, Object?>{'type': 'text', 'key': 'b', 'text': 'B'},
        ],
      ),
      allowedActions: const <String>{},
    );
    expect(keyed.ok, isTrue, reason: keyed.message);
    expect(keyed.root!.children.first.key, 'a');

    final duplicate = parsePluginUiScriptRender(
      node(
        'column',
        children: <Object?>[
          <String, Object?>{'type': 'text', 'key': 'same', 'text': 'A'},
          <String, Object?>{'type': 'text', 'key': 'same', 'text': 'B'},
        ],
      ),
      allowedActions: const <String>{},
    );
    expect(duplicate.ok, isFalse);
    expect(duplicate.message, contains('重复'));

    final keyedList = parsePluginUiScriptRender(
      node(
        'list',
        props: <String, Object?>{
          'items': <String, Object?>{'bind': 'state.rows'},
          'keyField': 'code',
          'item': <String, Object?>{'type': 'text', 'text': 'x'},
        },
      ),
      allowedActions: const <String>{},
    );
    expect(keyedList.ok, isTrue, reason: keyedList.message);
  });

  test('布局属性：flex / width / height / padding 取值范围', () {
    final ok = parsePluginUiScriptRender(
      node(
        'column',
        children: <Object?>[
          <String, Object?>{
            'type': 'text',
            'text': 'A',
            'flex': 2,
            'width': 120,
            'height': 24,
            'padding': 'sm',
          },
          <String, Object?>{'type': 'text', 'text': 'B', 'padding': 12},
        ],
      ),
      allowedActions: const <String>{},
    );
    expect(ok.ok, isTrue, reason: ok.message);

    final badFlex = parsePluginUiScriptRender(
      node('text', props: <String, Object?>{'text': 'A', 'flex': 0}),
      allowedActions: const <String>{},
    );
    expect(badFlex.ok, isFalse);
    expect(badFlex.message, contains('flex'));

    final badPadding = parsePluginUiScriptRender(
      node('text', props: <String, Object?>{'text': 'A', 'padding': 'huge'}),
      allowedActions: const <String>{},
    );
    expect(badPadding.ok, isFalse);
    expect(badPadding.message, contains('padding'));

    final badWidth = parsePluginUiScriptRender(
      node('text', props: <String, Object?>{'text': 'A', 'width': 5000}),
      allowedActions: const <String>{},
    );
    expect(badWidth.ok, isFalse);
    expect(badWidth.message, contains('width'));
  });

  test('非 JSON 值（函数等）会被拒绝', () {
    final result = parsePluginUiScriptRender(
      node('text', props: <String, Object?>{'text': () {}}),
      allowedActions: const <String>{},
    );
    expect(result.ok, isFalse);
    expect(result.message, contains('JSON'));
  });
}
