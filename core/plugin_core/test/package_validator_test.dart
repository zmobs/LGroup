import 'package:dobuilder_plugin_core/plugin_core.dart';
import 'package:test/test.dart';

import 'fixtures.dart';

void main() {
  group('validatePluginPackage', () {
    test('合法 manifest + ui 通过', () {
      final result = validatePluginPackage(
        manifestJson: mottoManifest(),
        uiJson: mottoUi(),
      );
      expect(result.ok, isTrue, reason: result.issues.join('\n'));
      expect(result.manifest!.id, 'com.dobuilder.motto');
      expect(result.document!.root.type, 'column');
    });

    test('未知组件让校验失败', () {
      final result = validatePluginPackage(
        manifestJson: mottoManifest(),
        uiJson: <String, Object?>{
          'schemaVersion': 1,
          'root': <String, Object?>{'type': 'webview'},
        },
      );
      expect(result.ok, isFalse);
      expect(result.hasErrors, isTrue);
    });

    test('UI 动作必须写在 manifest.uses 里', () {
      final ui = mottoUi();
      final root = ui['root']! as Map<String, Object?>;
      final children = root['children']! as List<Object?>;
      children.add(<String, Object?>{
        'type': 'button',
        'label': '删除',
        'onTap': <String, Object?>{'action': 'motto.delete'},
      });
      final result = validatePluginPackage(
        manifestJson: mottoManifest(),
        uiJson: ui,
      );
      expect(result.ok, isFalse);
      expect(
        result.issues.any(
          (issue) => issue.message.contains('未在 manifest.uses'),
        ),
        isTrue,
      );
    });

    test('manifest 无效时 ok 为 false', () {
      final result = validatePluginPackage(
        manifestJson: <String, Object?>{'id': 'bad'},
        uiJson: mottoUi(),
      );
      expect(result.ok, isFalse);
      expect(result.manifest, isNull);
    });
  });
}
