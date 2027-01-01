import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:lgroup_hub_core/hub_core.dart';
import 'package:test/test.dart';

class _MemoryLinkChannel implements HubLinkChannel {
  final StreamController<Map<String, dynamic>> _incomingController =
      StreamController<Map<String, dynamic>>.broadcast();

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
    await peer?.deliver(Map<String, dynamic>.from(frame));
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
  late Directory temp;
  late HubDatabase db;
  late HubEventBus events;
  late HubSatelliteStore store;
  late HubPeerStore peerStore;
  var now = 1700000000000;

  DateTime clock() => DateTime.fromMillisecondsSinceEpoch(now);

  setUp(() {
    now = 1700000000000;
    temp = Directory.systemTemp.createTempSync('hub_satellites_');
    db = HubDatabase.open(HubPaths(temp.path).databaseFile);
    events = HubEventBus();
    store = HubSatelliteStore(db, events: events, clock: clock);
    peerStore = HubPeerStore(db, events: events, clock: clock);
  });

  tearDown(() async {
    await events.close();
    db.close();
    if (temp.existsSync()) {
      temp.deleteSync(recursive: true);
    }
  });

  test('新建分身返回一次性 join code，消费后绑定 deviceId 且码不可重用', () async {
    final created = store.create(
      label: 'Mac mini',
      platform: 'macos',
      arch: 'arm64',
    );
    expect(created.satellite.id, startsWith('sat_'));
    expect(created.joinCode, isNotEmpty);
    expect(created.satellite.deviceId, isNull);
    expect(created.satellite.joinUsedAt, isNull);

    final accepted = store.acceptJoin(
      code: created.joinCode,
      deviceId: 'dev_001',
    );
    expect(accepted, isNotNull);
    expect(accepted!.deviceId, 'dev_001');
    expect(accepted.joinUsedAt, now);

    // 同一个码不能再被另一台设备使用。
    expect(
      store.acceptJoin(code: created.joinCode, deviceId: 'dev_002'),
      isNull,
    );
    // 已绑定记录不能换绑到其他设备。
    expect(store.findByDeviceId('dev_001')?.id, created.satellite.id);
  });

  test('join code 过期或旋转后旧码失效', () async {
    final created = store.create(label: '云服务器', platform: 'linux');
    now += HubJoinCode.defaultTtl.inMilliseconds + 1;
    expect(
      store.acceptJoin(code: created.joinCode, deviceId: 'dev_exp'),
      isNull,
    );

    final rotated = store.rotateJoinCode(created.satellite.id);
    expect(rotated, isNotNull);
    expect(rotated!.joinCode, isNot(created.joinCode));
    final accepted = store.acceptJoin(
      code: rotated.joinCode,
      deviceId: 'dev_new',
    );
    expect(accepted?.deviceId, 'dev_new');
  });

  test('Hub 入站握手可凭 join 字段完成本地 pin 与分身绑定', () async {
    final hubKeys = await HubIdentityKeys.generate();
    final peerKeys = await HubIdentityKeys.generate();
    const hubId = 'hub_join';
    const deviceId = 'dev_join_1';
    final created = store.create(label: '书房分身', platform: 'linux');

    bool? accepted = false;
    final pair = _channelPair();
    final hubSession = HubLinkSession.forHubInbound(
      channel: pair.hub,
      identity: hubKeys,
      hubId: hubId,
      peerLookup: peerStore.find,
      joinAcceptor: (request) async {
        final satellite = store.acceptJoin(
          code: request.code,
          deviceId: request.deviceId,
        );
        if (satellite == null) {
          return null;
        }
        accepted = true;
        return peerStore.pair(
          peerId: request.deviceId,
          kind: request.kind,
          publicKey: request.publicKey,
          keyId: request.keyId,
          name: request.name,
          platform: request.platform,
          profile: request.profile,
        );
      },
      clock: clock,
      random: Random(1),
    );
    final peerSession = HubLinkSession.forPeer(
      channel: pair.peer,
      identity: peerKeys,
      hubId: hubId,
      hubPublicKey: hubKeys.signingPublicKeyBase64,
      deviceId: deviceId,
      profile: const <String, dynamic>{'kind': 'satellite'},
      join: <String, dynamic>{
        'code': created.joinCode,
        'name': '书房分身',
        'platform': 'linux',
        'kind': 'satellite',
      },
      clock: clock,
      random: Random(2),
    );

    final peerReady = peerSession.ready;
    final hubReady = hubSession.ready;
    await peerSession.start();
    await hubSession.start();
    expect(await hubReady.timeout(const Duration(seconds: 5)), isTrue);
    expect(await peerReady.timeout(const Duration(seconds: 5)), isTrue);
    expect(accepted, isTrue);

    final pinned = peerStore.find(deviceId);
    expect(pinned, isNotNull);
    expect(pinned!.publicKey, peerKeys.signingPublicKeyBase64);
    final satellite = store.findByDeviceId(deviceId);
    expect(satellite, isNotNull);
    expect(satellite!.id, created.satellite.id);
    expect(satellite.joinUsedAt, now);

    await peerSession.close();
    await hubSession.close();
  });

  test('错误 join code 被拒绝，不写 pin 不绑定', () async {
    final hubKeys = await HubIdentityKeys.generate();
    final peerKeys = await HubIdentityKeys.generate();
    final created = store.create(label: '书房分身', platform: 'linux');
    final pair = _channelPair();
    final hubSession = HubLinkSession.forHubInbound(
      channel: pair.hub,
      identity: hubKeys,
      hubId: 'hub_join_bad',
      peerLookup: peerStore.find,
      joinAcceptor: (request) async {
        final satellite = store.acceptJoin(
          code: request.code,
          deviceId: request.deviceId,
        );
        if (satellite == null) {
          return null;
        }
        return peerStore.pair(
          peerId: request.deviceId,
          kind: request.kind,
          publicKey: request.publicKey,
          keyId: request.keyId,
          name: request.name,
          platform: request.platform,
          profile: request.profile,
        );
      },
      clock: clock,
      random: Random(3),
    );
    final peerSession = HubLinkSession.forPeer(
      channel: pair.peer,
      identity: peerKeys,
      hubId: 'hub_join_bad',
      hubPublicKey: hubKeys.signingPublicKeyBase64,
      deviceId: 'dev_bad',
      join: <String, dynamic>{
        'code': 'wrong-code-1234',
        'name': '书房分身',
        'platform': 'linux',
        'kind': 'satellite',
      },
      clock: clock,
      random: Random(4),
    );
    final peerReady = peerSession.ready;
    final hubReady = hubSession.ready;
    await peerSession.start();
    await hubSession.start();
    expect(await hubReady.timeout(const Duration(seconds: 5)), isFalse);
    expect(await peerReady.timeout(const Duration(seconds: 5)), isFalse);
    expect(peerStore.find('dev_bad'), isNull);
    expect(store.findByDeviceId('dev_bad'), isNull);
    // 原记录仍未使用，join code 仍可被合法设备消费。
    expect(
      store.acceptJoin(code: created.joinCode, deviceId: 'dev_ok')?.deviceId,
      'dev_ok',
    );
    await peerSession.close();
    await hubSession.close();
  });
}
