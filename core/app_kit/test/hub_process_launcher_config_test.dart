import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lgroup_app_kit/services/hub/hub_process_launcher.dart';

void main() {
  test('读取数据目录内或上一级 config.json 的 hub 区块', () async {
    final temp = await Directory.systemTemp.createTemp('hub_launcher_cfg_');
    addTearDown(() {
      if (temp.existsSync()) {
        temp.deleteSync(recursive: true);
      }
    });
    final dataDir = Directory('${temp.path}${Platform.pathSeparator}data');
    await dataDir.create(recursive: true);
    await File('${temp.path}${Platform.pathSeparator}config.json')
        .writeAsString(
          jsonEncode(<String, dynamic>{
            'hub': <String, dynamic>{
              'relayUrl': 'wss://chat.example.com/api/hub/relay',
              'relayToken': 'relay-secret',
              'backup': <String, dynamic>{
                'enabled': true,
                'url': 'https://chat.example.com',
                'token': 'backup-secret',
                'intervalSeconds': 600,
              },
              'blobStaging': <String, dynamic>{
                'stagingEndpoint': 'https://chat.example.com',
                'token': 'blob-secret',
                'thresholdBytes': 4194304,
              },
            },
          }),
        );
    final hub = await readHubConfigForLauncher(dataDir);
    expect(hub['relayUrl'], 'wss://chat.example.com/api/hub/relay');
    final args = buildHubServeConfigArgs(hub);
    expect(
      args,
      containsAllInOrder(<String>[
        '--relay-url',
        'wss://chat.example.com/api/hub/relay',
      ]),
    );
    expect(args, containsAllInOrder(<String>['--relay-token', 'relay-secret']));
    expect(args, contains('--backup-enabled'));
    expect(
      args,
      containsAllInOrder(<String>['--backup-url', 'https://chat.example.com']),
    );
    expect(
      args,
      containsAllInOrder(<String>['--backup-token', 'backup-secret']),
    );
    expect(args, containsAllInOrder(<String>['--backup-interval', '600']));
    expect(
      args,
      containsAllInOrder(<String>[
        '--blob-stage-url',
        'https://chat.example.com',
      ]),
    );
    expect(
      args,
      containsAllInOrder(<String>['--blob-stage-token', 'blob-secret']),
    );
    expect(
      args,
      containsAllInOrder(<String>['--blob-stage-threshold', '4194304']),
    );
  });

  test('字段缺失或配置损坏时不传参数且读取失败返回空表', () async {
    final temp = await Directory.systemTemp.createTemp('hub_launcher_empty_');
    addTearDown(() {
      if (temp.existsSync()) {
        temp.deleteSync(recursive: true);
      }
    });
    await File('${temp.path}${Platform.pathSeparator}config.json')
        .writeAsString('{bad json');
    expect(await readHubConfigForLauncher(temp), isEmpty);
    expect(buildHubServeConfigArgs(const <String, dynamic>{}), isEmpty);
    final partial = buildHubServeConfigArgs(<String, dynamic>{
      'relayUrl': 'wss://chat.example.com/api/hub/relay',
    });
    expect(partial, <String>[
      '--relay-url',
      'wss://chat.example.com/api/hub/relay',
    ]);
  });
}
