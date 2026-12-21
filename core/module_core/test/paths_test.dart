import 'dart:convert';
import 'dart:io';

import 'package:dobuilder_module_core/dobuilder_module_core.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  test('按平台解析 DoBuilder 根目录', () {
    expect(
      resolveDoBuilderRoot(
        platform: 'windows',
        environment: <String, String>{
          'APPDATA': r'C:\Users\me\AppData\Roaming',
        },
      ),
      p.join(r'C:\Users\me\AppData\Roaming', 'DoBuilder'),
    );
    expect(
      resolveDoBuilderRoot(
        platform: 'macos',
        environment: <String, String>{'HOME': '/Users/me'},
      ),
      p.join('/Users/me', 'Library', 'Application Support', 'DoBuilder'),
    );
    expect(
      resolveDoBuilderRoot(
        platform: 'linux',
        environment: <String, String>{'HOME': '/home/me'},
      ),
      p.join('/home/me', '.do_builder'),
    );
  });

  test('显式 override 优先于 config.json', () async {
    final root = await Directory.systemTemp.createTemp('module-paths-');
    addTearDown(() => root.delete(recursive: true));
    final configuredPath = p.join(root.path, 'configured');
    File(p.join(root.path, '.do_builder', 'config.json'))
      ..createSync(recursive: true)
      ..writeAsStringSync(
        jsonEncode(<String, String>{'dataDirectory': configuredPath}),
      );

    final configured = await resolveDoBuilderDataDirectory(
      environment: <String, String>{'HOME': root.path},
      platform: 'linux',
    );
    expect(configured.path, p.normalize(p.absolute(configuredPath)));

    final override = await resolveDoBuilderDataDirectory(
      override: p.join(root.path, 'custom'),
      environment: <String, String>{'HOME': root.path},
      platform: 'linux',
    );
    expect(override.path, p.join(root.path, 'custom'));
  });
}
