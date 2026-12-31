import 'package:lgroup_plugin_core/plugin_core.dart';
import 'package:test/test.dart';

void main() {
  group('批次 8：heroTag 与调试结构树', () {
    test('heroTag 字符串/绑定合法，超长或类型错误报错', () {
      final ok = parsePluginUiDocument(<String, Object?>{
        'schemaVersion': 1,
        'root': <String, Object?>{
          'type': 'column',
          'children': <Object?>[
            <String, Object?>{'type': 'text', 'text': 'A', 'heroTag': 'cover'},
            <String, Object?>{
              'type': 'text',
              'text': 'B',
              'heroTag': <String, Object?>{'bind': 'state.tag'},
            },
          ],
        },
      });
      expect(ok.ok, isTrue, reason: ok.issues.join('\n'));

      final tooLong = parsePluginUiDocument(<String, Object?>{
        'schemaVersion': 1,
        'root': <String, Object?>{
          'type': 'text',
          'text': 'A',
          'heroTag': 'x' * 65,
        },
      });
      expect(tooLong.hasErrors, isTrue);

      final invalid = parsePluginUiDocument(<String, Object?>{
        'schemaVersion': 1,
        'root': <String, Object?>{'type': 'text', 'text': 'A', 'heroTag': 123},
      });
      expect(invalid.hasErrors, isTrue);
    });

    test('describePluginUiTree 输出节点、绑定与子节点缩进', () {
      final parsed = parsePluginUiDocument(<String, Object?>{
        'schemaVersion': 1,
        'root': <String, Object?>{
          'type': 'section',
          'title': '概览',
          'children': <Object?>[
            <String, Object?>{
              'type': 'text',
              'text': <String, Object?>{'bind': 'state.name'},
            },
            <String, Object?>{
              'type': 'button',
              'label': '刷新',
              'onTap': <String, Object?>{'action': 'a.b'},
            },
          ],
        },
      });
      expect(parsed.value, isNotNull, reason: parsed.issues.join('\n'));
      final tree = describePluginUiTree(parsed.value!.root);
      expect(tree, contains('section'));
      expect(tree, contains('title=概览'));
      expect(tree, contains('{bind: state.name}'));
      expect(tree, contains('button'));
      expect(tree, contains('label=刷新'));
    });
  });
}
