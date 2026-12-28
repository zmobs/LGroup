import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:lgroup_hub_core/hub_core.dart';
import 'package:test/test.dart';

Future<void> _waitUntil(
  bool Function() condition, {
  Duration timeout = const Duration(seconds: 5),
  String? reason,
}) async {
  final deadline = DateTime.now().add(timeout);
  while (!condition()) {
    if (DateTime.now().isAfter(deadline)) {
      fail('等待超时：${reason ?? '条件未满足'}');
    }
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

class _MemoryLinkChannel implements HubLinkChannel {
  final StreamController<Map<String, dynamic>> _incomingController =
      StreamController<Map<String, dynamic>>.broadcast();
  final List<Map<String, dynamic>> sent = <Map<String, dynamic>>[];
  _MemoryLinkChannel? peer;
  bool closed = false;

  @override
  Stream<Map<String, dynamic>> get incoming => _incomingController.stream;

  Future<void> deliver(Map<String, dynamic> frame) async {
    if (closed || _incomingController.isClosed) {
      return;
    }
    _incomingController.add(Map<String, dynamic>.from(frame));
  }

  @override
  Future<void> send(Map<String, dynamic> frame) async {
    if (closed) {
      return;
    }
    sent.add(Map<String, dynamic>.from(frame));
    await peer?.deliver(frame);
  }

  @override
  Future<void> close() async {
    if (closed) {
      return;
    }
    closed = true;
    if (!_incomingController.isClosed) {
      await _incomingController.close();
    }
  }
}

({_MemoryLinkChannel hub, _MemoryLinkChannel peer}) _channelPair() {
  final hub = _MemoryLinkChannel();
  final peer = _MemoryLinkChannel();
  hub.peer = peer;
  peer.peer = hub;
  return (hub: hub, peer: peer);
}

class _LinkFixture {
  _LinkFixture({
    required this.hubSession,
    required this.peerSession,
    required this.hubChannel,
    required this.peerChannel,
  });

  final HubLinkSession hubSession;
  final HubLinkSession peerSession;
  final _MemoryLinkChannel hubChannel;
  final _MemoryLinkChannel peerChannel;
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

  Future<_LinkFixture> readyFixture(
    HubIdentityKeys hubKeys,
    HubIdentityKeys peerKeys, {
    HubLinkTransport transport = HubLinkTransport.lan,
    int hubSeed = 1,
    int peerSeed = 2,
  }) async {
    final channels = _channelPair();
    final hubSession = HubLinkSession.forHub(
      channel: channels.hub,
      identity: hubKeys,
      hubId: hubId,
      peer: trustedPeer(peerKeys),
      transport: transport,
      clock: () => now,
      random: Random(hubSeed),
    );
    final peerSession = HubLinkSession.forPeer(
      channel: channels.peer,
      identity: peerKeys,
      hubId: hubId,
      hubPublicKey: hubKeys.signingPublicKeyBase64,
      deviceId: deviceId,
      transport: transport,
      clock: () => now,
      random: Random(peerSeed),
    );
    await peerSession.start();
    await hubSession.start();
    expect(await hubSession.ready.timeout(const Duration(seconds: 5)), isTrue);
    expect(await peerSession.ready.timeout(const Duration(seconds: 5)), isTrue);
    return _LinkFixture(
      hubSession: hubSession,
      peerSession: peerSession,
      hubChannel: channels.hub,
      peerChannel: channels.peer,
    );
  }

  test('多链路在线派生与 LAN 优先/relay 兜底；快照与事件同步', () async {
    final hubKeys = await HubIdentityKeys.generate();
    final peerKeys = await HubIdentityKeys.generate();
    final events = HubEventBus();
    final manager = HubLinkManager(events: events, clock: () => now);
    addTearDown(() async {
      await manager.close();
      await events.close();
    });
    final emitted = <Map<String, dynamic>>[];
    final sub = events.stream.listen(emitted.add);
    addTearDown(sub.cancel);

    expect(manager.isOnline(deviceId), isFalse);
    expect(manager.pickTransport(deviceId), isNull);

    final lan = await readyFixture(hubKeys, peerKeys);
    addTearDown(() async {
      await lan.hubSession.close();
      await lan.peerSession.close();
    });
    expect(await manager.attachSession(deviceId, lan.hubSession), isTrue);
    expect(manager.isOnline(deviceId), isTrue);
    expect(manager.transportsFor(deviceId), <HubLinkTransport>[
      HubLinkTransport.lan,
    ]);
    expect(manager.pickTransport(deviceId), 'lan');

    final relay = await readyFixture(
      hubKeys,
      peerKeys,
      transport: HubLinkTransport.relay,
      hubSeed: 3,
      peerSeed: 4,
    );
    addTearDown(() async {
      await relay.hubSession.close();
      await relay.peerSession.close();
    });
    expect(await manager.attachSession(deviceId, relay.hubSession), isTrue);
    expect(manager.transportsFor(deviceId), <HubLinkTransport>[
      HubLinkTransport.lan,
      HubLinkTransport.relay,
    ]);
    expect(manager.pickTransport(deviceId), 'lan', reason: 'LAN 优先');
    final snapshots = manager.peerSnapshots();
    expect(snapshots.single['peerId'], deviceId);
    expect(snapshots.single['transports'], <String>['lan', 'relay']);
    expect(snapshots.single['lastSeenAt'], now.millisecondsSinceEpoch);

    // 经 manager 选路发帧：lan 与 relay 各自的连接收到。
    final lanFrames = <Map<String, dynamic>>[];
    final relayFrames = <Map<String, dynamic>>[];
    final lanSub = lan.peerSession.frames.listen(lanFrames.add);
    final relaySub = relay.peerSession.frames.listen(relayFrames.add);
    addTearDown(() async {
      await lanSub.cancel();
      await relaySub.cancel();
    });
    expect(
      await manager.sendFrame(deviceId, 'lan', <String, dynamic>{
        'type': 'message',
        'text': 'via-lan',
      }),
      isTrue,
    );
    await _waitUntil(() => lanFrames.length == 1);
    expect(lanFrames.single['text'], 'via-lan');

    expect(
      await manager.sendFrame(deviceId, 'relay', <String, dynamic>{
        'type': 'message',
        'text': 'via-relay',
      }),
      isTrue,
    );
    await _waitUntil(() => relayFrames.length == 1);
    expect(relayFrames.single['text'], 'via-relay');
    expect(
      await manager.sendFrame(deviceId, 'lan', <String, dynamic>{
        'type': 'message',
      }),
      isTrue,
    );

    // LAN 断掉后仍在线，relay 兜底。
    expect(await manager.removeLink(deviceId, HubLinkTransport.lan), isTrue);
    expect(manager.isOnline(deviceId), isTrue);
    expect(manager.pickTransport(deviceId), 'relay');
    expect(manager.peerSnapshots().single['transports'], <String>['relay']);

    // relay 也断掉 → 未连接。
    expect(await manager.removeLink(deviceId, HubLinkTransport.relay), isTrue);
    expect(manager.isOnline(deviceId), isFalse);
    expect(manager.pickTransport(deviceId), isNull);
    expect(manager.peerSnapshots(), isEmpty);
    expect(
      await manager.sendFrame(deviceId, 'relay', <String, dynamic>{
        'type': 'message',
      }),
      isFalse,
    );

    final changes = emitted
        .where((e) => e['type'] == 'link.changed')
        .map((e) => e['online'])
        .toList();
    expect(changes, containsAll(<bool>[true, false]));
    expect(
      emitted.where((e) => e['type'] == 'device_status').length,
      greaterThanOrEqualTo(4),
    );
  });

  test('入站业务帧汇聚成 HubLinkFrame 并经 manager 送入任务引擎闭环', () async {
    final temp = Directory.systemTemp.createTempSync('hub_link_manager_');
    final db = HubDatabase.open(HubPaths(temp.path).databaseFile);
    final events = HubEventBus();
    final manager = HubLinkManager(events: events, clock: () => now);
    final store = HubTaskStore(
      db,
      clock: () =>
          DateTime.fromMillisecondsSinceEpoch(now.millisecondsSinceEpoch),
    );
    final engine = HubTaskEngine(
      store: store,
      linkPort: manager,
      events: events,
      clock: () => now,
    );
    addTearDown(() async {
      await manager.close();
      await events.close();
      db.close();
      if (temp.existsSync()) {
        temp.deleteSync(recursive: true);
      }
    });

    final hubKeys = await HubIdentityKeys.generate();
    final peerKeys = await HubIdentityKeys.generate();
    final fixture = await readyFixture(hubKeys, peerKeys);
    addTearDown(() async {
      await fixture.hubSession.close();
      await fixture.peerSession.close();
    });
    expect(await manager.attachSession(deviceId, fixture.hubSession), isTrue);

    final peerFrames = <Map<String, dynamic>>[];
    final peerSub = fixture.peerSession.frames.listen(peerFrames.add);
    addTearDown(peerSub.cancel);
    final linkFrames = <HubLinkFrame>[];
    final linkSub = manager.frames.listen(linkFrames.add);
    addTearDown(linkSub.cancel);

    // 任务引擎经 manager 选 LAN 发出 bot_task（会话加密）；peer 收到明文帧。
    final task = await engine.submitTask(
      HubTaskSubmitRequest(
        botId: 'bot_dev',
        botName: '书房分身',
        ownerTerminalId: deviceId,
        capabilities: const <String>{'diary.list'},
        writeCapabilities: const <String>{},
        actionId: 'diary.list',
        instruction: '读取日记',
        requesterId: 'ui:1',
        triggerMessageId: 'msg_1',
      ),
    );
    expect(task.status, 'dispatched');
    expect(task.transport, 'lan');
    await _waitUntil(() => peerFrames.length == 1, reason: 'peer 收到 bot_task');
    final botTask = peerFrames.single;
    expect(botTask['type'], 'bot_task');
    expect(botTask['taskId'], task.id);
    expect(fixture.hubChannel.sent.last['type'], 'hub_encrypted');

    // peer 回 bot_task_result → manager 汇聚 → 任务引擎收敛成功。
    await fixture.peerSession.send(<String, dynamic>{
      'type': 'bot_task_result',
      'taskId': task.id,
      'status': 'success',
      'preview': '3 篇日记',
    });
    await _waitUntil(() => linkFrames.length == 1, reason: 'manager 收到入站帧');
    final linkFrame = linkFrames.single;
    expect(linkFrame.peerId, deviceId);
    expect(linkFrame.transport, HubLinkTransport.lan);
    expect(linkFrame.sessionId, fixture.hubSession.sessionId);
    expect(
      engine.handleIncomingFrame(linkFrame.peerId, linkFrame.frame),
      isTrue,
    );
    expect(store.getTask(task.id)!.status, 'success');
    expect(store.getTask(task.id)!.progress, '已完成');
  });

  test('attachSession 对未就绪/握手失败的会话返回 false 且不计在线', () async {
    final hubKeys = await HubIdentityKeys.generate();
    final peerKeys = await HubIdentityKeys.generate();
    final manager = HubLinkManager();
    addTearDown(manager.close);

    // 错误 pin：握手失败。
    final channels = _channelPair();
    final hubSession = HubLinkSession.forHub(
      channel: channels.hub,
      identity: hubKeys,
      hubId: hubId,
      peer: trustedPeer(peerKeys),
      clock: () => now,
      random: Random(5),
    );
    final peerSession = HubLinkSession.forPeer(
      channel: channels.peer,
      identity: peerKeys,
      hubId: hubId,
      hubPublicKey: peerKeys.signingPublicKeyBase64,
      deviceId: deviceId,
      clock: () => now,
      random: Random(6),
    );
    await peerSession.start();
    await hubSession.start();
    expect(await hubSession.ready.timeout(const Duration(seconds: 5)), isFalse);
    expect(await manager.attachSession(deviceId, hubSession), isFalse);
    expect(manager.isOnline(deviceId), isFalse);
    await peerSession.close();
  });

  test('重复登记同传输会关闭旧会话并替换', () async {
    final hubKeys = await HubIdentityKeys.generate();
    final peerKeys = await HubIdentityKeys.generate();
    final manager = HubLinkManager();
    addTearDown(manager.close);
    final first = await readyFixture(
      hubKeys,
      peerKeys,
      hubSeed: 7,
      peerSeed: 8,
    );
    final second = await readyFixture(
      hubKeys,
      peerKeys,
      hubSeed: 9,
      peerSeed: 10,
    );
    addTearDown(() async {
      await first.hubSession.close();
      await first.peerSession.close();
      await second.hubSession.close();
      await second.peerSession.close();
    });
    expect(await manager.attachSession(deviceId, first.hubSession), isTrue);
    expect(await manager.attachSession(deviceId, second.hubSession), isTrue);
    final sessionIds =
        manager.peerSnapshots().single['sessionIds'] as Map<String, String>;
    expect(sessionIds['lan'], second.hubSession.sessionId);
    expect(first.hubSession.state, HubLinkState.closed, reason: '被替换的旧会话应关闭');
  });
}
