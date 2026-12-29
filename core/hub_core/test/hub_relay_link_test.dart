import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:lgroup_chat_core/lgroup_chat_core.dart';
import 'package:lgroup_hub_core/hub_core.dart';
import 'package:test/test.dart';

Future<void> _waitUntil(
  FutureOr<bool> Function() condition, {
  Duration timeout = const Duration(seconds: 5),
  String? reason,
}) async {
  final deadline = DateTime.now().add(timeout);
  while (!await condition()) {
    if (DateTime.now().isAfter(deadline)) {
      fail('等待超时：${reason ?? '条件未满足'}');
    }
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
}

void main() {
  final now = DateTime.fromMillisecondsSinceEpoch(1700000000000);
  const hubId = 'hub_relay_1';

  test('HubRelayConnector：中继通道封装 HubLinkChannel 并跑通端到端握手与加密收发', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    WebSocket? hubSocket;
    final peerSockets = <String, WebSocket>{};
    final forwarded = <Map<String, dynamic>>[];
    addTearDown(() => server.close(force: true));
    server.listen((request) async {
      if (request.uri.path != '/api/hub/relay' ||
          !WebSocketTransformer.isUpgradeRequest(request)) {
        request.response.statusCode = HttpStatus.notFound;
        await request.response.close();
        return;
      }
      final socket = await WebSocketTransformer.upgrade(request);
      String? role;
      socket.listen((Object? raw) {
        final Object? decoded;
        try {
          decoded = jsonDecode(
            raw is String ? raw : utf8.decode(raw as List<int>),
          );
        } on Object {
          return;
        }
        if (decoded is! Map) {
          return;
        }
        final frame = Map<String, dynamic>.from(decoded);
        final type = frame['type'];
        if (type == HubFrameType.relayAttach) {
          role = frame['role'] as String?;
          final attachedHubId = frame['hubId'];
          if (attachedHubId != hubId) {
            return;
          }
          if (role == HubRelayRole.hub) {
            hubSocket = socket;
          } else {
            final peer = frame['peerId'];
            if (peer is String && peer.isNotEmpty) {
              peerSockets[peer] = socket;
              hubSocket?.add(jsonEncode(HubProtocol.relayPeerJoined(peer)));
            }
          }
          return;
        }
        if (type == HubFrameType.relayEnvelope) {
          forwarded.add(frame);
          final targetPeer = frame['peerId'];
          if (role == HubRelayRole.hub) {
            if (targetPeer is String) {
              peerSockets[targetPeer]?.add(jsonEncode(frame));
            }
          } else {
            hubSocket?.add(jsonEncode(frame));
          }
        }
      });
    });

    final hubEvents = HubEventBus();
    addTearDown(hubEvents.close);
    final peerChannelCompleter = Completer<HubRelayPeerChannel>();
    final hubConnector = HubRelayConnector(
      hubId: hubId,
      endpoint: Uri.parse('ws://127.0.0.1:${server.port}/api/hub/relay'),
      events: hubEvents,
      random: Random(11),
      onPeerJoined: peerChannelCompleter.complete,
    );
    addTearDown(hubConnector.close);
    await hubConnector.start();
    final clientConnector = HubRelayConnector(
      hubId: hubId,
      endpoint: Uri.parse('ws://127.0.0.1:${server.port}/api/hub/relay'),
      role: HubRelayRole.client,
      peerId: 'phone_1',
      deviceId: 'phone_1',
      random: Random(12),
    );
    addTearDown(clientConnector.close);
    await clientConnector.start();

    final hubChannel = await peerChannelCompleter.future.timeout(
      const Duration(seconds: 5),
    );
    expect(hubChannel.peerId, 'phone_1');
    expect(hubConnector.isConnected, isTrue);
    expect(clientConnector.isConnected, isTrue);

    // 真实握手：Hub 入站会话与客户端 peer 会话经中继完成双向 pin + ECDH。
    final temp = Directory.systemTemp.createTempSync('hub_relay_');
    final db = HubDatabase.open(HubPaths(temp.path).databaseFile);
    final peerStore = HubPeerStore(db);
    final hubKeys = await HubIdentityKeys.generate();
    final clientKeys = await HubIdentityKeys.generate();
    peerStore.pair(
      peerId: 'phone_1',
      kind: 'mobile',
      name: '手机',
      platform: 'harmonyos',
      publicKey: clientKeys.signingPublicKeyBase64,
      keyId: clientKeys.keyId,
    );
    addTearDown(() {
      db.close();
      if (temp.existsSync()) {
        temp.deleteSync(recursive: true);
      }
    });

    final hubSession = HubLinkSession.forHubInbound(
      channel: hubChannel,
      identity: hubKeys,
      hubId: hubId,
      peerLookup: peerStore.find,
      transport: HubLinkTransport.relay,
      clock: () => now,
      random: Random(21),
    );
    final clientSession = HubLinkSession.forPeer(
      channel: clientConnector.peerChannel('phone_1'),
      identity: clientKeys,
      hubId: hubId,
      hubPublicKey: hubKeys.signingPublicKeyBase64,
      deviceId: 'phone_1',
      transport: HubLinkTransport.relay,
      purpose: 'lan',
      clock: () => now,
      random: Random(22),
    );
    addTearDown(() async {
      await clientSession.close();
      await hubSession.close();
    });
    await clientSession.start();
    await hubSession.start();
    expect(await hubSession.ready.timeout(const Duration(seconds: 5)), isTrue);
    expect(
      await clientSession.ready.timeout(const Duration(seconds: 5)),
      isTrue,
    );
    expect(hubSession.deviceId, 'phone_1');

    final frames = <Map<String, dynamic>>[];
    final sub = hubSession.frames.listen(frames.add);
    addTearDown(sub.cancel);
    await clientSession.send(<String, dynamic>{
      'type': 'message',
      'text': 'via-relay',
    });
    await _waitUntil(() => frames.isNotEmpty, reason: '中继帧送达 Hub');
    expect(frames.single['text'], 'via-relay');

    // 云端只看到 relay_envelope 路由字段与密文 payload，看不到明文内容。
    expect(forwarded, isNotEmpty);
    final envelope = forwarded.firstWhere(
      (frame) => frame['type'] == HubFrameType.relayEnvelope,
    );
    expect(envelope['hubId'], hubId);
    expect(envelope['peerId'], 'phone_1');
    expect(envelope['sid'], startsWith('sid_phone_1_'));
    expect(envelope.containsKey('payload'), isTrue);
    final payloads = forwarded
        .map((frame) => utf8.decode(base64Decode(frame['payload'] as String)))
        .join('\n');
    expect(payloads.contains('via-relay'), isFalse);
  });

  test('HubDaemon enableRelay：经中继接入客户端并登记在线与 relay 诊断', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    WebSocket? hubSocket;
    final peerSockets = <String, WebSocket>{};
    addTearDown(() => server.close(force: true));
    server.listen((request) async {
      if (!WebSocketTransformer.isUpgradeRequest(request)) {
        request.response.statusCode = HttpStatus.notFound;
        await request.response.close();
        return;
      }
      final socket = await WebSocketTransformer.upgrade(request);
      String? role;
      socket.listen((Object? raw) {
        final Object? decoded;
        try {
          decoded = jsonDecode(
            raw is String ? raw : utf8.decode(raw as List<int>),
          );
        } on Object {
          return;
        }
        if (decoded is! Map) {
          return;
        }
        final frame = Map<String, dynamic>.from(decoded);
        final type = frame['type'];
        if (type == HubFrameType.relayAttach) {
          role = frame['role'] as String?;
          if (role == HubRelayRole.hub) {
            hubSocket = socket;
          } else {
            final peer = frame['peerId'];
            if (peer is String && peer.isNotEmpty) {
              peerSockets[peer] = socket;
              hubSocket?.add(jsonEncode(HubProtocol.relayPeerJoined(peer)));
            }
          }
          return;
        }
        if (type == HubFrameType.relayEnvelope) {
          final targetPeer = frame['peerId'];
          if (role == HubRelayRole.hub) {
            if (targetPeer is String) {
              peerSockets[targetPeer]?.add(jsonEncode(frame));
            }
          } else {
            hubSocket?.add(jsonEncode(frame));
          }
        }
      });
    });

    final temp = Directory.systemTemp.createTempSync('hub_daemon_relay_');
    final daemon = HubDaemon(
      paths: HubPaths(temp.path),
      enableChat: false,
      taskSweepInterval: null,
      enableRelay: true,
      relayEndpoint: Uri.parse('ws://127.0.0.1:${server.port}/api/hub/relay'),
      clock: () => now,
    );
    await daemon.start(primaryTerminalId: 'term_primary');
    addTearDown(() async {
      await daemon.stop();
      if (temp.existsSync()) {
        temp.deleteSync(recursive: true);
      }
    });
    expect(daemon.relayConnector, isNotNull);
    expect(daemon.relayConnector!.isConnected, isTrue);
    expect(
      (daemon.status()['relay'] as Map<String, dynamic>)['connected'],
      isTrue,
    );

    final hubId = daemon.identity!.hubId;
    final hubKeys = daemon.identityKeys!;
    final clientKeys = await HubIdentityKeys.generate();
    daemon.peerStore!.pair(
      peerId: 'phone_relay',
      kind: 'mobile',
      name: '手机',
      platform: 'harmonyos',
      publicKey: clientKeys.signingPublicKeyBase64,
      keyId: clientKeys.keyId,
    );
    final clientConnector = HubRelayConnector(
      hubId: hubId,
      endpoint: Uri.parse('ws://127.0.0.1:${server.port}/api/hub/relay'),
      role: HubRelayRole.client,
      peerId: 'phone_relay',
      deviceId: 'phone_relay',
      random: Random(31),
    );
    addTearDown(clientConnector.close);
    await clientConnector.start();
    final clientSession = HubLinkSession.forPeer(
      channel: clientConnector.peerChannel('phone_relay'),
      identity: clientKeys,
      hubId: hubId,
      hubPublicKey: hubKeys.signingPublicKeyBase64,
      deviceId: 'phone_relay',
      transport: HubLinkTransport.relay,
      purpose: 'lan',
      clock: () => now,
      random: Random(32),
    );
    addTearDown(clientSession.close);
    await clientSession.start();
    expect(
      await clientSession.ready.timeout(const Duration(seconds: 5)),
      isTrue,
    );
    await _waitUntil(
      () => daemon.linkManager!.isOnline('phone_relay'),
      reason: '经中继上线',
    );
    final relay = daemon.status()['relay'] as Map<String, dynamic>;
    expect(relay['peers'], contains('phone_relay'));
    final peers = daemon.status()['peers'] as List<dynamic>;
    final snapshot = peers.cast<Map<String, dynamic>>().firstWhere(
      (item) => item['peerId'] == 'phone_relay',
    );
    expect(snapshot['online'], isTrue);
    expect(snapshot['transports'], contains('relay'));
  });
}
