import 'package:dobuilder_plugin_core/plugin_core.dart';
import 'package:dobuilder_plugin_ui_runtime/dobuilder_plugin_ui_runtime.dart';
import 'package:test/test.dart';

void main() {
  PluginUiNode text(String value, {String? key}) => PluginUiNode(
    type: 'text',
    key: key,
    props: <String, Object?>{'text': value},
  );

  PluginUiNode column(List<PluginUiNode> children, {String? key}) =>
      PluginUiNode(type: 'column', key: key, children: children);

  test('完全相同的树判为未变化并复用旧实例', () {
    final previous = column(<PluginUiNode>[
      text('a', key: 'a'),
      text('b', key: 'b'),
    ]);
    final next = column(<PluginUiNode>[
      text('a', key: 'a'),
      text('b', key: 'b'),
    ]);

    final diff = diffPluginUiTrees(previous: previous, next: next);

    expect(diff.changed, isFalse);
    expect(identical(diff.root, previous), isTrue);
    expect(diff.patches, isEmpty);
    expect(diff.reusedNodes, 3);
  });

  test('只改文本算变化，未变兄弟仍复用', () {
    final previous = column(<PluginUiNode>[
      text('a', key: 'a'),
      text('b', key: 'b'),
    ]);
    final next = column(<PluginUiNode>[
      text('a', key: 'a'),
      text('B', key: 'b'),
    ]);

    final diff = diffPluginUiTrees(previous: previous, next: next);

    expect(diff.changed, isTrue);
    expect(diff.patches, hasLength(1));
    expect(
      identical(diff.root.children.first, previous.children.first),
      isTrue,
    );
    expect(identical(diff.root.children.last, previous.children.last), isFalse);
  });

  test('重排兄弟节点算变化（按 key 配对，不按位置）', () {
    final previous = column(<PluginUiNode>[
      text('a', key: 'a'),
      text('b', key: 'b'),
    ]);
    final next = column(<PluginUiNode>[
      text('b', key: 'b'),
      text('a', key: 'a'),
    ]);

    final diff = diffPluginUiTrees(previous: previous, next: next);

    expect(diff.changed, isTrue);
    expect(diff.root.children.first.key, 'b');
    expect(identical(diff.root.children.first, previous.children.last), isTrue);
  });

  test('key 不同但 id 相同视为不同节点（key 优先）', () {
    final previous = column(<PluginUiNode>[
      const PluginUiNode(
        type: 'text',
        id: 'x',
        key: 'k1',
        props: <String, Object?>{'text': 'a'},
      ),
    ]);
    final next = column(<PluginUiNode>[
      const PluginUiNode(
        type: 'text',
        id: 'x',
        key: 'k2',
        props: <String, Object?>{'text': 'a'},
      ),
    ]);

    final diff = diffPluginUiTrees(previous: previous, next: next);

    expect(diff.changed, isTrue);
  });
}
