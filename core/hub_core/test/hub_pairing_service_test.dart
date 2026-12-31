import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:lgroup_hub_core/hub_core.dart';
import 'package:test/test.dart';

class _FakePairingServer {
  late HttpServer _server;
  final Map<String, Map<String, dynamic>> codes =
      <String, Map<String, dynamic>>{};
  final List<Map<String, dynamic>> createRequests = <Map<String, dynamic>>[];
  final List<Map<String, dynamic>> claimRequests = <Map<String, dynamic>>[];
  final List<Map<String, dynamic>> joinRequests = <Map<String, dynamic>>[];
  int statusRequests = 0;
  int claimCount = 0;
  int _codeSeq = 0;
  bool rejectClaim = false;
  bool claimPending = false;
  int rejectStatusWith = 0;
  String expectedToken = 'hub-token';

  String get baseUrl => 'http://127.0.0.1:${_server.port}';

  Future<void> start() async {
    _server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _server.listen(_handle);
  }

  Future<void> close() async {
    await _server.close(force: true);
  }

  Future<String> _readText(HttpRequest request) async =>
      utf8.decoder.bind(request).join();

  void _json(HttpRequest request, int status, Map<String, dynamic> body) {
    request.response.statusCode = status;
    request.response.headers.contentType = ContentType.json;
    request.response.write(jsonEncode(body));
  }

  Future<Map<String, dynamic>> _body(HttpRequest request) async {
    final raw = await _readText(request);
    if (raw.trim().isEmpty) {
      return <String, dynamic>{};
    }
    final decoded = jsonDecode(raw);
    return decoded is Map
        ? Map<String, dynamic>.from(decoded)
        : <String, dynamic>{};
  }

  Future<void> _handle(HttpRequest request) async {
    try {
      final path = request.uri.path;
      if (path == '/api/hub/pair/join' && request.method == 'POST') {
        final body = await _body(request);
        joinRequests.add(body);
        final code = '${body['code'] ?? ''}'.trim();
        final entry = codes[code];
        if (entry == null) {
          _json(request, 404, <String, dynamic>{
            'error': 'pairing code not found',
            'code': 'not_found',
          });
          return;
        }
        if (entry['status'] != 'pending') {
          _json(request, 409, <String, dynamic>{
            'error': 'pairing code unavailable',
            'code': 'unavailable',
          });
          return;
        }
        final deviceId = '${body['deviceId'] ?? ''}'.trim();
        final deviceKey = '${body['deviceKey'] ?? ''}'.trim();
        entry['peer'] = <String, dynamic>{
          'peerId': deviceId,
          'publicKey': deviceKey,
          'keyId': '${body['keyId'] ?? ''}',
          'name': '${body['name'] ?? ''}',
          'platform': '${body['platform'] ?? ''}',
          'kind': '${body['kind'] ?? ''}',
        };
        entry['joined'] = true;
        entry['status'] = 'joined';
        _json(request, 200, <String, dynamic>{
          'hubId': entry['hubId'],
          'hubKey': entry['hubKey'],
          'hubKeyId': entry['hubKeyId'],
          'hubName': entry['hubName'],
          'expiresAt': entry['expiresAt'],
        });
        return;
      }
      final auth = request.headers.value('authorization');
      if (auth != 'Bearer $expectedToken') {
        _json(request, 401, <String, dynamic>{
          'error': 'unauthorized',
          'code': 'unauthorized',
        });
        return;
      }
      if (path == '/api/hub/pair/create' && request.method == 'POST') {
        final body = await _body(request);
        createRequests.add(body);
        final code = 'PAIR${++_codeSeq}';
        final expiresAt = DateTime.now()
            .toUtc()
            .add(const Duration(minutes: 10))
            .toIso8601String();
        codes[code] = <String, dynamic>{
          'hubId': body['hubId'],
          'hubKey': body['hubKey'],
          'hubKeyId': body['hubKeyId'] ?? '',
          'hubName': body['hubName'] ?? '',
          'expiresAt': expiresAt,
          'status': 'pending',
          'joined': false,
        };
        _json(request, 200, <String, dynamic>{
          'code': code,
          'expiresAt': expiresAt,
          'hubId': body['hubId'],
        });
        return;
      }
      if (path == '/api/hub/pair/status' && request.method == 'GET') {
        statusRequests++;
        if (rejectStatusWith != 0) {
          _json(request, rejectStatusWith, <String, dynamic>{
            'error': 'status rejected',
            'code': 'status_rejected',
          });
          return;
        }
        final code = request.uri.queryParameters['code'] ?? '';
        final entry = codes[code];
        if (entry == null) {
          _json(request, 404, <String, dynamic>{
            'error': 'pairing code not found',
            'code': 'not_found',
          });
          return;
        }
        _json(request, 200, <String, dynamic>{
          'status': entry['status'],
          'joined': entry['joined'] == true,
          'expiresAt': entry['expiresAt'],
        });
        return;
      }
      if (path == '/api/hub/pair/claim' && request.method == 'POST') {
        final body = await _body(request);
        claimRequests.add(body);
        claimCount++;
        if (rejectClaim) {
          _json(request, 409, <String, dynamic>{
            'error': 'claim rejected',
            'code': 'claim_rejected',
          });
          return;
        }
        final code = '${body['code'] ?? ''}'.trim();
        final entry = codes[code];
        if (entry == null) {
          _json(request, 404, <String, dynamic>{
            'error': 'pairing code not found',
            'code': 'not_found',
          });
          return;
        }
        final status = entry['status'];
        if (status == 'expired') {
          _json(request, 200, <String, dynamic>{'status': 'expired'});
          return;
        }
        if (status == 'consumed') {
          _json(request, 409, <String, dynamic>{
            'error': 'pairing code already consumed',
            'code': 'consumed',
          });
          return;
        }
        if (status != 'joined' || claimPending) {
          _json(request, 200, <String, dynamic>{'status': 'pending'});
          return;
        }
        final peer = Map<String, dynamic>.from(entry['peer'] as Map);
        entry['status'] = 'consumed';
        entry['joined'] = true;
        entry.remove('peer');
        _json(request, 200, <String, dynamic>{
          'status': 'approved',
          'peer': peer,
        });
        return;
      }
      _json(request, 404, <String, dynamic>{
        'error': 'not found',
        'code': 'not_found',
      });
    } finally {
      await request.response.close();
    }
  }
}

Future<void> _joinDevice(
  _FakePairingServer server,
  String code, {
  String deviceId = 'phone_ui',
  String deviceKey = 'phone-public-key-base64',
  String keyId = 'k_phone',
  String name = '手机',
  String platform = 'harmonyos',
  String kind = 'mobile',
}) async {
  final response = await http.post(
    Uri.parse('${server.baseUrl}/api/hub/pair/join'),
    headers: const <String, String>{'content-type': 'application/json'},
    body: jsonEncode(<String, dynamic>{
      'code': code,
      'deviceId': deviceId,
      'deviceKey': deviceKey,
      'keyId': keyId,
      'name': name,
      'platform': platform,
      'kind': kind,
    }),
  );
  expect(response.statusCode, 200, reason: response.body);
}

Future<void> _waitUntil(
  bool Function() condition, {
  Duration timeout = const Duration(seconds: 5),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (!condition()) {
    if (DateTime.now().isAfter(deadline)) {
      fail('等待条件超时');
    }
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
}

void main() {
  late Directory temp;
  late HubDatabase db;
  late HubPeerStore peerStore;
  late _FakePairingServer server;

  const hubId = 'hub_pair_test';
  final hubKey = base64Encode(List<int>.filled(32, 7));

  setUp(() async {
    temp = Directory.systemTemp.createTempSync('hub_pair_service_');
    db = HubDatabase.open(HubPaths(temp.path).databaseFile);
    peerStore = HubPeerStore(db);
    server = _FakePairingServer();
    await server.start();
  });

  tearDown(() async {
    await server.close();
    db.close();
    if (temp.existsSync()) {
      temp.deleteSync(recursive: true);
    }
  });

  HubPairingService service({
    DateTime Function()? clock,
    Duration pollInterval = Duration.zero,
    String token = 'hub-token',
  }) {
    return HubPairingService(
      endpoint: Uri.parse(server.baseUrl),
      headers: <String, dynamic>{'authorization': 'Bearer $token'},
      peerStore: peerStore,
      hubId: hubId,
      hubKey: hubKey,
      hubKeyId: 'k_hub',
      hubName: '客厅 Hub',
      clock: clock,
      pollInterval: pollInterval,
    );
  }

  test('create → join → claim 自动写入 trusted peer', () async {
    final client = service();
    addTearDown(client.dispose);
    final session = await client.createCode();
    expect(session.code, 'PAIR1');
    expect(session.hubId, hubId);
    expect(session.status, 'pending');
    expect(server.createRequests, hasLength(1));
    final createBody = server.createRequests.single;
    expect(createBody['hubId'], hubId);
    expect(createBody['hubKey'], hubKey);
    expect(createBody['hubKeyId'], 'k_hub');
    expect(createBody['hubName'], '客厅 Hub');

    await _joinDevice(server, session.code);
    expect(server.joinRequests.single['deviceId'], 'phone_ui');
    expect(server.joinRequests.single['kind'], 'mobile');

    final afterStatus = await client.pollNow();
    expect(afterStatus, isNotNull);
    expect(afterStatus!.status, 'consumed');
    expect(afterStatus.peer?['peerId'], 'phone_ui');
    expect(server.claimCount, 1);
    final peer = peerStore.find('phone_ui');
    expect(peer, isNotNull);
    expect(peer!.publicKey, 'phone-public-key-base64');
    expect(peer.keyId, 'k_phone');
    expect(peer.name, '手机');
    expect(peer.platform, 'harmonyos');
    expect(peer.kind, 'mobile');
    expect(peer.revoked, isFalse);

    // 已完成的会话不再重复认领。
    await client.pollNow();
    expect(server.claimCount, 1);
  });

  test('claim 返回 pending 时保持 joined，后续轮询再认领', () async {
    final client = service();
    addTearDown(client.dispose);
    final session = await client.createCode();
    await _joinDevice(server, session.code);
    server.claimPending = true;

    final pending = await client.pollNow();
    expect(pending!.status, 'joined');
    expect(peerStore.list(), isEmpty);
    expect(server.claimCount, 1);

    server.claimPending = false;
    final done = await client.pollNow();
    expect(done!.status, 'consumed');
    expect(peerStore.find('phone_ui'), isNotNull);
    expect(server.claimCount, 2);
  });

  test('自动轮询：设备 join 后无需显式 poll 即写入 trusted peer', () async {
    final client = service(pollInterval: const Duration(milliseconds: 30));
    addTearDown(client.dispose);
    final session = await client.createCode();
    await _joinDevice(server, session.code, deviceId: 'auto_dev');
    await _waitUntil(() => peerStore.find('auto_dev') != null);
    expect(client.activeSession?.status, 'consumed');
    expect(client.activeSession?.peer?['peerId'], 'auto_dev');
  });

  test('过期：本地时钟越界与服务端 expired 均停止认领', () async {
    var now = DateTime.now();
    final client = service(clock: () => now);
    addTearDown(client.dispose);
    final session = await client.createCode();
    await _joinDevice(server, session.code);
    now = now.add(const Duration(minutes: 11));

    final expired = await client.pollNow();
    expect(expired!.status, 'expired');
    expect(expired.error, contains('过期'));
    expect(peerStore.list(), isEmpty);
    expect(server.claimCount, 0);
    expect(server.statusRequests, 0);

    // 服务端标记过期同样收敛到 expired。
    final second = service();
    addTearDown(second.dispose);
    final session2 = await second.createCode();
    server.codes[session2.code]!['status'] = 'expired';
    server.codes[session2.code]!['joined'] = false;
    final serverExpired = await second.pollNow();
    expect(serverExpired!.status, 'expired');
    expect(peerStore.list(), isEmpty);
  });

  test('拒绝/鉴权失败抛出异常且不写入 peer', () async {
    final client = service();
    addTearDown(client.dispose);
    final session = await client.createCode();
    await _joinDevice(server, session.code);
    server.rejectClaim = true;

    await expectLater(
      client.pollNow(),
      throwsA(
        isA<HubPairingException>()
            .having((e) => e.code, 'code', 'claim_rejected')
            .having((e) => e.statusCode, 'statusCode', 409)
            .having((e) => e.terminal, 'terminal', isTrue),
      ),
    );
    expect(peerStore.list(), isEmpty);

    final badAuth = service(token: 'wrong-token');
    addTearDown(badAuth.dispose);
    await expectLater(
      badAuth.createCode(),
      throwsA(
        isA<HubPairingException>()
            .having((e) => e.code, 'code', 'unauthorized')
            .having((e) => e.statusCode, 'statusCode', 401),
      ),
    );

    final rejectedStatus = service();
    addTearDown(rejectedStatus.dispose);
    final session3 = await rejectedStatus.createCode();
    server.rejectStatusWith = 403;
    await expectLater(
      rejectedStatus.pollNow(),
      throwsA(isA<HubPairingException>()),
    );
    expect(server.codes[session3.code], isNotNull);
  });

  test('cancel 清理本地会话并停止轮询；statusForCode 可查询指定码', () async {
    final client = service();
    addTearDown(client.dispose);
    final session = await client.createCode();
    await _joinDevice(server, session.code, deviceId: 'cancel_dev');

    final external = service();
    addTearDown(external.dispose);
    final status = await external.statusForCode(session.code);
    expect(status['code'], session.code);
    expect(status['status'], 'consumed');
    expect(status['peer'], isA<Map>());
    expect(peerStore.find('cancel_dev'), isNotNull);

    final other = await external.createCode();
    expect(external.cancel(), isTrue);
    expect(external.activeSession, isNull);
    expect(await external.pollNow(), isNull);
    expect(external.cancel(), isFalse);
    expect(other.code, isNotEmpty);
  });
}
