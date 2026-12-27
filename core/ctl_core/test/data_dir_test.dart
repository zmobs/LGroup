import 'dart:convert';
import 'dart:io';

import 'package:lgroup_ctl_core/lgroup_ctl_core.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  test('resolveCtlDataDirectory honors explicit and env', () {
    final explicit = resolveCtlDataDirectory(
      explicit: '/tmp/a',
      environment: const <String, String>{},
    );
    expect(explicit.path, '/tmp/a');
    final fromEnv = resolveCtlDataDirectory(
      environment: const <String, String>{'DOBUILDER_DATA_DIR': '/tmp/b'},
    );
    expect(fromEnv.path, '/tmp/b');
  });

  test('config.json dataDirectory fallback', () async {
    final root = await Directory.systemTemp.createTemp('lg_cfg_');
    addTearDown(() => root.delete(recursive: true));
    final env = <String, String>{'USERPROFILE': root.path, 'HOME': root.path};
    if (!Platform.isMacOS) {
      env['APPDATA'] = p.join(root.path, 'appdata');
    }
    final configRoot = defaultCtlConfigRoot(environment: env);
    await configRoot.create(recursive: true);
    await File(p.join(configRoot.path, 'config.json')).writeAsString(
      jsonEncode(<String, Object?>{
        'dataDirectory': p.join(root.path, 'custom'),
      }),
    );
    final dir = resolveCtlDataDirectory(environment: env);
    expect(dir.path, p.join(root.path, 'custom'));
  });
}
