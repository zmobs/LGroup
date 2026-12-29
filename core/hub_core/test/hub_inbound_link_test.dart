import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:lgroup_hub_core/hub_core.dart';
import 'package:test/test.dart';

class _MemoryChannel implements HubLinkChannel {
  final StreamController<Map<String, dynamic>> _incoming =
      StreamController<Map<String, dynamic>>.broadcast();
  _MemoryChannel? peer;
  bool closed = false;

  @override
  Stream<Map<String, dynamic>> get incoming => _incoming.stream;

  Future<void> deliver(Map<String, dynamic> frame) async {
    if (closed || _incoming.isClosed) {
      return;
    }
    _incoming.add(Map<String, dynamic>.from(frame));
  }

  @override
  Future<void> send(Map<String, dynamic> frame) async {
    if (closed) {
      return;
    }
    await peer?.deliver(frame);
  }

  @override
  Future<void> close() async {
    if (closed) {
      return;
    }
    closed = true;
    if (!_incoming.isClosed) {
      await _incoming.close();
    }
  }
}

({_MemoryChannel hub, _MemoryChannel peer}) _pair() {
  final hub = _MemoryChannel();
  final peer = _MemoryChannel();
  hub.peer = peer;
  peer.peer = hub;
  return (hub: hub, peer: peer);
}

void main() {
  const hubId = 'hub_1';
  final now = DateTime.fromMillisecondsSinceEpoch(1700000000000);

  test('Hub 入站会话按 peer hello 动态查 pin：未配对/已撤销拒绝，已配对登记 manager', () async {
    final temp = Directory.systemTemp.createTempSync('hub_inbound_');
    final db = HubDatabase.open(HubPaths(temp.path).databaseFile);
    final peerStore = HubPeerStore(db);
    final hubKeys = await HubIdentityKeys.generate();
    final peerKeys = await HubIdentityKeys.generate();
    final manager = HubLinkManager(clock: () => now);
    addTearDown(() async {
      await manager.close();
      db.close();
      if (temp.existsSync()) {
        temp.deleteSync(recursive: true);
      }
    });
    peerStore.pair(
      peerId: 'dev_1',
      kind: 'mobile',
      name: '手机',
      platform: 'harmonyos',
      publicKey: peerKeys.signingPublicKeyBase64,
      keyId: peerKeys.keyId,
    );

    Future<({HubLinkSession hub, HubLinkSession peer})> handshake(
      HubIdentityKeys clientKeys,
      int seed,
    ) async {
      final channels = _pair();
      final hubSession = HubLinkSession.forHubInbound(
        channel: channels.hub,
        identity: hubKeys,
        hubId: hubId,
        peerLookup: peerStore.find,
        clock: () => now,
        random: Random(seed),
      );
      final peerSession = HubLinkSession.forPeer(
        channel: channels.peer,
        identity: clientKeys,
        hubId: hubId,
        hubPublicKey: hubKeys.signingPublicKeyBase64,
        deviceId: 'dev_1',
        purpose: 'lan',
        clock: () => now,
        random: Random(seed + 100),
      );
      await peerSession.start();
      await hubSession.start();
      return (hub: hubSession, peer: peerSession);
    }

    // 已配对手机接入成功。
    final ok = await handshake(peerKeys, 1);
    addTearDown(() async {
      await ok.hub.close();
      await ok.peer.close();
    });
    expect(await ok.hub.ready.timeout(const Duration(seconds: 5)), isTrue);
    expect(await ok.peer.ready.timeout(const Duration(seconds: 5)), isTrue);
    expect(ok.hub.deviceId, 'dev_1');
    expect(await manager.attachReadySession(ok.hub), isTrue);
    expect(manager.isOnline('dev_1'), isTrue);

    final frames = <Map<String, dynamic>>[];
    final sub = ok.peer.frames.listen(frames.add);
    addTearDown(sub.cancel);
    expect(
      await manager.sendFrame('dev_1', 'lan', <String, dynamic>{
        'type': 'message',
        'text': 'hi-mobile',
      }),
      isTrue,
    );
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(frames.single['text'], 'hi-mobile');

    // 未配对设备（公钥不在 trusted_peers）握手被拒。
    final strangerKeys = await HubIdentityKeys.generate();
    final stranger = await handshake(strangerKeys, 3);
    addTearDown(() async {
      await stranger.hub.close();
      await stranger.peer.close();
    });
    expect(
      await stranger.hub.ready.timeout(const Duration(seconds: 5)),
      isFalse,
    );
    expect(
      await stranger.peer.ready.timeout(const Duration(seconds: 5)),
      isFalse,
    );
    expect(stranger.hub.lastError?.code, 'untrusted_peer');
    expect(await manager.attachReadySession(stranger.hub), isFalse);
    expect(manager.isOnline('dev_1'), isTrue);

    // 撤销后同一设备再次接入被拒。
    peerStore.revoke('dev_1');
    await manager.removePeer('dev_1');
    final revoked = await handshake(peerKeys, 5);
    addTearDown(() async {
      await revoked.hub.close();
      await revoked.peer.close();
    });
    expect(
      await revoked.hub.ready.timeout(const Duration(seconds: 5)),
      isFalse,
    );
    expect(revoked.hub.lastError?.code, 'untrusted_peer');
  });

  test('HubDaemon 启动 LAN 入站监听：已配对客户端经 WebSocket 完成握手并上线', () async {
    final temp = Directory.systemTemp.createTempSync('hub_inbound_ws_');
    final daemon = HubDaemon(
      paths: HubPaths(temp.path),
      enableChat: false,
      taskSweepInterval: null,
      enableLanInbound: true,
      lanInboundPort: 0,
      lanInboundHost: '127.0.0.1',
      clock: () => now,
    );
    await daemon.start(primaryTerminalId: 'term_primary');
    addTearDown(() async {
      await daemon.stop();
      if (temp.existsSync()) {
        temp.deleteSync(recursive: true);
      }
    });
    final hubKeys = daemon.identityKeys!;
    final hubId = daemon.identity!.hubId;
    final clientKeys = await HubIdentityKeys.generate();
    daemon.peerStore!.pair(
      peerId: 'phone_1',
      kind: 'mobile',
      name: '手机',
      platform: 'harmonyos',
      publicKey: clientKeys.signingPublicKeyBase64,
      keyId: clientKeys.keyId,
    );

    final port = daemon.lanInboundServer!.boundPort!;
    final socket = await WebSocket.connect(
      'ws://127.0.0.1:$port$kHubLanLinkPath',
    );
    final channel = HubWebSocketLinkChannel(socket);
    final clientSession = HubLinkSession.forPeer(
      channel: channel,
      identity: clientKeys,
      hubId: hubId,
      hubPublicKey: hubKeys.signingPublicKeyBase64,
      deviceId: 'phone_1',
      transport: HubLinkTransport.lan,
      purpose: 'lan',
      clock: () => now,
      random: Random(7),
    );
    addTearDown(clientSession.close);
    await clientSession.start();
    expect(
      await clientSession.ready.timeout(const Duration(seconds: 5)),
      isTrue,
    );
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(daemon.linkManager!.isOnline('phone_1'), isTrue);

    final received = <HubLinkFrame>[];
    final sub = daemon.linkManager!.frames.listen(received.add);
    addTearDown(sub.cancel);
    await clientSession.send(<String, dynamic>{
      'type': 'message',
      'text': 'hello-hub',
    });
    await Future<void>.delayed(const Duration(milliseconds: 150));
    expect(received.single.peerId, 'phone_1');
    expect(received.single.frame['text'], 'hello-hub');
  });

  test('HubLanClientDialer 拨入 Hub 入站端点完成握手', () async {
    final temp = Directory.systemTemp.createTempSync('hub_client_dial_');
    final daemon = HubDaemon(
      paths: HubPaths(temp.path),
      enableChat: false,
      taskSweepInterval: null,
      enableLanInbound: true,
      lanInboundPort: 0,
      lanInboundHost: '127.0.0.1',
      clock: () => now,
    );
    await daemon.start(primaryTerminalId: 'term_primary');
    addTearDown(() async {
      await daemon.stop();
      if (temp.existsSync()) {
        temp.deleteSync(recursive: true);
      }
    });
    final clientKeys = await HubIdentityKeys.generate();
    daemon.peerStore!.pair(
      peerId: 'tablet_1',
      kind: 'mobile',
      name: '平板',
      platform: 'harmonyos',
      publicKey: clientKeys.signingPublicKeyBase64,
      keyId: clientKeys.keyId,
    );
    final dialer = HubLanClientDialer(
      identity: clientKeys,
      hubId: daemon.identity!.hubId,
      hubPublicKey: daemon.identityKeys!.signingPublicKeyBase64,
      deviceId: 'tablet_1',
      clock: () => now,
      random: Random(9),
    );
    final session = await dialer.connect(
      host: '127.0.0.1',
      port: daemon.lanInboundServer!.boundPort!,
    );
    expect(session, isNotNull);
    addTearDown(session!.close);
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(daemon.linkManager!.isOnline('tablet_1'), isTrue);

    final received = <HubLinkFrame>[];
    final sub = daemon.linkManager!.frames.listen(received.add);
    addTearDown(sub.cancel);
    await session.send(<String, dynamic>{'type': 'ping', 'n': 1});
    await Future<void>.delayed(const Duration(milliseconds: 150));
    expect(received.single.frame['n'], 1);

    // 公钥 pin 不匹配：握手失败返回 null。
    final wrongHubKeys = await HubIdentityKeys.generate();
    final badDialer = HubLanClientDialer(
      identity: clientKeys,
      hubId: daemon.identity!.hubId,
      hubPublicKey: wrongHubKeys.signingPublicKeyBase64,
      deviceId: 'tablet_1',
      clock: () => now,
      random: Random(10),
    );
    expect(
      await badDialer.connect(
        host: '127.0.0.1',
        port: daemon.lanInboundServer!.boundPort!,
      ),
      isNull,
    );
  });
}
