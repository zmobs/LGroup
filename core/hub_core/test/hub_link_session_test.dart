import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:lgroup_chat_core/lgroup_chat_core.dart';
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
  FutureOr<Map<String, dynamic>> Function(Map<String, dynamic> frame)?
  transform;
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
    var outbound = frame;
    final hook = transform;
    if (hook != null) {
      outbound = await hook(frame);
    }
    await peer?.deliver(outbound);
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

void main() {
  const hubId = 'hub_1';
  const deviceId = 'dev_1';
  final now = DateTime.fromMillisecondsSinceEpoch(1700000000000);

  ({
    HubLinkSession hub,
    HubLinkSession peer,
    _MemoryLinkChannel hubChannel,
    _MemoryLinkChannel peerChannel,
  })
  buildSessions(
    HubIdentityKeys hubKeys,
    HubIdentityKeys peerKeys, {
    String? pinnedHubKey,
    HubLinkTransport transport = HubLinkTransport.lan,
  }) {
    final pair = _channelPair();
    final trustedPeer = HubTrustedPeer(
      peerId: deviceId,
      kind: 'satellite',
      name: '书房分身',
      platform: 'linux',
      publicKey: peerKeys.signingPublicKeyBase64,
      keyId: peerKeys.keyId,
      profile: const <String, dynamic>{},
      pairedAtMs: 1,
    );
    final hubSession = HubLinkSession.forHub(
      channel: pair.hub,
      identity: hubKeys,
      hubId: hubId,
      peer: trustedPeer,
      transport: transport,
      purpose: 'lan',
      clock: () => now,
      random: Random(1),
    );
    final peerSession = HubLinkSession.forPeer(
      channel: pair.peer,
      identity: peerKeys,
      hubId: hubId,
      hubPublicKey: pinnedHubKey ?? hubKeys.signingPublicKeyBase64,
      deviceId: deviceId,
      transport: transport == HubLinkTransport.relay
          ? HubLinkTransport.relay
          : HubLinkTransport.lan,
      purpose: 'lan',
      profile: const <String, dynamic>{'kind': 'satellite'},
      clock: () => now,
      random: Random(2),
    );
    return (
      hub: hubSession,
      peer: peerSession,
      hubChannel: pair.hub,
      peerChannel: pair.peer,
    );
  }

  test('链路会话完成握手后业务帧走会话密文，双向收发', () async {
    final hubKeys = await HubIdentityKeys.generate();
    final peerKeys = await HubIdentityKeys.generate();
    final s = buildSessions(hubKeys, peerKeys);

    // Peer 先开始监听（等待 Hub hello），Hub 再启动握手。
    final peerReady = s.peer.ready;
    final hubReady = s.hub.ready;
    final hubFrames = <Map<String, dynamic>>[];
    final peerFrames = <Map<String, dynamic>>[];
    final hubSub = s.hub.frames.listen(hubFrames.add);
    final peerSub = s.peer.frames.listen(peerFrames.add);
    addTearDown(() async {
      await hubSub.cancel();
      await peerSub.cancel();
    });

    await s.peer.start();
    await s.hub.start();
    expect(await hubReady.timeout(const Duration(seconds: 5)), isTrue);
    expect(await peerReady.timeout(const Duration(seconds: 5)), isTrue);
    expect(s.hub.isReady, isTrue);
    expect(s.peer.isReady, isTrue);
    expect(s.hub.sessionId, isNotNull);
    expect(s.peer.sessionId, s.hub.sessionId);
    expect(s.hub.transport, HubLinkTransport.lan);
    expect(s.peer.deviceId, deviceId);

    // 握手阶段明文帧类型序列正确。
    expect(s.hubChannel.sent.map((frame) => frame['type']).toList(), <String>[
      'hub_hello',
      'hub_auth',
      'hub_ready',
    ]);
    expect(s.peerChannel.sent.map((frame) => frame['type']).toList(), <String>[
      'hub_hello',
      'hub_auth',
    ]);

    await s.hub.send(<String, dynamic>{
      'type': 'message',
      'id': 'msg_1',
      'text': '来自主终端',
    });
    await _waitUntil(() => peerFrames.length == 1, reason: 'Peer 收到解密后的业务帧');
    expect(peerFrames.single['type'], 'message');
    expect(peerFrames.single['text'], '来自主终端');

    // 线上传输的会话帧是 hub_encrypted，不暴露业务明文。
    final encrypted = s.hubChannel.sent.last;
    expect(encrypted['type'], 'hub_encrypted');
    expect(encrypted['dir'], 'h2p');
    expect(encrypted.containsKey('text'), isFalse);
    expect(encrypted.toString(), isNot(contains('来自主终端')));

    await s.peer.send(<String, dynamic>{
      'type': 'bot_task_result',
      'taskId': 'task_1',
      'status': 'success',
    });
    await _waitUntil(() => hubFrames.length == 1, reason: 'Hub 收到业务帧');
    expect(hubFrames.single['taskId'], 'task_1');
    expect(s.peerChannel.sent.last['dir'], 'p2h');

    await s.hub.close();
    expect(s.hub.state, HubLinkState.closed);
    await s.hub.done.timeout(const Duration(seconds: 2));
    await s.peer.close();
  });

  test('revoked pin 的 Peer 直接被拒绝建立 Hub 侧会话', () async {
    final hubKeys = await HubIdentityKeys.generate();
    final peerKeys = await HubIdentityKeys.generate();
    final pair = _channelPair();
    final revokedPeer = HubTrustedPeer(
      peerId: deviceId,
      kind: 'satellite',
      name: '旧分身',
      platform: 'linux',
      publicKey: peerKeys.signingPublicKeyBase64,
      keyId: peerKeys.keyId,
      profile: const <String, dynamic>{},
      pairedAtMs: 1,
      revokedAtMs: 2,
    );
    expect(
      () => HubLinkSession.forHub(
        channel: pair.hub,
        identity: hubKeys,
        hubId: hubId,
        peer: revokedPeer,
      ),
      throwsA(
        isA<HubProtocolException>().having(
          (HubProtocolException e) => e.code,
          'code',
          'untrusted_peer',
        ),
      ),
    );
  });

  test('Pin 不一致时握手失败并互发 hub_error，两边进入 error 状态', () async {
    final hubKeys = await HubIdentityKeys.generate();
    final peerKeys = await HubIdentityKeys.generate();
    final s = buildSessions(
      hubKeys,
      peerKeys,
      pinnedHubKey: peerKeys.signingPublicKeyBase64,
    );
    await s.peer.start();
    await s.hub.start();
    await _waitUntil(
      () => s.peer.state == HubLinkState.error,
      reason: 'Peer pin 不匹配失败',
    );
    await _waitUntil(
      () => s.hub.state == HubLinkState.error,
      reason: 'Hub 收到 hub_error 后失败',
    );
    expect(s.peer.lastError?.code, 'untrusted_peer');
    expect(s.hub.lastError?.code, 'untrusted_peer');
    expect(await s.peer.ready, isFalse);
    expect(
      s.peerChannel.sent.map((frame) => frame['type']),
      contains('hub_error'),
    );
  });

  test('会话帧被篡改时接收方认证失败并断开', () async {
    final hubKeys = await HubIdentityKeys.generate();
    final peerKeys = await HubIdentityKeys.generate();
    final s = buildSessions(hubKeys, peerKeys);
    await s.peer.start();
    await s.hub.start();
    expect(await s.hub.ready, isTrue);
    expect(await s.peer.ready, isTrue);
    final streamErrors = <Object>[];
    final sub = s.peer.frames.listen((_) {}, onError: streamErrors.add);
    addTearDown(sub.cancel);

    s.hubChannel.transform = (frame) {
      if (frame['type'] != HubFrameType.hubEncrypted) {
        return frame;
      }
      final tampered = Map<String, dynamic>.from(frame);
      final bytes = base64Decode('${tampered['ciphertext']}');
      bytes[0] ^= 0xff;
      tampered['ciphertext'] = base64Encode(bytes);
      return tampered;
    };
    await s.hub.send(<String, dynamic>{'type': 'message', 'text': 'hi'});
    await _waitUntil(
      () => s.peer.state == HubLinkState.error,
      reason: '篡改帧触发认证失败',
    );
    expect(s.peer.lastError?.code, 'auth_failed');
    await _waitUntil(() => streamErrors.isNotEmpty, reason: '帧流收到错误');
    expect(streamErrors.first, isA<HubProtocolException>());
  });

  test('relay 传输使用同一套握手与会话加密', () async {
    final hubKeys = await HubIdentityKeys.generate();
    final peerKeys = await HubIdentityKeys.generate();
    final s = buildSessions(
      hubKeys,
      peerKeys,
      transport: HubLinkTransport.relay,
    );
    final hubFrames = <Map<String, dynamic>>[];
    final sub = s.peer.frames.listen(hubFrames.add);
    addTearDown(sub.cancel);
    await s.peer.start();
    await s.hub.start();
    expect(await s.hub.ready, isTrue);
    expect(await s.peer.ready, isTrue);
    expect(s.hub.transport, HubLinkTransport.relay);
    expect(s.peer.transport, HubLinkTransport.relay);
    await s.hub.send(<String, dynamic>{'type': 'message', 'text': 'relay-ok'});
    await _waitUntil(() => hubFrames.length == 1);
    expect(hubFrames.single['text'], 'relay-ok');
    expect(s.hubChannel.sent.last['type'], 'hub_encrypted');

    // 握手未完成前发送业务帧直接拒绝。
    final idlePair = _channelPair();
    final idleHub = HubLinkSession.forHub(
      channel: idlePair.hub,
      identity: hubKeys,
      hubId: hubId,
      peer: HubTrustedPeer(
        peerId: deviceId,
        kind: 'satellite',
        name: '',
        platform: '',
        publicKey: peerKeys.signingPublicKeyBase64,
        keyId: peerKeys.keyId,
        profile: const <String, dynamic>{},
        pairedAtMs: 1,
      ),
    );
    await expectLater(
      idleHub.send(<String, dynamic>{'type': 'message'}),
      throwsA(isA<StateError>()),
    );
    await s.hub.close();
    await s.peer.close();
  });
}
