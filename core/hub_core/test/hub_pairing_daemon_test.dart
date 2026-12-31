import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:lgroup_hub_core/hub_core.dart';
import 'package:test/test.dart';

class _PairingServer {
  late HttpServer _server;
  final Map<String, Map<String, dynamic>> codes =
      <String, Map<String, dynamic>>{};
  int _seq = 0;

  String get baseUrl => 'http://127.0.0.1:${_server.port}';

  Future<void> start() async {
    _server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _server.listen(_handle);
  }

  Future<void> close() async {
    await _server.close(force: true);
  }

  Future<void> _handle(HttpRequest request) async {
    try {
      final path = request.uri.path;
      final raw = await utf8.decoder.bind(request).join();
      final body = raw.trim().isEmpty
          ? <String, dynamic>{}
          : Map<String, dynamic>.from(jsonDecode(raw) as Map);
      if (path == '/api/hub/pair/join' && request.method == 'POST') {
        final entry = codes['${body['code'] ?? ''}'];
        if (entry == null) {
          _json(request, 404, <String, dynamic>{'code': 'not_found'});
          return;
        }
        entry['peer'] = <String, dynamic>{
          'peerId': body['deviceId'],
          'publicKey': body['deviceKey'],
          'keyId': body['keyId'] ?? '',
          'name': body['name'] ?? '',
          'platform': body['platform'] ?? '',
          'kind': body['kind'] ?? '',
        };
        entry['status'] = 'joined';
        entry['joined'] = true;
        _json(request, 200, <String, dynamic>{
          'hubId': entry['hubId'],
          'hubKey': entry['hubKey'],
        });
        return;
      }
      if (request.headers.value('authorization') != 'Bearer hub-token') {
        _json(request, 401, <String, dynamic>{'code': 'unauthorized'});
        return;
      }
      if (path == '/api/hub/pair/create' && request.method == 'POST') {
        final code = 'DCODE${++_seq}';
        final expiresAt = DateTime.now()
            .toUtc()
            .add(const Duration(minutes: 10))
            .toIso8601String();
        codes[code] = <String, dynamic>{
          'hubId': body['hubId'],
          'hubKey': body['hubKey'],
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
        final code = request.uri.queryParameters['code'] ?? '';
        final entry = codes[code];
        if (entry == null) {
          _json(request, 404, <String, dynamic>{'code': 'not_found'});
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
        final entry = codes['${body['code'] ?? ''}'];
        if (entry == null) {
          _json(request, 404, <String, dynamic>{'code': 'not_found'});
          return;
        }
        if (entry['status'] != 'joined') {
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
      _json(request, 404, <String, dynamic>{'code': 'not_found'});
    } finally {
      await request.response.close();
    }
  }

  void _json(HttpRequest request, int status, Map<String, dynamic> body) {
    request.response.statusCode = status;
    request.response.headers.contentType = ContentType.json;
    request.response.write(jsonEncode(body));
  }
}

void main() {
  late Directory temp;
  late _PairingServer server;
  late HubDaemon daemon;
  late HubPaths paths;

  setUp(() async {
    temp = Directory.systemTemp.createTempSync('hub_pair_daemon_');
    server = _PairingServer();
    await server.start();
    paths = HubPaths(temp.path);
    daemon = HubDaemon(
      paths: paths,
      taskSweepInterval: null,
      pairingEndpoint: Uri.parse(server.baseUrl),
      pairingHeaders: <String, dynamic>{'authorization': 'Bearer hub-token'},
      pairingHubName: '主卧 Hub',
      pairingPollInterval: Duration.zero,
    );
    await daemon.start(primaryTerminalId: 'term_pair');
  });

  tearDown(() async {
    await daemon.stop();
    await server.close();
    if (temp.existsSync()) {
      temp.deleteSync(recursive: true);
    }
  });

  test('控制命令 hub.pair.code / status / cancel 自动认领并写入 peer', () async {
    final client = HubControlClient(paths);
    addTearDown(client.close);

    final created = await client.invoke('hub.pair.code');
    final code = '${created['code']}';
    expect(code, 'DCODE1');
    expect(created['hubId'], daemon.identity!.hubId);
    expect(created['status'], 'pending');
    expect(created['expiresAtMs'], isA<int>());

    final pending = await client.invoke('hub.pair.status');
    expect(pending['status'], 'pending');

    final join = await http.post(
      Uri.parse('${server.baseUrl}/api/hub/pair/join'),
      headers: const <String, String>{'content-type': 'application/json'},
      body: jsonEncode(<String, dynamic>{
        'code': code,
        'deviceId': 'dev_1',
        'deviceKey': 'dev-key-base64',
        'keyId': 'k_dev',
        'name': '书房分身',
        'platform': 'linux',
        'kind': 'satellite',
      }),
    );
    expect(join.statusCode, 200);

    final consumed = await client.invoke(
      'hub.pair.status',
      args: <String, dynamic>{'code': code},
    );
    expect(consumed['status'], 'consumed');
    expect(consumed['peer'], isA<Map>());
    final peer = daemon.peerStore!.find('dev_1');
    expect(peer, isNotNull);
    expect(peer!.publicKey, 'dev-key-base64');
    expect(peer.kind, 'satellite');

    final list = await client.invoke('hub.peers.list');
    expect((list['peers'] as List).length, 1);

    final second = await client.invoke('hub.pair.code');
    expect('${second['code']}', 'DCODE2');
    final cancelled = await client.invoke('hub.pair.cancel');
    expect(cancelled['cancelled'], isTrue);
    final idle = await client.invoke('hub.pair.status');
    expect(idle['status'], 'idle');
  });

  test('CLI pair code / status / cancel 经控制端点转发', () async {
    final codeOut = StringBuffer();
    expect(
      await runHubCli(
        <String>[
          'pair',
          'code',
          '--hub-name',
          'CLI Hub',
          '--data-dir',
          temp.path,
        ],
        out: codeOut,
        err: StringBuffer(),
      ),
      0,
    );
    expect(codeOut.toString(), contains('"code": "DCODE1"'));
    expect(codeOut.toString(), contains('"status": "pending"'));

    final statusOut = StringBuffer();
    expect(
      await runHubCli(
        <String>['pair', 'status', '--data-dir', temp.path],
        out: statusOut,
        err: StringBuffer(),
      ),
      0,
    );
    expect(statusOut.toString(), contains('"status": "pending"'));

    final cancelOut = StringBuffer();
    expect(
      await runHubCli(
        <String>['pair', 'cancel', '--data-dir', temp.path],
        out: cancelOut,
        err: StringBuffer(),
      ),
      0,
    );
    expect(cancelOut.toString(), contains('"cancelled": true'));
  });

  test('未配置会合端点时 hub.pair.code 返回明确错误', () async {
    final otherTemp = Directory.systemTemp.createTempSync('hub_pair_unset_');
    addTearDown(() {
      if (otherTemp.existsSync()) {
        otherTemp.deleteSync(recursive: true);
      }
    });
    final otherPaths = HubPaths(otherTemp.path);
    final plain = HubDaemon(paths: otherPaths, taskSweepInterval: null);
    await plain.start(primaryTerminalId: 'term_plain');
    addTearDown(plain.stop);
    final client = HubControlClient(otherPaths);
    addTearDown(client.close);
    await expectLater(
      client.invoke('hub.pair.code'),
      throwsA(
        isA<HubControlException>().having(
          (e) => e.code,
          'code',
          'pairing_unavailable',
        ),
      ),
    );
  });
}
