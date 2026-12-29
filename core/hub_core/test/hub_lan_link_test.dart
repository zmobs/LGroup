import 'dart:async';
import 'dart:math';

import 'package:lgroup_chat_core/lgroup_chat_core.dart' show LanBeaconInfo;
import 'package:lgroup_hub_core/hub_core.dart';
import 'package:test/test.dart';

Future<void> _waitUntil(
  bool Function() condition, {
  Duration timeout = const Duration(seconds: 8),
  String? reason,
}) async {
  final deadline = DateTime.now().add(timeout);
  while (!condition()) {
    if (DateTime.now().isAfter(deadline)) {
      fail('等待超时：${reason ?? '条件未满足'}');
    }
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
}

void main() {
  const hubId = 'hub_1';
  const deviceId = 'dev_1';
  final now = DateTime.fromMillisecondsSinceEpoch(1700000000000);

  HubTrustedPeer trustedPeer(HubIdentityKeys peerKeys) => HubTrustedPeer(
    peerId: deviceId,
    kind: 'satellite',
    name: '书房分身',
    platform: 'linux',
    publicKey: peerKeys.signingPublicKeyBase64,
    keyId: peerKeys.keyId,
    profile: const <String, dynamic>{},
    pairedAtMs: 1,
  );

  test('真实本地 WebSocket：Hub 拨入 daemon 端点完成握手，经 manager 双向收发任务帧', () async {
    final hubKeys = await HubIdentityKeys.generate();
    final peerKeys = await HubIdentityKeys.generate();
    final peerFrames = <Map<String, dynamic>>[];
    final peerSessions = <HubLinkSession>[];
    final peerSessionReady = Completer<HubLinkSession>();

    final server = HubLanInboundServer(
      host: '127.0.0.1',
      port: 0,
      onConnection: (channel, remote) async {
        final session = HubLinkSession.forPeer(
          channel: channel,
          identity: peerKeys,
          hubId: hubId,
          hubPublicKey: hubKeys.signingPublicKeyBase64,
          deviceId: deviceId,
          transport: HubLinkTransport.lan,
          clock: () => now,
          random: Random(2),
        );
        peerSessions.add(session);
        session.frames.listen(peerFrames.add);
        await session.start();
        unawaited(
          session.ready.then((ready) {
            if (ready && !peerSessionReady.isCompleted) {
              peerSessionReady.complete(session);
            }
          }),
        );
      },
    );
    await server.start();
    addTearDown(() async {
      await server.stop();
      for (final session in peerSessions) {
        await session.close();
      }
    });
    expect(server.isServing, isTrue);
    expect(server.boundPort, isNotNull);

    final manager = HubLinkManager(events: HubEventBus(), clock: () => now);
    addTearDown(manager.close);
    final dialer = HubLanDialer(
      identity: hubKeys,
      hubId: hubId,
      clock: () => now,
      random: Random(1),
    );
    final attached = await dialer.connectAndAttach(
      manager,
      peer: trustedPeer(peerKeys),
      host: '127.0.0.1',
      port: server.boundPort!,
    );
    expect(attached, isTrue);
    expect(manager.isOnline(deviceId), isTrue);
    expect(manager.pickTransport(deviceId), 'lan');
    final peerSession = await peerSessionReady.future.timeout(
      const Duration(seconds: 5),
    );
    expect(peerSession.sessionId, isNotNull);
    expect(manager.peerSnapshots().single['sessionIds'], <String, String>{
      'lan': peerSession.sessionId!,
    });

    // Hub → daemon：任务引擎经 manager 下发 bot_task，daemon 解密收到。
    final status = await manager.sendFrame(deviceId, 'lan', <String, dynamic>{
      'type': 'bot_task',
      'taskId': 'tsk_lan_1',
      'botId': 'bot_dev',
      'actionId': 'diary.list',
    });
    expect(status, isTrue);
    await _waitUntil(
      () => peerFrames.length == 1,
      reason: 'daemon 收到 bot_task',
    );
    expect(peerFrames.single['taskId'], 'tsk_lan_1');

    // daemon → Hub：结果帧经会话加密回到 manager。
    final linkFrames = <HubLinkFrame>[];
    final sub = manager.frames.listen(linkFrames.add);
    addTearDown(sub.cancel);
    await peerSession.send(<String, dynamic>{
      'type': 'bot_task_result',
      'taskId': 'tsk_lan_1',
      'status': 'success',
      'preview': 'done',
    });
    await _waitUntil(() => linkFrames.length == 1, reason: 'Hub 收到结果帧');
    expect(linkFrames.single.peerId, deviceId);
    expect(linkFrames.single.transport, HubLinkTransport.lan);
    expect(linkFrames.single.frame['status'], 'success');
  });

  test('未配对 pin 不匹配时拨号失败返回 null；端口不可达返回 null', () async {
    final hubKeys = await HubIdentityKeys.generate();
    final peerKeys = await HubIdentityKeys.generate();
    final wrongHubKeys = await HubIdentityKeys.generate();
    final peerSessions = <HubLinkSession>[];
    final server = HubLanInboundServer(
      host: '127.0.0.1',
      port: 0,
      onConnection: (channel, remote) async {
        final session = HubLinkSession.forPeer(
          channel: channel,
          identity: peerKeys,
          hubId: hubId,
          hubPublicKey: wrongHubKeys.signingPublicKeyBase64,
          deviceId: deviceId,
          transport: HubLinkTransport.lan,
          clock: () => now,
          random: Random(4),
        );
        peerSessions.add(session);
        await session.start();
      },
    );
    await server.start();
    addTearDown(() async {
      await server.stop();
      for (final session in peerSessions) {
        await session.close();
      }
    });

    final dialer = HubLanDialer(
      identity: hubKeys,
      hubId: hubId,
      clock: () => now,
      random: Random(3),
      handshakeTimeout: const Duration(seconds: 3),
    );
    final failed = await dialer.connect(
      peer: trustedPeer(peerKeys),
      host: '127.0.0.1',
      port: server.boundPort!,
    );
    expect(failed, isNull);

    final boundPort = server.boundPort!;
    await server.stop();
    final refused = await dialer.connect(
      peer: trustedPeer(peerKeys),
      host: '127.0.0.1',
      port: boundPort,
    );
    expect(refused, isNull);
  });

  test('beacon 发现只对已配对 peer 拨入，成功后登记在线并广播 link.discovered', () async {
    final hubKeys = await HubIdentityKeys.generate();
    final peerKeys = await HubIdentityKeys.generate();
    final peerSessions = <HubLinkSession>[];
    final server = HubLanInboundServer(
      host: '127.0.0.1',
      port: 0,
      onConnection: (channel, remote) async {
        final session = HubLinkSession.forPeer(
          channel: channel,
          identity: peerKeys,
          hubId: hubId,
          hubPublicKey: hubKeys.signingPublicKeyBase64,
          deviceId: deviceId,
          transport: HubLinkTransport.lan,
          clock: () => now,
          random: Random(6),
        );
        peerSessions.add(session);
        await session.start();
      },
    );
    await server.start();
    addTearDown(() async {
      await server.stop();
      for (final session in peerSessions) {
        await session.close();
      }
    });

    final events = HubEventBus();
    final manager = HubLinkManager(events: events, clock: () => now);
    addTearDown(() async {
      await manager.close();
      await events.close();
    });
    final emitted = <Map<String, dynamic>>[];
    final eventSub = events.stream.listen(emitted.add);
    addTearDown(eventSub.cancel);
    late void Function(LanBeaconInfo beacon) onBeacon;
    final dialer = HubLanDialer(
      identity: hubKeys,
      hubId: hubId,
      clock: () => now,
      random: Random(5),
    );
    final connector = HubLanDiscoveryConnector(
      dialer: dialer,
      manager: manager,
      peerResolver: (peerId) =>
          peerId == deviceId ? trustedPeer(peerKeys) : null,
      events: events,
      beaconStart: (callback) async {
        onBeacon = callback;
      },
    );
    await connector.start();
    expect(connector.isStarted, isTrue);

    // 未配对 peer 的 beacon 被忽略。
    onBeacon(
      LanBeaconInfo(
        terminalId: 'unknown_dev',
        name: '陌生设备',
        port: server.boundPort!,
        address: '127.0.0.1',
      ),
    );
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(manager.isOnline('unknown_dev'), isFalse);

    // 已配对 peer：拨入成功后在线。
    onBeacon(
      LanBeaconInfo(
        terminalId: deviceId,
        name: '书房分身',
        port: server.boundPort!,
        address: '127.0.0.1',
      ),
    );
    await _waitUntil(
      () => manager.isOnline(deviceId),
      reason: 'beacon 触发拨入后在线',
    );
    expect(manager.pickTransport(deviceId), 'lan');
    await _waitUntil(
      () => emitted.any((e) => e['type'] == 'link.discovered'),
      reason: '广播 link.discovered',
    );
    final discovered = emitted.firstWhere(
      (e) => e['type'] == 'link.discovered',
    );
    expect(discovered['peerId'], deviceId);
    expect(discovered['port'], server.boundPort);

    await connector.stop();
    expect(connector.isStarted, isFalse);
  });
}
