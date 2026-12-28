import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:lgroup_chat_core/lgroup_chat_core.dart';
import 'package:lgroup_hub_core/hub_core.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  group('设备密钥与凭据文件', () {
    test('生成、签名验签与篡改拒绝', () async {
      final keys = await HubIdentityKeys.generate();
      expect(keys.signingPublicKeyBase64, isNotEmpty);
      expect(keys.agreementPublicKeyBase64, isNotEmpty);
      expect(keys.keyId, hasLength(16));

      final sig = await keys.signString('transcript-v1');
      expect(
        await HubIdentityKeys.verifyString(
          'transcript-v1',
          sig,
          keys.signingPublicKeyBase64,
        ),
        isTrue,
      );
      expect(
        await HubIdentityKeys.verifyString(
          'transcript-v2',
          sig,
          keys.signingPublicKeyBase64,
        ),
        isFalse,
      );
      final other = await HubIdentityKeys.generate();
      expect(
        await HubIdentityKeys.verifyString(
          'transcript-v1',
          sig,
          other.signingPublicKeyBase64,
        ),
        isFalse,
      );
      expect(
        await HubIdentityKeys.verifyString('x', 'not-base64', 'also-bad'),
        isFalse,
      );
    });

    test('HubKeyStore 首次生成、重启恢复同一身份、损坏文件报错不覆盖', () async {
      final temp = Directory.systemTemp.createTempSync('hub_keys_');
      addTearDown(() {
        if (temp.existsSync()) {
          temp.deleteSync(recursive: true);
        }
      });
      final file = File(p.join(temp.path, 'hub', 'identity.json'));
      final store = HubKeyStore(file);
      final first = await store.loadOrCreate();
      expect(file.existsSync(), isTrue);

      final reloaded = await HubKeyStore(file).loadOrCreate();
      expect(reloaded.keyId, first.keyId);
      expect(reloaded.signingPublicKeyBase64, first.signingPublicKeyBase64);
      expect(reloaded.agreementPublicKeyBase64, first.agreementPublicKeyBase64);

      await file.writeAsString('{broken');
      await expectLater(
        HubKeyStore(file).loadOrCreate(),
        throwsA(isA<HubKeyStoreException>()),
      );
      expect(await file.readAsString(), '{broken');
    });
  });

  group('信任根 trusted_peers', () {
    test('配对写入、pin 校验、最近在线、撤销与重新配对', () async {
      final temp = Directory.systemTemp.createTempSync('hub_peers_');
      final db = HubDatabase.open(HubPaths(temp.path).databaseFile);
      final events = HubEventBus();
      var now = 1000;
      final store = HubPeerStore(
        db,
        events: events,
        clock: () => DateTime.fromMillisecondsSinceEpoch(now),
      );
      addTearDown(() async {
        await events.close();
        db.close();
        if (temp.existsSync()) {
          temp.deleteSync(recursive: true);
        }
      });

      final received = <String>[];
      final sub = events.stream.listen((e) => received.add('${e['type']}'));
      addTearDown(sub.cancel);

      final paired = store.pair(
        peerId: 'dev_1',
        kind: 'satellite',
        name: '书房分身',
        platform: 'linux',
        publicKey: 'peer-pub',
        keyId: 'k1',
        profile: <String, dynamic>{'version': '0.1.0'},
      );
      expect(paired.pairedAtMs, 1000);
      expect(paired.revoked, isFalse);
      expect(store.list().single.peerId, 'dev_1');
      expect(
        store.verifyPin('dev_1', publicKey: 'peer-pub', keyId: 'k1'),
        isNotNull,
      );
      expect(
        store.verifyPin('dev_1', publicKey: 'other-pub', keyId: 'k1'),
        isNull,
      );
      expect(
        store.verifyPin('dev_1', publicKey: 'peer-pub', keyId: 'k2'),
        isNull,
      );

      now = 2000;
      final touched = store.touchLastSeen(
        'dev_1',
        profile: <String, dynamic>{'version': '0.2.0'},
      );
      expect(touched!.lastSeenAtMs, 2000);
      expect(touched.profile['version'], '0.2.0');

      now = 3000;
      expect(store.revoke('dev_1'), isTrue);
      expect(store.find('dev_1')!.revoked, isTrue);
      expect(store.list(), isEmpty);
      expect(store.list(includeRevoked: true), hasLength(1));
      expect(store.verifyPin('dev_1', publicKey: 'peer-pub'), isNull);
      expect(store.revoke('dev_1'), isFalse);

      final repaired = store.pair(
        peerId: 'dev_1',
        kind: 'satellite',
        publicKey: 'peer-pub-2',
        keyId: 'k2',
      );
      expect(repaired.revoked, isFalse);
      expect(repaired.publicKey, 'peer-pub-2');
      expect(store.verifyPin('dev_1', publicKey: 'peer-pub-2'), isNotNull);
      expect(store.remove('dev_1'), isTrue);
      expect(store.remove('dev_1'), isFalse);
      expect(received.where((type) => type == 'peers.updated').length, 4);
    });

    test('非法配对参数被拒绝', () async {
      final temp = Directory.systemTemp.createTempSync('hub_peers_bad_');
      final db = HubDatabase.open(HubPaths(temp.path).databaseFile);
      final store = HubPeerStore(db);
      addTearDown(() {
        db.close();
        if (temp.existsSync()) {
          temp.deleteSync(recursive: true);
        }
      });
      expect(
        () => store.pair(peerId: '', kind: 'satellite', publicKey: 'pk'),
        throwsArgumentError,
      );
      expect(
        () => store.pair(peerId: 'p', kind: '', publicKey: 'pk'),
        throwsArgumentError,
      );
      expect(
        () => store.pair(peerId: 'p', kind: 'satellite', publicKey: ''),
        throwsArgumentError,
      );
    });
  });

  group('HubLink 握手与会话加密', () {
    const hubId = 'hub_1';
    const deviceId = 'dev_1';

    HubHandshake buildHub(
      HubIdentityKeys hubKeys,
      HubIdentityKeys peerKeys, {
      DateTime? now,
      Duration skew = const Duration(minutes: 5),
      int seed = 1,
    }) => HubHandshake(
      role: HubHandshakeRole.hub,
      identity: hubKeys,
      hubId: hubId,
      deviceId: deviceId,
      hubPublicKey: hubKeys.signingPublicKeyBase64,
      peerPublicKey: peerKeys.signingPublicKeyBase64,
      peerKeyId: peerKeys.keyId,
      purpose: 'lan',
      clock: () => now ?? DateTime.fromMillisecondsSinceEpoch(1700000000000),
      clockSkew: skew,
      random: Random(seed),
    );

    HubHandshake buildPeer(
      HubIdentityKeys hubKeys,
      HubIdentityKeys peerKeys, {
      DateTime? now,
      Duration skew = const Duration(minutes: 5),
      int seed = 2,
      String? pinnedHubKey,
    }) => HubHandshake(
      role: HubHandshakeRole.peer,
      identity: peerKeys,
      hubId: hubId,
      deviceId: deviceId,
      hubPublicKey: pinnedHubKey ?? hubKeys.signingPublicKeyBase64,
      peerPublicKey: peerKeys.signingPublicKeyBase64,
      purpose: 'lan',
      profile: const <String, dynamic>{'kind': 'satellite', 'name': '分身'},
      clock: () => now ?? DateTime.fromMillisecondsSinceEpoch(1700000000000),
      clockSkew: skew,
      random: Random(seed),
    );

    Future<({HubHandshake hub, HubHandshake peer})> completeHandshake(
      HubIdentityKeys hubKeys,
      HubIdentityKeys peerKeys,
    ) async {
      final hub = buildHub(hubKeys, peerKeys);
      final peer = buildPeer(hubKeys, peerKeys);
      final helloH = await hub.start();
      expect(await peer.start(), isEmpty);
      final helloD = await peer.handleFrame(helloH.single);
      final hubAuth = await hub.handleFrame(helloD.single);
      final peerAuth = await peer.handleFrame(hubAuth.single);
      final hubReady = await hub.handleFrame(peerAuth.single);
      expect(await peer.handleFrame(hubReady.single), isEmpty);
      expect(hub.isComplete, isTrue);
      expect(peer.isComplete, isTrue);
      expect(hub.sessionId, isNotNull);
      expect(peer.sessionId, hub.sessionId);
      expect(hub.sessionCipher, isNotNull);
      expect(peer.sessionCipher, isNotNull);
      return (hub: hub, peer: peer);
    }

    test('双向 pin 握手成功，会话帧双向加密且重放/篡改被拒', () async {
      final hubKeys = await HubIdentityKeys.generate();
      final peerKeys = await HubIdentityKeys.generate();
      final pair = await completeHandshake(hubKeys, peerKeys);
      final hubCipher = pair.hub.sessionCipher!;
      final peerCipher = pair.peer.sessionCipher!;
      expect(hubCipher.sendDirection, 'h2p');
      expect(peerCipher.receiveDirection, 'h2p');

      final sealedH2P = await hubCipher.encryptFrame(<String, dynamic>{
        'type': 'message',
        'id': 'msg_1',
        'text': '来自主终端',
      });
      expect(sealedH2P['type'], 'hub_encrypted');
      expect(sealedH2P['dir'], 'h2p');
      expect(sealedH2P['seq'], 1);
      expect(sealedH2P.containsKey('text'), isFalse);
      final opened = await peerCipher.decryptFrame(sealedH2P);
      expect(opened['type'], 'message');
      expect(opened['text'], '来自主终端');

      // 重放同一帧：序号不递增被拒。
      await expectLater(
        peerCipher.decryptFrame(sealedH2P),
        throwsA(
          isA<HubProtocolException>().having(
            (HubProtocolException e) => e.code,
            'code',
            'auth_failed',
          ),
        ),
      );

      // Peer → Hub 反方向同样可解密。
      final sealedP2H = await peerCipher.encryptFrame(<String, dynamic>{
        'type': 'bot_task_result',
        'taskId': 'task_1',
      });
      expect(sealedP2H['dir'], 'p2h');
      final opened2 = await hubCipher.decryptFrame(sealedP2H);
      expect(opened2['taskId'], 'task_1');

      // 篡改密文：认证失败。
      final second = await hubCipher.encryptFrame(<String, dynamic>{
        'type': 'message',
        'text': '第二条',
      });
      final tamperedCipher = base64Decode(second['ciphertext'] as String);
      tamperedCipher[0] ^= 1;
      second['ciphertext'] = base64Encode(tamperedCipher);
      await expectLater(
        peerCipher.decryptFrame(second),
        throwsA(
          isA<HubProtocolException>().having(
            (HubProtocolException e) => e.code,
            'code',
            'auth_failed',
          ),
        ),
      );
    });

    test('Hub 公钥与本地 pin 不一致时拒绝', () async {
      final hubKeys = await HubIdentityKeys.generate();
      final peerKeys = await HubIdentityKeys.generate();
      final hub = buildHub(hubKeys, peerKeys);
      final helloH = await hub.start();
      final wrongPinPeer = buildPeer(
        hubKeys,
        peerKeys,
        pinnedHubKey: peerKeys.signingPublicKeyBase64,
      );
      await wrongPinPeer.start();
      await expectLater(
        wrongPinPeer.handleFrame(helloH.single),
        throwsA(
          isA<HubProtocolException>().having(
            (HubProtocolException e) => e.code,
            'code',
            'untrusted_peer',
          ),
        ),
      );
    });

    test('Peer 公钥与 Hub pin 不一致时拒绝', () async {
      final hubKeys = await HubIdentityKeys.generate();
      final peerKeys = await HubIdentityKeys.generate();
      final otherKeys = await HubIdentityKeys.generate();
      final hub = buildHub(hubKeys, otherKeys);
      final helloH = await hub.start();
      final peer = buildPeer(hubKeys, peerKeys);
      await peer.start();
      final helloD = await peer.handleFrame(helloH.single);
      await expectLater(
        hub.handleFrame(helloD.single),
        throwsA(
          isA<HubProtocolException>().having(
            (HubProtocolException e) => e.code,
            'code',
            'untrusted_peer',
          ),
        ),
      );
    });

    test('协议主版本不一致、时间戳超窗、签名被篡改分别拒绝', () async {
      final hubKeys = await HubIdentityKeys.generate();
      final peerKeys = await HubIdentityKeys.generate();

      // 协议版本
      final hub = buildHub(hubKeys, peerKeys);
      final helloH = await hub.start();
      final badProto = Map<String, dynamic>.from(helloH.single)
        ..['proto'] = kHubProtocolMajor + 1;
      final peer = buildPeer(hubKeys, peerKeys);
      await peer.start();
      await expectLater(
        peer.handleFrame(badProto),
        throwsA(
          isA<HubProtocolException>().having(
            (HubProtocolException e) => e.code,
            'code',
            'protocol_version',
          ),
        ),
      );

      // 时间戳超窗
      final oldPeer = buildPeer(hubKeys, peerKeys);
      await oldPeer.start();
      final oldHello = HubProtocol.helloFromHub(
        hubId: hubId,
        hubKey: hubKeys.signingPublicKeyBase64,
        nonceH: 'nonce-old',
        ts: DateTime.fromMillisecondsSinceEpoch(1700000000000)
            .subtract(const Duration(minutes: 10))
            .millisecondsSinceEpoch,
        purpose: 'lan',
        ephemeralKey: base64Encode(List<int>.filled(32, 0)),
      );
      await expectLater(
        oldPeer.handleFrame(oldHello),
        throwsA(
          isA<HubProtocolException>().having(
            (HubProtocolException e) => e.code,
            'code',
            'auth_failed',
          ),
        ),
      );

      // Hub 签名被篡改
      final hub2 = buildHub(hubKeys, peerKeys, seed: 3);
      final peer2 = buildPeer(hubKeys, peerKeys, seed: 4);
      final hello2H = await hub2.start();
      await peer2.start();
      final hello2D = await peer2.handleFrame(hello2H.single);
      final hubAuth = await hub2.handleFrame(hello2D.single);
      final tampered = Map<String, dynamic>.from(hubAuth.single)
        ..['sig'] = base64Encode(List<int>.filled(64, 0));
      await expectLater(
        peer2.handleFrame(tampered),
        throwsA(
          isA<HubProtocolException>().having(
            (HubProtocolException e) => e.code,
            'code',
            'auth_failed',
          ),
        ),
      );
    });
  });
}
