import 'dart:convert';
import 'dart:io';

import 'package:dobuilder_app_kit/services/backup/backup_provider_config.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory root;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('do_builder_provider_');
  });

  tearDown(() async {
    if (await root.exists()) {
      await root.delete(recursive: true);
    }
  });

  test('loads the default bundled provider', () async {
    final file = File(p.join(root.path, 'config', 'backup_providers.json'));
    await file.parent.create(recursive: true);
    await file.writeAsString(
      jsonEncode({
        'version': 1,
        'defaultProvider': 'baidu',
        'providers': {
          'baidu': {
            'type': 'baidu',
            'appKey': ' app-key ',
            'appSecret': 'secret\u200B',
            'appName': 'DoBuilder',
          },
        },
      }),
    );

    final config = await BackupProviderConfig.loadBundled(searchRoots: [root]);

    expect(config, isNotNull);
    expect(config!.type, 'baidu');
    expect(config.appKey, 'app-key');
    expect(config.appSecret, 'secret');
    expect(config.appName, 'DoBuilder');
  });

  test('ignores unsupported or incomplete providers', () async {
    final file = File(p.join(root.path, 'config', 'backup_providers.json'));
    await file.parent.create(recursive: true);
    await file.writeAsString(
      jsonEncode({
        'defaultProvider': 'aliyun',
        'providers': {
          'aliyun': {
            'type': 'aliyun',
            'appKey': 'key',
            'appSecret': 'secret',
            'appName': 'DoBuilder',
          },
        },
      }),
    );

    expect(await BackupProviderConfig.loadBundled(searchRoots: [root]), isNull);
  });

  test('returns null when no bundled file exists', () async {
    expect(await BackupProviderConfig.loadBundled(searchRoots: [root]), isNull);
  });
}
