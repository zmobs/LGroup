import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lgroup_app_kit/services/network/network_channel_supervisor.dart';
import 'package:path/path.dart' as p;

class _FakeChannel implements ManagedNetworkChannel {
  _FakeChannel(this.id, {this.kind = NetworkChannelKind.lanDirect});

  @override
  final String id;

  @override
  final NetworkChannelKind kind;

  NetworkChannelState state = NetworkChannelState.stopped;
  String lastError = '';
  int starts = 0;
  int stops = 0;
  int refreshes = 0;
  bool? lastForceReconnect;

  @override
  NetworkChannelSnapshot snapshot() => NetworkChannelSnapshot(
    id: id,
    kind: kind,
    state: state,
    lastError: lastError,
  );

  @override
  Future<void> start() async {
    starts++;
    state = NetworkChannelState.ready;
  }

  @override
  Future<void> stop() async {
    stops++;
    state = NetworkChannelState.stopped;
  }

  @override
  Future<void> refresh({bool forceReconnect = false}) async {
    refreshes++;
    lastForceReconnect = forceReconnect;
    state = lastError.isEmpty
        ? NetworkChannelState.ready
        : NetworkChannelState.error;
  }
}

void main() {
  late Directory dataDirectory;

  setUp(() async {
    dataDirectory = await Directory.systemTemp.createTemp('net_supervisor_');
  });

  tearDown(() async {
    if (await dataDirectory.exists()) {
      await dataDirectory.delete(recursive: true);
    }
  });

  test('统一管理通道生命周期、恢复入口与状态快照', () async {
    final cloud = _FakeChannel(
      'cloud-ws',
      kind: NetworkChannelKind.cloudWebSocket,
    );
    final lan = _FakeChannel('lan-direct');
    final supervisor = NetworkChannelSupervisor(
      channels: <ManagedNetworkChannel>[cloud, lan],
      dataDirectory: dataDirectory,
      pollInterval: const Duration(hours: 1),
      watchNetworkInterfaces: false,
    );
    var notifications = 0;
    supervisor.addListener(() => notifications++);

    await supervisor.start();
    expect(cloud.starts, 1);
    expect(lan.starts, 1);
    expect(
      supervisor.snapshots.map((snapshot) => snapshot.state),
      everyElement(NetworkChannelState.ready),
    );

    lan
      ..state = NetworkChannelState.error
      ..lastError = 'beacon unavailable';
    supervisor.refreshSnapshots();
    expect(
      supervisor.snapshotOf('lan-direct')?.state,
      NetworkChannelState.error,
    );
    expect(supervisor.statsOf('lan-direct').stateChanges, 1);
    expect(supervisor.statsOf('lan-direct').errorTransitions, 1);
    expect(notifications, greaterThan(0));

    final beforeNotify = notifications;
    supervisor.refreshSnapshots();
    expect(notifications, beforeNotify);

    await supervisor.handleNetworkChanged(forceReconnect: true);
    expect(cloud.refreshes, 1);
    expect(lan.refreshes, 1);
    expect(cloud.lastForceReconnect, isTrue);
    expect(lan.lastForceReconnect, isTrue);

    await supervisor.stop();
    await supervisor.stop();
    expect(cloud.stops, 1);
    expect(lan.stops, 1);
    expect(supervisor.isStarted, isFalse);
    supervisor.dispose();

    final statusFile = File(
      p.join(dataDirectory.path, 'network', 'status.json'),
    );
    expect(await statusFile.exists(), isTrue);
    final payload = jsonDecode(await statusFile.readAsString()) as Map;
    expect(payload['version'], 1);
    final channels = payload['channels'] as List;
    expect(channels.length, 2);
    expect(
      channels.map((item) => (item as Map)['id']),
      containsAll(<String>['cloud-ws', 'lan-direct']),
    );
  });

  test('动态注册/注销通道并参与统一恢复与快照', () async {
    final cloud = _FakeChannel(
      'cloud-ws',
      kind: NetworkChannelKind.cloudWebSocket,
    );
    final supervisor = NetworkChannelSupervisor(
      channels: <ManagedNetworkChannel>[cloud],
      dataDirectory: dataDirectory,
      pollInterval: const Duration(hours: 1),
      watchNetworkInterfaces: false,
    );
    await supervisor.start();
    expect(supervisor.channels.map((channel) => channel.id), <String>[
      'cloud-ws',
    ]);

    final shared = _FakeChannel(
      'shared-room-ws',
      kind: NetworkChannelKind.sharedRoomWebSocket,
    );
    await supervisor.registerChannel(shared);
    expect(shared.starts, 1);
    expect(
      supervisor.snapshotOf('shared-room-ws')?.kind,
      NetworkChannelKind.sharedRoomWebSocket,
    );
    expect(supervisor.toJson()['channels'], hasLength(2));

    await supervisor.handleNetworkChanged(forceReconnect: true);
    expect(shared.refreshes, 1);
    expect(shared.lastForceReconnect, isTrue);

    await supervisor.unregisterChannel('shared-room-ws');
    expect(shared.stops, 1);
    expect(supervisor.snapshotOf('shared-room-ws'), isNull);
    expect(supervisor.channels.map((channel) => channel.id), <String>[
      'cloud-ws',
    ]);
    await supervisor.stop();
    supervisor.dispose();
  });

  test('本机网卡地址变化并稳定后触发一次强制恢复', () async {
    final cloud = _FakeChannel(
      'cloud-ws',
      kind: NetworkChannelKind.cloudWebSocket,
    );
    final lan = _FakeChannel('lan-direct');
    var signature = 'eth0:192.168.0.10';
    final supervisor = NetworkChannelSupervisor(
      channels: <ManagedNetworkChannel>[cloud, lan],
      pollInterval: const Duration(hours: 1),
      interfacePollInterval: const Duration(milliseconds: 20),
      interfaceDebounce: const Duration(milliseconds: 30),
      loadInterfaceSignature: () async => signature,
    );

    await supervisor.start();
    await Future<void>.delayed(const Duration(milliseconds: 80));
    expect(cloud.refreshes, 0);
    expect(lan.refreshes, 0);

    signature = 'eth0:192.168.0.20';
    final deadline = DateTime.now().add(const Duration(seconds: 3));
    while (cloud.refreshes == 0 && DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    expect(cloud.refreshes, 1);
    expect(lan.refreshes, 1);
    expect(cloud.lastForceReconnect, isTrue);
    expect(lan.lastForceReconnect, isTrue);

    await supervisor.stop();
    supervisor.dispose();
  });
}
