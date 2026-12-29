import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lgroup_app_kit/services/network/network_channel_supervisor.dart';
import 'package:path/path.dart' as p;

void main() {
  test('status.json 包含 hub 诊断区块且随提供者变化触发通知与落盘', () async {
    final dataDirectory = Directory.systemTemp.createTempSync('net_sup_hub_');
    addTearDown(() {
      if (dataDirectory.existsSync()) {
        dataDirectory.deleteSync(recursive: true);
      }
    });
    var hubSnapshot = <String, Object?>{
      'hubId': 'hub_1',
      'alive': true,
      'pid': 1234,
      'dbPath': '/tmp/hub.db',
      'peers': <Object?>[
        <String, Object?>{
          'peerId': 'dev_1',
          'online': true,
          'transports': <String>['lan'],
        },
      ],
      'tasks': <String, Object?>{'active': 1, 'pendingApproval': 0},
    };
    final supervisor = NetworkChannelSupervisor(
      channels: const <ManagedNetworkChannel>[],
      dataDirectory: dataDirectory,
      pollInterval: const Duration(hours: 1),
      watchNetworkInterfaces: false,
      hubStatusProvider: () => hubSnapshot,
    );
    var notifications = 0;
    supervisor.addListener(() => notifications++);

    await supervisor.start();
    final file = File(p.join(dataDirectory.path, 'network', 'status.json'));
    final deadline = DateTime.now().add(const Duration(seconds: 3));
    while (!await file.exists()) {
      if (DateTime.now().isAfter(deadline)) {
        fail('status.json 未写出');
      }
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    var payload = jsonDecode(await file.readAsString()) as Map;
    expect(payload['hub'], isA<Map>());
    final hub = payload['hub'] as Map;
    expect(hub['hubId'], 'hub_1');
    expect(hub['alive'], isTrue);
    expect(hub['pid'], 1234);
    expect((hub['peers'] as List), hasLength(1));
    expect((hub['tasks'] as Map)['active'], 1);
    expect(payload['channels'], isEmpty);

    final before = notifications;
    hubSnapshot = <String, Object?>{
      'hubId': 'hub_1',
      'alive': false,
      'pid': 0,
      'dbPath': '/tmp/hub.db',
      'peers': <Object?>[],
      'tasks': <String, Object?>{'active': 0, 'pendingApproval': 0},
    };
    supervisor.refreshSnapshots();
    expect(notifications, greaterThan(before));
    await supervisor.stop();
    payload = jsonDecode(await file.readAsString()) as Map;
    expect((payload['hub'] as Map)['alive'], isFalse);
    expect((payload['hub'] as Map)['peers'], isEmpty);
    supervisor.dispose();
  });
}
