import 'dart:convert';
import 'dart:io';

import 'package:lgroup_hub_core/hub_core.dart';
import 'package:test/test.dart';

class _FakeBackupCloud {
  late HttpServer _server;
  final Map<String, Map<String, dynamic>> items =
      <String, Map<String, dynamic>>{};
  final List<Map<String, dynamic>> pushes = <Map<String, dynamic>>[];
  bool fail = false;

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

  Future<void> _handle(HttpRequest request) async {
    try {
      if (request.headers.value('authorization') != 'Bearer hub-token') {
        _json(request, 401, <String, dynamic>{
          'error': 'unauthorized',
          'code': 'unauthorized',
        });
        return;
      }
      final path = request.uri.path;
      if (path == '/api/hub/backup/push' && request.method == 'POST') {
        if (fail) {
          _json(request, 503, <String, dynamic>{
            'error': 'cloud temporarily unavailable',
            'code': 'unavailable',
          });
          return;
        }
        final body =
            jsonDecode(await _readText(request)) as Map<String, dynamic>;
        pushes.add(body);
        final rawItems = body['items'] as List? ?? const <dynamic>[];
        for (final raw in rawItems) {
          final item = Map<String, dynamic>.from(raw as Map);
          items['${item['entity']}|${item['id']}'] = item;
        }
        _json(request, 200, <String, dynamic>{
          'ok': true,
          'batchId': body['batchId'],
          'hubId': body['hubId'],
          'cursor': body['nextCursor'] ?? body['prevCursor'] ?? '',
          'accepted': rawItems.length,
          'idempotent': false,
          'at': DateTime.now().millisecondsSinceEpoch,
        });
        return;
      }
      if (path == '/api/hub/backup/pull' && request.method == 'POST') {
        final body =
            jsonDecode(await _readText(request)) as Map<String, dynamic>;
        _json(request, 200, <String, dynamic>{
          'ok': true,
          'hubId': body['hubId'],
          'cursor': '',
          'count': items.length,
          'items': items.values.toList(),
          'at': DateTime.now().millisecondsSinceEpoch,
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

void main() {
  group('HubBackupCrypto / HubBackupKeyStore', () {
    test('AES-256-GCM 加密解密、AAD 绑定与篡改/错密钥拒绝', () async {
      final key = HubBackupCrypto.generateKey();
      expect(key, hasLength(32));
      expect(HubBackupCrypto.keyIdOf(key), hasLength(16));
      final aad = HubBackupCrypto.aadFor(
        entity: 'messages',
        entityId: '1',
        op: 'upsert',
        rev: 1,
      );
      final cipher = await HubBackupCrypto.encryptItem(
        plaintext: utf8.encode('secret row payload'),
        key: key,
        aad: aad,
      );
      expect(
        String.fromCharCodes(cipher).contains('secret row'),
        isFalse,
        reason: '密文不应包含明文',
      );
      expect(
        utf8.decode(
          await HubBackupCrypto.decryptItem(
            ciphertext: cipher,
            key: key,
            aad: aad,
          ),
        ),
        'secret row payload',
      );

      final wrongAad = HubBackupCrypto.aadFor(
        entity: 'messages',
        entityId: '2',
        op: 'upsert',
        rev: 1,
      );
      await expectLater(
        HubBackupCrypto.decryptItem(
          ciphertext: cipher,
          key: key,
          aad: wrongAad,
        ),
        throwsA(
          isA<HubBackupException>().having(
            (HubBackupException e) => e.code,
            'code',
            'decrypt_failed',
          ),
        ),
      );
      final tampered = List<int>.of(cipher)..[cipher.length - 1] ^= 0xff;
      await expectLater(
        HubBackupCrypto.decryptItem(ciphertext: tampered, key: key, aad: aad),
        throwsA(isA<HubBackupException>()),
      );
      await expectLater(
        HubBackupCrypto.decryptItem(
          ciphertext: cipher,
          key: HubBackupCrypto.generateKey(),
          aad: aad,
        ),
        throwsA(isA<HubBackupException>()),
      );
    });

    test('密钥文件原子保存、加载复用且损坏不覆盖', () async {
      final temp = Directory.systemTemp.createTempSync('hub_backup_key_');
      addTearDown(() {
        if (temp.existsSync()) {
          temp.deleteSync(recursive: true);
        }
      });
      final store = HubBackupKeyStore(File('${temp.path}/backup.key.json'));
      final first = await store.loadOrCreate();
      final second = await store.loadOrCreate();
      expect(second, first);
      expect(await store.read(), first);

      await File('${temp.path}/backup.key.json').writeAsString('{bad');
      await expectLater(
        store.loadOrCreate(),
        throwsA(isA<HubBackupException>()),
      );
    });
  });

  group('HubBackupService', () {
    late Directory temp;
    late HubPaths paths;
    late HubDatabase db;
    late HubBackupKeyStore keyStore;
    late List<int> key;
    var now = 1_700_000_000_000;
    DateTime clock() => DateTime.fromMillisecondsSinceEpoch(now);

    setUp(() async {
      now = 1_700_000_000_000;
      temp = Directory.systemTemp.createTempSync('hub_backup_service_');
      paths = HubPaths(temp.path);
      paths.ensureCreated();
      db = HubDatabase.open(paths.databaseFile);
      db.ensureIdentity(primaryTerminalId: 'term_primary', nowMs: now);
      db.raw.execute(
        'INSERT INTO hub_memory (id, scope, text, created_at) VALUES (?, ?, ?, ?)',
        <Object?>['mem_1', 'room:main', 'remember secret alpha', now],
      );
      keyStore = HubBackupKeyStore(paths.backupKeyFile);
      key = await keyStore.loadOrCreate();
    });

    tearDown(() {
      if (!db.isClosed) {
        db.close();
      }
      if (temp.existsSync()) {
        temp.deleteSync(recursive: true);
      }
    });

    test('增量快照加密入队、幂等跳过、变更才新增并由 verify 解密校验', () async {
      final service = HubBackupService(
        db: db,
        hubId: 'hub_test',
        key: key,
        clock: clock,
      );
      final first = await service.runOnce(upload: false);
      final inserted = first['inserted'] as int;
      expect(inserted, greaterThan(0));
      expect(first['changes'], inserted);
      expect(first['pending'], inserted);

      final outboxRows = db.raw.select(
        'SELECT entity, entity_id, op, payload_json FROM backup_outbox',
      );
      expect(outboxRows, hasLength(inserted));
      final rawPayloads = outboxRows
          .map((row) => row['payload_json'] as String)
          .join('\n');
      expect(rawPayloads.contains('secret alpha'), isFalse);
      expect(rawPayloads.contains('remember secret'), isFalse);

      final state = db.raw.select(
        'SELECT key, value FROM backup_state ORDER BY key',
      );
      final stateMap = <String, String>{
        for (final row in state) row['key'] as String: row['value'] as String,
      };
      expect(stateMap['lastSnapshotAt'], '$now');
      expect(int.parse(stateMap['offset']!), inserted);
      expect(stateMap['pending'], '$inserted');
      expect(stateMap['error'], '');

      // 无变化再跑：不新增出站行（幂等、offset 不变）。
      now += 60000;
      final second = await service.runOnce(upload: false);
      expect(second['inserted'], 0);
      expect(second['offset'], inserted);
      expect(service.pendingCount(), inserted);
      final state2 = db.raw.select(
        "SELECT value FROM backup_state WHERE key = 'lastSnapshotAt'",
      );
      expect(state2.first['value'], '$now');
      final offset2 = db.raw.select(
        "SELECT value FROM backup_state WHERE key = 'offset'",
      );
      expect(offset2.first['value'], '$inserted');

      // 只增改变化的行：新增一条消息 + 删除一条 hub_memory。
      db.raw.execute(
        'INSERT INTO messages (id, sender_id, text, created_at, updated_at) '
        'VALUES (?, ?, ?, ?, ?)',
        <Object?>['msg_1', 'user_1', 'hello secret beta', now, now],
      );
      db.raw.execute('DELETE FROM hub_memory WHERE id = ?', <Object?>['mem_1']);
      now += 60000;
      final third = await service.runOnce(upload: false);
      expect(third['changes'], 2, reason: '一条 upsert + 一条 delete tombstone');
      expect(third['offset'], inserted + 2);
      expect(service.pendingCount(), inserted + 2);

      // 恢复前校验：解密 outbox 并可选导出明文逻辑行。
      final exportFile = '${temp.path}/restore-preview.json';
      final verified = await service.verify(exportPath: exportFile);
      expect(verified['ok'], isTrue);
      expect(verified['source'], 'outbox');
      expect(verified['items'], inserted + 2);
      expect(verified['rows'], inserted + 1);
      expect(verified['deletes'], 1);
      expect(verified['tables'], contains('messages'));
      expect(File(exportFile).existsSync(), isTrue);
      final exported = jsonDecode(
        File(exportFile).readAsStringSync(),
      ) as Map<String, dynamic>;
      expect(jsonEncode(exported).contains('hello secret beta'), isTrue);

      // 篡改一条密文后校验失败。
      final target = db.raw.select(
        "SELECT id, payload_json FROM backup_outbox WHERE entity = 'messages'",
      );
      final row = target.first;
      final payload =
          jsonDecode(row['payload_json'] as String) as Map<String, dynamic>;
      final cipherBytes = base64Decode(payload['ciphertext'] as String);
      cipherBytes[0] ^= 0xff;
      payload['ciphertext'] = base64Encode(cipherBytes);
      db.raw.execute(
        'UPDATE backup_outbox SET payload_json = ? WHERE id = ?',
        <Object?>[jsonEncode(payload), row['id']],
      );
      await expectLater(
        service.verify(),
        throwsA(
          isA<HubBackupException>().having(
            (HubBackupException e) => e.code,
            'code',
            'decrypt_failed',
          ),
        ),
      );
    });

    test('上传密文块、ack 清理 outbox、失败退避重试且云端只有密文', () async {
      final cloud = _FakeBackupCloud();
      await cloud.start();
      addTearDown(cloud.close);
      final client = HubBackupClient(
        baseUri: Uri.parse(cloud.baseUrl),
        headers: const <String, dynamic>{'authorization': 'Bearer hub-token'},
      );
      addTearDown(client.dispose);
      final service = HubBackupService(
        db: db,
        hubId: 'hub_test',
        key: key,
        client: client,
        clock: clock,
      );

      final first = await service.runOnce();
      expect(first['error'], isNull);
      final push = first['push'] as Map<String, dynamic>;
      expect(push['pushed'], greaterThan(0));
      expect(service.pendingCount(), 0);
      expect(cloud.items, isNotEmpty);
      final cloudPayload = jsonEncode(cloud.items.values.toList())
          .contains('secret alpha');
      expect(cloudPayload, isFalse, reason: '云端只收到密文块');
      expect(cloud.pushes, hasLength(1));
      final status1 = service.statusJson();
      expect(status1['enabled'], isTrue);
      expect(status1['cloudReachable'], isTrue);
      expect(status1['outboxPending'], 0);
      expect(status1['lastAckAt'], isA<int>());

      // 新增一行后云端不可用：失败不抛到业务，记录 error/attempts/退避。
      db.raw.execute(
        'INSERT INTO hub_memory (id, scope, text, created_at) VALUES (?, ?, ?, ?)',
        <Object?>['mem_2', 'room:main', 'second secret gamma', now],
      );
      cloud.fail = true;
      final failed = await service.runOnce();
      expect(failed['error'], isNotNull);
      expect(failed['changes'], 1);
      expect(service.pendingCount(), 1);
      final failingRow = db.raw
          .select('SELECT attempts, next_attempt_at FROM backup_outbox')
          .first;
      expect(failingRow['attempts'], 1);
      expect(failingRow['next_attempt_at'] as int, greaterThan(now));
      final status2 = service.statusJson();
      expect(status2['cloudReachable'], isFalse);
      expect(status2['outboxPending'], 1);
      expect('${status2['error']}', isNotEmpty);

      // 退避窗口内不强发；推进时钟后恢复上传并清理。
      cloud.fail = false;
      now += 1000;
      final tooSoon = await service.pushPending();
      expect(tooSoon['pushed'], 0);
      expect(service.pendingCount(), 1);
      now += const Duration(minutes: 10).inMilliseconds;
      final recovered = await service.runOnce();
      expect(recovered['error'], isNull);
      expect(service.pendingCount(), 0);
      expect(service.statusJson()['cloudReachable'], isTrue);
      expect(service.statusJson()['lastAckAt'], isA<int>());

      // 云端 pull 回来后同样可解密校验。
      final verifiedCloud = await service.verify(source: 'cloud');
      expect(verifiedCloud['ok'], isTrue);
      expect(verifiedCloud['source'], 'cloud');
      expect(verifiedCloud['rows'], greaterThan(0));
      expect(jsonEncode(verifiedCloud).contains('secret'), isFalse);
    });
  });

  group('HubDaemon / CLI 接线', () {
    late Directory temp;
    late HubPaths paths;

    setUp(() {
      temp = Directory.systemTemp.createTempSync('hub_backup_daemon_');
      paths = HubPaths(temp.path);
    });

    tearDown(() {
      if (temp.existsSync()) {
        temp.deleteSync(recursive: true);
      }
    });

    test('默认关闭零副作用：不建密钥、不写出站/状态、run 返回 backup_disabled', () async {
      final daemon = HubDaemon(
        paths: paths,
        enableChat: false,
        taskSweepInterval: null,
      );
      await daemon.start(primaryTerminalId: 'term_primary');
      final client = HubControlClient(paths);
      try {
        final status = await client.status();
        final backup = status['backup'] as Map<String, dynamic>;
        expect(backup['enabled'], isFalse);
        expect(backup['cloudReachable'], isFalse);
        expect(backup['outboxPending'], 0);
        expect(backup['lastAckAt'], isNull);
        expect(daemon.backupService, isNull);
        expect(paths.backupKeyFile.existsSync(), isFalse);
        final outbox =
            daemon.database!.raw
                    .select('SELECT COUNT(*) AS c FROM backup_outbox')
                    .first['c']
                as int;
        final state =
            daemon.database!.raw
                    .select('SELECT COUNT(*) AS c FROM backup_state')
                    .first['c']
                as int;
        expect(outbox, 0);
        expect(state, 0);

        final backupStatus = await client.invoke('hub.backup.status');
        expect(backupStatus['enabled'], isFalse);
        await expectLater(
          client.invoke('hub.backup.run'),
          throwsA(
            isA<HubControlException>().having(
              (HubControlException e) => e.code,
              'code',
              'backup_disabled',
            ),
          ),
        );
        final statusOut = StringBuffer();
        expect(
          await runHubCli(
            <String>['backup', 'status', '--data-dir', temp.path],
            out: statusOut,
            err: StringBuffer(),
          ),
          0,
        );
        expect(statusOut.toString(), contains('"enabled": false'));
      } finally {
        client.close();
        await daemon.stop();
      }
    });

    test('开启后 daemon 状态/run/verify 与 CLI backup 子命令可用', () async {
      final cloud = _FakeBackupCloud();
      await cloud.start();
      addTearDown(cloud.close);
      final daemon = HubDaemon(
        paths: paths,
        enableChat: false,
        taskSweepInterval: null,
        enableBackup: true,
        backupEndpoint: Uri.parse(cloud.baseUrl),
        backupHeaders: const <String, dynamic>{
          'authorization': 'Bearer hub-token',
        },
        backupInterval: const Duration(hours: 1),
      );
      await daemon.start(primaryTerminalId: 'term_primary');
      addTearDown(daemon.stop);
      expect(paths.backupKeyFile.existsSync(), isTrue);
      expect(daemon.backupService, isNotNull);

      final client = HubControlClient(paths);
      try {
        final ran = await client.invoke('hub.backup.run');
        expect(ran['inserted'], greaterThan(0));
        expect((ran['status'] as Map<String, dynamic>)['enabled'], isTrue);
        final status = await client.status();
        final backup = status['backup'] as Map<String, dynamic>;
        expect(backup['enabled'], isTrue);
        expect(backup['cloudReachable'], isTrue);
        expect(backup['outboxPending'], 0);
        expect(backup['lastAckAt'], isNotNull);

        final verified = await client.invoke(
          'hub.backup.verify',
          args: <String, dynamic>{'source': 'cloud'},
        );
        expect(verified['ok'], isTrue);
        expect(verified['rows'], greaterThan(0));

        final runOut = StringBuffer();
        expect(
          await runHubCli(
            <String>[
              'backup',
              'verify',
              '--source',
              'cloud',
              '--data-dir',
              temp.path,
            ],
            out: runOut,
            err: StringBuffer(),
          ),
          0,
        );
        expect(runOut.toString(), contains('"ok": true'));
      } finally {
        client.close();
      }
    });

    test('CLI --backup-url / --backup-interval 参数校验返回 64', () async {
      final badUrlErr = StringBuffer();
      expect(
        await runHubCli(
          <String>['serve', '--backup-url', 'ftp://invalid'],
          out: StringBuffer(),
          err: badUrlErr,
        ),
        64,
      );
      expect(badUrlErr.toString(), contains('--backup-url'));

      final badIntervalErr = StringBuffer();
      expect(
        await runHubCli(
          <String>['serve', '--backup-enabled', '--backup-interval', '0'],
          out: StringBuffer(),
          err: badIntervalErr,
        ),
        64,
      );
      expect(badIntervalErr.toString(), contains('--backup-interval'));

      final helpOut = StringBuffer();
      expect(
        await runHubCli(<String>['--help'], out: helpOut, err: StringBuffer()),
        0,
      );
      expect(helpOut.toString(), contains('--backup-enabled'));
      expect(helpOut.toString(), contains('lgroup-hub backup'));
    });
  });
}
