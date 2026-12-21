import 'dart:convert';
import 'dart:io';

import 'package:dobuilder_plugin_publish_core/dobuilder_plugin_publish_core.dart';
import 'package:test/test.dart';

import 'fakes.dart';

Directory _template() {
  final directory = tempDir('template');
  File('${directory.path}/manifest.json').writeAsStringSync(
    jsonEncode(demoManifest(id: 'com.template.demo', name: '模板插件')),
  );
  File('${directory.path}/ui.json').writeAsStringSync(jsonEncode(demoUi()));
  Directory('${directory.path}/native').createSync();
  File('${directory.path}/native/README.md').writeAsStringSync('native');
  File('${directory.path}/README.md').writeAsStringSync('template readme');
  return directory;
}

void main() {
  test('init 复制模板并改写 manifest', () async {
    final template = _template();
    final target = Directory('${tempDir('init_target').path}/demo');
    addTearDown(() {
      template.deleteSync(recursive: true);
      if (target.parent.existsSync()) {
        target.parent.deleteSync(recursive: true);
      }
    });

    final result = await initPluginDirectory(
      pluginId: 'com.example.demo',
      target: target,
      template: template,
      name: '演示插件',
      description: '描述',
      version: '1.2.3',
    );
    expect(result.manifest.id, 'com.example.demo');
    expect(result.manifest.version.toString(), '1.2.3');
    expect(result.manifest.name, '演示插件');
    expect(File('${target.path}/native/README.md').existsSync(), isTrue);

    final manifest = jsonDecode(
      File('${target.path}/manifest.json').readAsStringSync(),
    ) as Map<String, Object?>;
    expect(manifest['id'], 'com.example.demo');
    expect(manifest['version'], '1.2.3');
  });

  test('目标目录非空时拒绝，--force 才覆盖', () async {
    final template = _template();
    final target = tempDir('init_nonempty');
    File('${target.path}/existing.txt').writeAsStringSync('x');
    addTearDown(() {
      template.deleteSync(recursive: true);
      target.deleteSync(recursive: true);
    });

    await expectLater(
      initPluginDirectory(
        pluginId: 'com.example.demo',
        target: target,
        template: template,
      ),
      throwsA(
        isA<PluginPublishException>().having(
          (error) => error.code,
          'code',
          'target_not_empty',
        ),
      ),
    );

    final result = await initPluginDirectory(
      pluginId: 'com.example.demo',
      target: target,
      template: template,
      force: true,
    );
    expect(result.manifest.id, 'com.example.demo');
    expect(File('${target.path}/existing.txt').existsSync(), isTrue);
  });

  test('非法插件 id 拒绝', () async {
    final template = _template();
    addTearDown(() => template.deleteSync(recursive: true));
    await expectLater(
      initPluginDirectory(
        pluginId: 'Demo',
        target: Directory('${tempDir('init_bad').path}/x'),
        template: template,
      ),
      throwsA(
        isA<PluginPublishException>().having(
          (error) => error.code,
          'code',
          'plugin_invalid',
        ),
      ),
    );
  });
}
