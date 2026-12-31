import 'package:lgroup_plugin_core/plugin_core.dart';
import 'package:test/test.dart';

Map<String, Object?> _doc(Map<String, Object?> root) {
  return <String, Object?>{'schemaVersion': 1, 'root': root};
}

void main() {
  group('批次 7：dataGrid stickyHeader/sortable 与 text.href', () {
    test('dataGrid stickyHeader 与 columns sortable 合法解析', () {
      final result = parsePluginUiDocument(
        _doc(<String, Object?>{
          'type': 'dataGrid',
          'rows': <String, Object?>{'bind': 'state.rows'},
          'stickyHeader': true,
          'columns': <Object?>[
            <String, Object?>{'key': 'name', 'label': '名称', 'sortable': true},
            <String, Object?>{'key': 'size', 'label': '大小', 'sortable': false},
          ],
        }),
      );
      expect(result.ok, isTrue, reason: result.issues.join('\n'));
    });

    test('dataGrid stickyHeader 支持绑定与非法值报错', () {
      final bound = parsePluginUiDocument(
        _doc(<String, Object?>{
          'type': 'dataGrid',
          'rows': <String, Object?>{'bind': 'state.rows'},
          'stickyHeader': <String, Object?>{'bind': 'form.sticky'},
          'columns': <Object?>[
            <String, Object?>{'key': 'name', 'label': '名称'},
          ],
        }),
      );
      expect(bound.ok, isTrue, reason: bound.issues.join('\n'));

      final invalid = parsePluginUiDocument(
        _doc(<String, Object?>{
          'type': 'dataGrid',
          'rows': <String, Object?>{'bind': 'state.rows'},
          'stickyHeader': 'yes',
          'columns': <Object?>[
            <String, Object?>{'key': 'name', 'label': '名称'},
          ],
        }),
      );
      expect(invalid.hasErrors, isTrue);
    });

    test('columns sortable 非布尔报错', () {
      final result = parsePluginUiDocument(
        _doc(<String, Object?>{
          'type': 'dataGrid',
          'rows': <String, Object?>{'bind': 'state.rows'},
          'columns': <Object?>[
            <String, Object?>{'key': 'name', 'label': '名称', 'sortable': 'x'},
          ],
        }),
      );
      expect(result.hasErrors, isTrue);
      expect(
        result.issues.any((issue) => issue.path.contains('sortable')),
        isTrue,
      );
    });

    test('text href http/https 与绑定通过', () {
      for (final href in const <Object?>[
        'https://example.com/a',
        'http://example.com',
        <String, Object?>{'bind': 'state.url'},
      ]) {
        final result = parsePluginUiDocument(
          _doc(<String, Object?>{
            'type': 'text',
            'text': '链接',
            'href': href,
          }),
        );
        expect(result.ok, isTrue, reason: '$href: ${result.issues.join('\n')}');
      }
    });

    test('text href 非 http(s) 或空字符串报错', () {
      for (final href in const <String>['javascript:alert(1)', '', 'www.a.com']) {
        final result = parsePluginUiDocument(
          _doc(<String, Object?>{
            'type': 'text',
            'text': '链接',
            'href': href,
          }),
        );
        expect(result.hasErrors, isTrue, reason: href);
        expect(
          result.issues.any((issue) => issue.path.contains('href')),
          isTrue,
          reason: href,
        );
      }
    });
  });
}
