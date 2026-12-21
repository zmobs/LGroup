import 'dart:convert';
import 'dart:io';

import 'package:dobuilder_app_kit/services/server_manager/server_manager_client.dart';
import 'package:dobuilder_app_kit/services/server_manager/server_manager_config.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('deploy 通过 ssh 执行固定 CLI 并解析 JSON', () async {
    final calls = <List<String>>[];
    final client = ServerManagerClient(
      config: const ServerManagerConfig(
        host: '10.0.0.10',
        user: 'deploy',
        identityFile: '/tmp/id_ed25519',
        knownHostsFile: '/tmp/known_hosts',
      ),
      runner: (executable, arguments) async {
        calls.add(<String>[executable, ...arguments]);
        return ProcessResult(
          1,
          0,
          jsonEncode(<String, Object?>{'ok': true, 'id': 'billing'}),
          '',
        );
      },
    );

    final result = await client.deploy('billing', version: '1.2.0');
    expect(result['ok'], isTrue);
    expect(result['id'], 'billing');

    final ssh = calls.single;
    expect(ssh.first, 'ssh');
    expect(
      ssh,
      containsAllInOrder(<String>['-p', '22', '-i', '/tmp/id_ed25519']),
    );
    expect(ssh, contains('BatchMode=yes'));
    expect(ssh, contains('StrictHostKeyChecking=yes'));
    expect(ssh, contains('deploy@10.0.0.10'));
    expect(
      ssh.last,
      "'/usr/local/bin/server-manager' 'apps' 'deploy' 'billing' "
      "'--version' '1.2.0' '--json'",
    );
  });

  test('非零退出码与 ok=false 转成 ServerManagerException', () async {
    final client = ServerManagerClient(
      config: const ServerManagerConfig(host: 'h', user: 'u'),
      runner: (executable, arguments) async => ProcessResult(
        1,
        1,
        jsonEncode(<String, Object?>{
          'ok': false,
          'code': 'deploy_failed',
          'message': 'boom',
        }),
        '',
      ),
    );
    await expectLater(
      client.deploy('billing', version: '1.2.0'),
      throwsA(
        isA<ServerManagerException>()
            .having((e) => e.code, 'code', 'deploy_failed')
            .having((e) => e.message, 'message', 'boom'),
      ),
    );
  });

  test('id / version 在客户端侧先做白名单校验', () async {
    final client = ServerManagerClient(
      config: const ServerManagerConfig(host: 'h', user: 'u'),
      runner: (executable, arguments) async =>
          ProcessResult(1, 0, '{"ok":true}', ''),
    );
    expect(
      () => client.deploy('../etc', version: '1.2.0'),
      throwsA(isA<ServerManagerException>()),
    );
    expect(
      () => client.deploy('billing', version: 'latest'),
      throwsA(isA<ServerManagerException>()),
    );
  });
}
