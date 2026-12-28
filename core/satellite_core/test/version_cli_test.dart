import 'dart:convert';
import 'dart:io';

import 'package:lgroup_satellite_core/lgroup_satellite_core.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  late Directory directory;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('satellite_cli_');
    final file = File(p.join(directory.path, 'chat', 'credentials.json'));
    await file.parent.create(recursive: true);
    await file.writeAsString(
      jsonEncode(<String, Object?>{
        'serverUrl': 'https://chat.test.dev',
        'terminalId': 'term_primary',
        'token': 'tok_primary',
        'room': 'room_1',
      }),
    );
  });

  tearDown(() async {
    if (await directory.exists()) {
      await directory.delete(recursive: true);
    }
  });

  Map<String, Object?> artifact({String sha = 'aef88ee1234567890'}) {
    return <String, Object?>{
      'platform': 'macos',
      'arch': 'arm64',
      'kind': 'agent',
      'sha': sha,
      'file': 'LGroup-Agent-macos-arm64.zip',
      'builtAt': 1765600000000,
    };
  }

  Map<String, Object?> slot({
    String id = 'slot_1',
    String version = '0.1.0+aef88ee.20261217',
    bool isPrimary = false,
    String status = 'online',
    String terminalId = 'term_1',
  }) {
    return <String, Object?>{
      'id': id,
      'label': isPrimary ? '我的电脑' : 'Mac mini',
      'platform': 'macos',
      'isPrimary': isPrimary,
      'status': status,
      'online': status == 'online',
      'version': version,
      'terminalId': terminalId,
      'hostname': 'mac-mini.local',
    };
  }

  MockClient clientWith({
    required List<Map<String, Object?>> slots,
    required List<Map<String, Object?>> artifacts,
    int slotsStatus = 200,
    int artifactsStatus = 200,
  }) {
    return MockClient((request) async {
      if (request.url.path.endsWith('/api/terminals/slots')) {
        if (slotsStatus != 200) {
          return http.Response('{"error":"denied"}', slotsStatus);
        }
        return http.Response(
          jsonEncode(<String, Object?>{'room': 'room_1', 'slots': slots}),
          200,
          headers: const <String, String>{'content-type': 'application/json'},
        );
      }
      if (request.url.path.endsWith('/api/artifacts/latest')) {
        if (artifactsStatus != 200) {
          return http.Response('{"error":"missing"}', artifactsStatus);
        }
        return http.Response(
          jsonEncode(<String, Object?>{'artifacts': artifacts}),
          200,
          headers: const <String, String>{'content-type': 'application/json'},
        );
      }
      return http.Response('not found', 404);
    });
  }

  Future<({int code, String out, String err})> run(
    List<String> args, {
    required http.Client client,
  }) async {
    final out = StringBuffer();
    final err = StringBuffer();
    final code = await runVersionCli(
      args,
      out: out,
      err: err,
      dataDirectory: directory.path,
      environment: const <String, String>{},
      client: client,
      isWindows: false,
    );
    return (code: code, out: out.toString(), err: err.toString());
  }

  Map<String, Object?> decode(({int code, String out, String err}) result) {
    return jsonDecode(result.out.trim()) as Map<String, Object?>;
  }

  test('check --json：一致时退出 0，只列分身', () async {
    final result = await run(
      <String>['check', '--json'],
      client: clientWith(
        slots: <Map<String, Object?>>[
          slot(isPrimary: true, id: 'slot_primary', terminalId: 'term_primary'),
          slot(),
        ],
        artifacts: <Map<String, Object?>>[artifact()],
      ),
    );
    expect(result.code, exitOk);
    final payload = decode(result);
    expect(payload['ok'], isTrue);
    final data = payload['data']! as Map<String, Object?>;
    final devices = data['devices']! as List<Object?>;
    expect(devices, hasLength(1));
    expect((devices.first as Map<String, Object?>)['state'], 'consistent');
    expect(data['counts'], containsPair('consistent', 1));
  });

  test('check --json：不一致时退出 1，并带产物 SHA', () async {
    final result = await run(
      <String>['check', '--json'],
      client: clientWith(
        slots: <Map<String, Object?>>[slot(version: '0.1.0+1234567.20261217')],
        artifacts: <Map<String, Object?>>[artifact()],
      ),
    );
    expect(result.code, exitDrift);
    final data = decode(result)['data']! as Map<String, Object?>;
    final device =
        (data['devices']! as List<Object?>).first as Map<String, Object?>;
    expect(device['state'], 'mismatch');
    expect(device['latestSha'], 'aef88ee1234567890');
  });

  test('--include-primary 会把主终端一起检查', () async {
    final result = await run(
      <String>['check', '--json', '--include-primary'],
      client: clientWith(
        slots: <Map<String, Object?>>[
          slot(isPrimary: true, id: 'slot_primary', terminalId: 'term_primary'),
          slot(),
        ],
        artifacts: <Map<String, Object?>>[artifact()],
      ),
    );
    expect(result.code, exitOk);
    final data = decode(result)['data']! as Map<String, Object?>;
    expect(data['devices'], hasLength(2));
  });

  test('未认领 / 已停用席位不参与比较', () async {
    final result = await run(
      <String>['check', '--json'],
      client: clientWith(
        slots: <Map<String, Object?>>[
          slot(id: 'slot_unclaimed', terminalId: ''),
          slot(id: 'slot_revoked', status: 'revoked'),
        ],
        artifacts: <Map<String, Object?>>[artifact()],
      ),
    );
    expect(result.code, exitOk);
    final data = decode(result)['data']! as Map<String, Object?>;
    expect(data['devices'], isEmpty);
  });

  test('服务端 403：退出 4，并提示不是主终端凭据', () async {
    final result = await run(
      <String>['check', '--json'],
      client: clientWith(
        slots: const <Map<String, Object?>>[],
        artifacts: const <Map<String, Object?>>[],
        slotsStatus: 403,
      ),
    );
    expect(result.code, exitRemote);
    final payload = decode(result);
    expect(payload['ok'], isFalse);
    expect(payload['code'], 'forbidden');
    expect(payload['error'], contains('主终端'));
  });

  test('旧服务端没有产物接口：noArtifact 且退出 0', () async {
    final result = await run(
      <String>['check', '--json', '--no-git'],
      client: clientWith(
        slots: <Map<String, Object?>>[slot()],
        artifacts: const <Map<String, Object?>>[],
        artifactsStatus: 404,
      ),
    );
    expect(result.code, exitOk);
    final data = decode(result)['data']! as Map<String, Object?>;
    final device =
        (data['devices']! as List<Object?>).first as Map<String, Object?>;
    expect(device['state'], 'noArtifact');
  });

  test('产物索引为空时用 --ref-sha 兜底，并标注参考来源', () async {
    final result = await run(
      <String>['check', '--json', '--ref-sha', 'abcdef1234567890'],
      client: clientWith(
        slots: <Map<String, Object?>>[slot()],
        artifacts: const <Map<String, Object?>>[],
      ),
    );
    expect(result.code, exitDrift);
    final data = decode(result)['data']! as Map<String, Object?>;
    expect(data['reference'], 'git');
    expect(data['referenceSha'], 'abcdef1234567890');
    final device =
        (data['devices']! as List<Object?>).first as Map<String, Object?>;
    expect(device['state'], 'mismatch');
    expect(device['message'], contains('指定提交'));
  });

  test('没有凭据文件：退出 3', () async {
    final empty = await Directory.systemTemp.createTemp('satellite_cli_empty_');
    try {
      final out = StringBuffer();
      final err = StringBuffer();
      final code = await runVersionCli(
        <String>['check', '--json'],
        out: out,
        err: err,
        dataDirectory: empty.path,
        environment: const <String, String>{},
        client: clientWith(
          slots: const <Map<String, Object?>>[],
          artifacts: const <Map<String, Object?>>[],
        ),
        isWindows: false,
      );
      expect(code, exitCredentials);
      final payload = jsonDecode(out.toString().trim()) as Map<String, Object?>;
      expect(payload['code'], 'missing_credentials');
    } finally {
      await empty.delete(recursive: true);
    }
  });

  test('未知命令：退出 2', () async {
    final result = await run(
      <String>['unknown'],
      client: clientWith(
        slots: const <Map<String, Object?>>[],
        artifacts: const <Map<String, Object?>>[],
      ),
    );
    expect(result.code, exitUsage);
    expect(result.err, contains('未知命令'));
  });

  test('人类可读输出包含表头与汇总', () async {
    final result = await run(
      <String>['check'],
      client: clientWith(
        slots: <Map<String, Object?>>[slot()],
        artifacts: <Map<String, Object?>>[artifact()],
      ),
    );
    expect(result.code, exitOk);
    expect(result.out, contains('分身版本检查'));
    expect(result.out, contains('设备'));
    expect(result.out, contains('汇总：1 台'));
    expect(result.out, contains('一致 1'));
  });

  group('lan 状态查询', () {
    test('状态文件不存在：退出 5 并提示路径', () async {
      final result = await run(
        <String>['lan', '--json'],
        client: clientWith(
          slots: const <Map<String, Object?>>[],
          artifacts: const <Map<String, Object?>>[],
        ),
      );
      expect(result.code, exitStatusUnavailable);
      final payload = decode(result);
      expect(payload['ok'], isFalse);
      expect(payload['code'], 'lan_status_missing');
      expect('${payload['error']}', contains('status.json'));
    });

    test('读取落盘状态：--json 带新鲜度与未匹配 beacon', () async {
      final statusFile = File(
        p.join(directory.path, 'lan_direct', 'status.json'),
      );
      await statusFile.parent.create(recursive: true);
      final now = DateTime.now().toUtc();
      await statusFile.writeAsString(
        jsonEncode(<String, Object?>{
          'version': 1,
          'alive': true,
          'updatedAt': now.toIso8601String(),
          'listener': <String, Object?>{
            'active': true,
            'error': '',
            'localAddresses': <String>['WLAN:192.168.0.106'],
            'packetsReceived': 3,
            'lastPacketAt': now.toIso8601String(),
            'lastPacketFrom': '192.168.0.111',
            'lastPacketTerminalId': 'term_mac',
          },
          'beacons': <Object?>[
            <String, Object?>{
              'terminalId': 'term_mac',
              'name': 'Mac mini',
              'address': '192.168.0.111',
              'port': 48986,
              'matched': false,
              'lastSeenAt': now.toIso8601String(),
            },
          ],
          'botOwners': <String>['term_windows'],
          'connectedTerminalId': '',
          'ticket': <String, Object?>{'present': false, 'botId': ''},
          'beaconTimeoutSeconds': 8,
        }),
      );
      final result = await run(
        <String>['lan', '--json'],
        client: clientWith(
          slots: const <Map<String, Object?>>[],
          artifacts: const <Map<String, Object?>>[],
        ),
      );
      expect(result.code, exitOk);
      final payload = decode(result);
      expect(payload['ok'], isTrue);
      final data = payload['data'] as Map<String, Object?>;
      expect(data['fresh'], isTrue);
      expect(data['alive'], isTrue);
      final beacons = data['beacons'] as List<Object?>;
      expect(beacons, hasLength(1));
      expect((beacons.first! as Map<String, Object?>)['matched'], isFalse);

      final human = await run(
        <String>['lan'],
        client: clientWith(
          slots: const <Map<String, Object?>>[],
          artifacts: const <Map<String, Object?>>[],
        ),
      );
      expect(human.code, exitOk);
      expect(human.out, contains('局域网直连状态（主终端）'));
      expect(human.out, contains('device=term_mac'));
      expect(human.out, contains('匹配=否'));
      expect(human.out, contains('名册 bot 归属：term_windows'));
    });
  });

  group('network 状态查询', () {
    test('状态文件不存在：退出 5 并提示路径', () async {
      final result = await run(
        <String>['network', '--json'],
        client: clientWith(
          slots: const <Map<String, Object?>>[],
          artifacts: const <Map<String, Object?>>[],
        ),
      );
      expect(result.code, exitStatusUnavailable);
      final payload = decode(result);
      expect(payload['ok'], isFalse);
      expect(payload['code'], 'network_status_missing');
      expect('${payload['error']}', contains('status.json'));
    });

    test('读取统一网络通道状态：--json 与人类可读输出', () async {
      final statusFile = File(p.join(directory.path, 'network', 'status.json'));
      await statusFile.parent.create(recursive: true);
      final now = DateTime.now().toUtc();
      await statusFile.writeAsString(
        jsonEncode(<String, Object?>{
          'version': 1,
          'alive': true,
          'updatedAt': now.toIso8601String(),
          'channels': <Object?>[
            <String, Object?>{
              'id': 'cloud-ws',
              'kind': 'cloud_ws',
              'state': 'ready',
              'lastError': '',
              'details': <String, Object?>{'room': 'lobby'},
            },
            <String, Object?>{
              'id': 'lan-direct',
              'kind': 'lan_direct',
              'state': 'degraded',
              'lastError': '',
              'details': <String, Object?>{
                'connectedTerminalId': '',
                'listenerActive': true,
              },
            },
          ],
        }),
      );
      final result = await run(
        <String>['network', '--json'],
        client: clientWith(
          slots: const <Map<String, Object?>>[],
          artifacts: const <Map<String, Object?>>[],
        ),
      );
      expect(result.code, exitOk);
      final payload = decode(result);
      expect(payload['ok'], isTrue);
      final data = payload['data'] as Map<String, Object?>;
      expect(data['fresh'], isTrue);
      expect(data['alive'], isTrue);
      final channels = data['channels'] as List<Object?>;
      expect(channels, hasLength(2));
      expect((channels[0]! as Map<String, Object?>)['id'], 'cloud-ws');

      final human = await run(
        <String>['network'],
        client: clientWith(
          slots: const <Map<String, Object?>>[],
          artifacts: const <Map<String, Object?>>[],
        ),
      );
      expect(human.code, exitOk);
      expect(human.out, contains('网络通道状态（主终端）'));
      expect(human.out, contains('cloud-ws (cloud_ws) 状态=ready'));
      expect(human.out, contains('lan-direct (lan_direct) 状态=degraded'));
      expect(human.out, contains('room=lobby'));
    });
  });
}
