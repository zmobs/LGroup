import 'dart:convert';

import 'package:lgroup_chat_core/lgroup_chat_core.dart';
import 'package:test/test.dart';

final String _digest = 'a' * 64;
final String _digestB = '0123456789abcdef' * 4;

void main() {
  group('握手帧', () {
    test('helloFromHub 字段金色', () {
      final frame = HubProtocol.helloFromHub(
        hubId: 'hub_1',
        hubKey: 'hub-pub',
        nonceH: 'nonce-h',
        ts: 1700000000000,
      );
      expect(frame, <String, dynamic>{
        'type': 'hub_hello',
        'v': 1,
        'proto': 1,
        'hubId': 'hub_1',
        'hubKey': 'hub-pub',
        'nonceH': 'nonce-h',
        'ts': 1700000000000,
      });
    });

    test('helloFromPeer 携带 profile 副本', () {
      final profile = <String, dynamic>{
        'platform': 'linux',
        'kind': 'satellite',
      };
      final frame = HubProtocol.helloFromPeer(
        deviceId: 'dev_1',
        keyId: 'k1',
        deviceKey: 'dev-pub',
        nonceD: 'nonce-d',
        ts: 42,
        profile: profile,
      );
      profile['platform'] = 'mutated';
      expect(frame['type'], 'hub_hello');
      expect(frame['deviceId'], 'dev_1');
      expect(frame['keyId'], 'k1');
      expect(frame['deviceKey'], 'dev-pub');
      expect(frame['nonceD'], 'nonce-d');
      expect(frame['ts'], 42);
      expect((frame['profile'] as Map<String, dynamic>)['platform'], 'linux');
    });

    test('hubAuth 拒绝非法 role', () {
      expect(
        () => HubProtocol.hubAuth(role: 'admin', sig: 'sig'),
        throwsA(
          isA<HubProtocolException>().having(
            (HubProtocolException e) => e.code,
            'code',
            'bad_frame',
          ),
        ),
      );
      final frame = HubProtocol.hubAuth(role: 'hub', sig: 'sig', keyId: 'k1');
      expect(frame, <String, dynamic>{
        'type': 'hub_auth',
        'v': 1,
        'role': 'hub',
        'sig': 'sig',
        'keyId': 'k1',
      });
    });

    test('hubReady 与 hubError', () {
      final ready = HubProtocol.hubReady(
        sessionId: 'sess_1',
        hubId: 'hub_1',
        resume: true,
        seq: 12,
        negotiated: <String, dynamic>{'cipher': 'xchacha20-poly1305'},
      );
      expect(ready['type'], 'hub_ready');
      expect(ready['sessionId'], 'sess_1');
      expect(ready['resume'], true);
      expect(ready['seq'], 12);
      expect(ready['heartbeatSec'], kHubHeartbeatSeconds);
      expect(ready['negotiated'], <String, dynamic>{
        'cipher': 'xchacha20-poly1305',
      });

      expect(
        () => HubProtocol.hubReady(
          sessionId: 's',
          hubId: 'h',
          resume: false,
          seq: -1,
        ),
        throwsA(isA<HubProtocolException>()),
      );

      final error = HubProtocol.hubError(
        code: HubErrorCode.protocolVersion,
        message: 'bad proto',
        fatal: false,
      );
      expect(error, <String, dynamic>{
        'type': 'hub_error',
        'v': 1,
        'code': 'protocol_version',
        'message': 'bad proto',
        'fatal': false,
      });
    });
  });

  group('中继帧', () {
    test('relayAttach 校验角色与 peerId', () {
      final hub = HubProtocol.relayAttach(role: 'hub', hubId: 'hub_1');
      expect(hub['role'], 'hub');
      expect(hub.containsKey('peerId'), isFalse);
      final client = HubProtocol.relayAttach(
        role: 'client',
        hubId: 'hub_1',
        peerId: 'peer_1',
        deviceId: 'dev_1',
      );
      expect(client['peerId'], 'peer_1');
      expect(client['deviceId'], 'dev_1');
      expect(
        () => HubProtocol.relayAttach(role: 'client', hubId: 'hub_1'),
        throwsA(isA<HubProtocolException>()),
      );
    });

    test('RelayEnvelope 字节往返且不透明', () {
      final payload = <int>[0, 1, 2, 250, 251, 252, 253, 254, 255];
      final envelope = RelayEnvelope(
        hubId: 'hub_1',
        peerId: 'peer_1',
        sid: 'sess_1',
        seq: 7,
        payload: payload,
      );
      final frame = envelope.toFrame();
      expect(frame['type'], 'relay_envelope');
      expect(frame['payload'], base64Encode(payload));

      final decoded = RelayEnvelope.parse(decodeHubFrame(envelope.encode()));
      expect(decoded.hubId, 'hub_1');
      expect(decoded.peerId, 'peer_1');
      expect(decoded.sid, 'sess_1');
      expect(decoded.seq, 7);
      expect(decoded.payload, payload);

      final withoutType = Map<String, dynamic>.of(frame)..remove('type');
      expect(RelayEnvelope.parse(withoutType).payload, payload);
    });

    test('RelayEnvelope 拒绝错误类型、非法 base64 与负 seq', () {
      expect(
        () => RelayEnvelope.parse(<String, dynamic>{
          'type': 'message',
          'hubId': 'h',
          'peerId': 'p',
          'sid': 's',
          'seq': 0,
          'payload': '',
        }),
        throwsA(isA<HubProtocolException>()),
      );
      expect(
        () => RelayEnvelope.parse(<String, dynamic>{
          'type': 'relay_envelope',
          'hubId': 'h',
          'peerId': 'p',
          'sid': 's',
          'seq': 0,
          'payload': '***not-base64***',
        }),
        throwsA(isA<HubProtocolException>()),
      );
      expect(
        () => RelayEnvelope(
          hubId: 'h',
          peerId: 'p',
          sid: 's',
          seq: -1,
          payload: const <int>[],
        ),
        throwsA(isA<HubProtocolException>()),
      );
    });

    test('路由事件帧', () {
      final state = HubProtocol.relayPeerState(
        hubId: 'hub_1',
        hubAttached: true,
        peers: const <String>['p1', 'p2'],
      );
      expect(state['peers'], <String>['p1', 'p2']);
      expect(state['hubAttached'], true);
      expect(HubProtocol.relayPeerJoined('p1')['type'], 'relay_peer_joined');
      expect(HubProtocol.relayPeerLeft('p1')['type'], 'relay_peer_left');
      expect(
        HubProtocol.relayPeerOffline(peerId: 'p1', reqId: 'r1')['reqId'],
        'r1',
      );
    });
  });

  group('附件分块帧', () {
    test('put 流程与 base64 数据', () {
      final begin = HubProtocol.blobPutBegin(blobId: _digest, size: 10);
      expect(begin['blobId'], _digest);
      expect(begin['size'], 10);
      expect(begin['chunkSize'], kHubBlobChunkSize);

      final chunk = HubProtocol.blobPutChunk(
        blobId: _digest,
        index: 0,
        data: <int>[1, 2, 3],
      );
      expect(chunk['index'], 0);
      expect(base64Decode(chunk['data'] as String), <int>[1, 2, 3]);

      final end = HubProtocol.blobPutEnd(blobId: _digest);
      expect(end['type'], 'blob_put_end');

      final ack = HubProtocol.blobPutAck(blobId: _digest, ok: true);
      expect(ack['ok'], true);
      expect(ack.containsKey('error'), isFalse);
      final failed = HubProtocol.blobPutAck(
        blobId: _digest,
        ok: false,
        error: HubErrorCode.blobDigestMismatch,
      );
      expect(failed['error'], 'blob_digest_mismatch');
    });

    test('get 流程与 abort', () {
      final begin = HubProtocol.blobGetBegin(blobId: _digestB);
      expect(begin['blobId'], _digestB);
      final chunk = HubProtocol.blobGetChunk(
        blobId: _digestB,
        index: 3,
        data: <int>[9],
        last: true,
      );
      expect(chunk['last'], true);
      expect(base64Decode(chunk['data'] as String), <int>[9]);
      final ack = HubProtocol.blobGetAck(
        blobId: _digestB,
        receivedBytes: 1,
        ok: true,
      );
      expect(ack['receivedBytes'], 1);
      expect(
        HubProtocol.blobAbort(blobId: _digestB, reason: 'cancelled')['reason'],
        'cancelled',
      );
    });

    test('拒绝非法摘要、超大块与空数据', () {
      expect(
        () => HubProtocol.blobGetBegin(blobId: 'not-a-digest'),
        throwsA(isA<HubProtocolException>()),
      );
      expect(
        () => HubProtocol.blobPutBegin(
          blobId: _digest,
          size: 1,
          chunkSize: kHubBlobMaxChunkBytes + 1,
        ),
        throwsA(isA<HubProtocolException>()),
      );
      expect(
        () => HubProtocol.blobPutChunk(
          blobId: _digest,
          index: 0,
          data: List<int>.filled(kHubBlobMaxChunkBytes + 1, 1),
        ),
        throwsA(isA<HubProtocolException>()),
      );
      expect(
        () => HubProtocol.blobPutChunk(
          blobId: _digest,
          index: 0,
          data: const <int>[],
        ),
        throwsA(isA<HubProtocolException>()),
      );
    });
  });

  group('备份帧与通用解码', () {
    test('backupPush 校验条目并规范化', () {
      final items = <Map<String, dynamic>>[
        <String, dynamic>{
          'entity': 'messages',
          'id': 'm_1',
          'op': 'upsert',
          'rev': 3,
          'ciphertext': 'ZW5j',
        },
      ];
      final push = HubProtocol.backupPush(
        batchId: 'b1',
        hubId: 'hub_1',
        prevCursor: 5,
        items: items,
      );
      expect(push['items'], items);
      final ack = HubProtocol.backupAck(
        batchId: 'b1',
        accepted: 1,
        cursor: 6,
        rejected: <Map<String, dynamic>>[
          <String, dynamic>{'id': 'x', 'reason': 'rev_conflict'},
        ],
      );
      expect(ack['rejected'], hasLength(1));

      expect(
        () => HubProtocol.backupPush(
          batchId: 'b1',
          hubId: 'hub_1',
          prevCursor: 0,
          items: <Map<String, dynamic>>[
            <String, dynamic>{
              'entity': 'messages',
              'id': 'm_1',
              'op': 'upsert',
            },
          ],
        ),
        throwsA(isA<HubProtocolException>()),
      );
    });

    test('decodeHubFrame 拒绝坏 JSON / 非对象 / 缺 type', () {
      expect(
        () => decodeHubFrame('not json'),
        throwsA(
          isA<HubProtocolException>().having(
            (HubProtocolException e) => e.code,
            'code',
            'bad_frame',
          ),
        ),
      );
      expect(() => decodeHubFrame('[]'), throwsA(isA<HubProtocolException>()));
      expect(
        () => decodeHubFrame(jsonEncode(<String, dynamic>{'a': 1})),
        throwsA(isA<HubProtocolException>()),
      );
      final frame = decodeHubFrame(
        jsonEncode(<String, dynamic>{'type': 'hub_hello', 'futureField': 1}),
      );
      expect(frame['futureField'], 1);
    });

    test('ensureHubProtocol 主版本不一致抛 protocol_version', () {
      expect(() => ensureHubProtocol(kHubProtocolMajor), returnsNormally);
      expect(
        () => ensureHubProtocol(kHubProtocolMajor + 1),
        throwsA(
          isA<HubProtocolException>().having(
            (HubProtocolException e) => e.code,
            'code',
            'protocol_version',
          ),
        ),
      );
    });

    test('帧类型清单无重复', () {
      expect(HubFrameType.all.toSet(), hasLength(HubFrameType.all.length));
    });
  });
}
