import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:lgroup_hub_core/hub_core.dart';
import 'package:test/test.dart';

class _NoWholeFileAttachmentStore extends HubAttachmentStore {
  _NoWholeFileAttachmentStore(
    HubDatabase db, {
    required HubPaths paths,
    DateTime Function()? clock,
  }) : super(db, paths: paths, clock: clock);

  int putBytesCalls = 0;
  int readBytesCalls = 0;

  @override
  Future<HubAttachment> putBytes(
    List<int> bytes, {
    String mime = '',
    String name = '',
    String source = '',
  }) async {
    putBytesCalls++;
    throw StateError('恢复写回不应整文件调用 putBytes');
  }

  @override
  Future<Uint8List> readBytes(String attachmentId) async {
    readBytesCalls++;
    throw StateError('恢复流程不应整文件 readBytes');
  }
}

class _XorKeyProtector implements HubBackupKeyProtector {
  @override
  Future<String> protect(List<int> key) async =>
      'fake:v1:${base64Encode(key.reversed.toList())}';

  @override
  Future<List<int>> unprotect(String payload) async {
    if (!payload.startsWith('fake:v1:')) {
      throw const HubBackupException('bad_key', 'fake protector payload');
    }
    return base64Decode(payload.substring(8)).reversed.toList();
  }
}

class _FakeBackupCloud {
  late HttpServer _server;
  final Map<String, Map<String, dynamic>> items =
      <String, Map<String, dynamic>>{};
  final List<Map<String, dynamic>> pushes = <Map<String, dynamic>>[];
  final List<Map<String, dynamic>> pullBodies = <Map<String, dynamic>>[];
  bool fail = false;
  bool quotaExceeded = false;
  String requiredToken = 'hub-token';
  int? pageSize;
  bool legacyPull = false;
  int? maxBatchItems;
  int failPullAfterPages = 0;
  int pullRequestCount = 0;
  int? dbMaxBytes;
  int? attachmentMaxBytes;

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

  static bool _isAttachment(String entity) =>
      entity == 'attachment_manifest' || entity == 'attachment_chunk';

  static int _cipherBytes(Map<String, dynamic> item) {
    final text = '${item['ciphertext'] ?? ''}';
    var padding = 0;
    if (text.endsWith('==')) {
      padding = 2;
    } else if (text.endsWith('=')) {
      padding = 1;
    }
    return (text.length * 3 ~/ 4) - padding;
  }

  static String _encodeCursor(Map<String, dynamic> item) => base64Encode(
    utf8.encode(
      jsonEncode(<dynamic>[item['entity'], item['id'], item['rev'] ?? 0]),
    ),
  );

  static List<dynamic>? _decodeCursor(String raw) {
    try {
      final decoded = jsonDecode(utf8.decode(base64Decode(raw)));
      return decoded is List ? decoded : null;
    } on Object {
      return null;
    }
  }

  static int _compareItems(Map<String, dynamic> a, Map<String, dynamic> b) {
    final entityCmp = '${a['entity']}'.compareTo('${b['entity']}');
    if (entityCmp != 0) {
      return entityCmp;
    }
    final idCmp = '${a['id']}'.compareTo('${b['id']}');
    if (idCmp != 0) {
      return idCmp;
    }
    return (a['rev'] as int? ?? 0).compareTo(b['rev'] as int? ?? 0);
  }

  Future<void> _handle(HttpRequest request) async {
    try {
      if (request.headers.value('authorization') != 'Bearer $requiredToken') {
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
        if (quotaExceeded) {
          _json(request, 413, <String, dynamic>{
            'error': '该 Hub 的备份暂存超过配额',
            'code': 'quota_exceeded',
          });
          return;
        }
        final body =
            jsonDecode(await _readText(request)) as Map<String, dynamic>;
        final rawItems = body['items'] as List? ?? const <dynamic>[];
        final batchLimit = maxBatchItems;
        if (batchLimit != null &&
            batchLimit > 0 &&
            rawItems.length > batchLimit) {
          _json(request, 413, <String, dynamic>{
            'error': '单批备份条目超过上限 $batchLimit',
            'code': 'batch_too_large',
            'maxBatchItems': batchLimit,
          });
          return;
        }
        final incoming = <String, Map<String, dynamic>>{};
        for (final raw in rawItems) {
          final item = Map<String, dynamic>.from(raw as Map);
          incoming['${item['entity']}|${item['id']}'] = item;
        }
        final merged = <String, Map<String, dynamic>>{...items, ...incoming};
        if (dbMaxBytes != null || attachmentMaxBytes != null) {
          var dbBytes = 0;
          var attachmentBytes = 0;
          for (final item in merged.values) {
            if (_isAttachment('${item['entity']}')) {
              attachmentBytes += _cipherBytes(item);
            } else {
              dbBytes += _cipherBytes(item);
            }
          }
          if ((dbMaxBytes != null && dbBytes > dbMaxBytes!) ||
              (attachmentMaxBytes != null &&
                  attachmentBytes > attachmentMaxBytes!)) {
            _json(request, 413, <String, dynamic>{
              'error': '该 Hub 的备份暂存超过配额',
              'code': 'quota_exceeded',
            });
            return;
          }
        }
        pushes.add(body);
        items.addAll(incoming);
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
        pullBodies.add(body);
        pullRequestCount++;
        if (failPullAfterPages > 0 && pullRequestCount > failPullAfterPages) {
          _json(request, 503, <String, dynamic>{
            'error': 'cloud temporarily unavailable',
            'code': 'unavailable',
          });
          return;
        }
        var filtered = items.values.toList();
        final rawEntity = body['entity'];
        if (rawEntity is String && rawEntity.isNotEmpty) {
          filtered = filtered
              .where((item) => item['entity'] == rawEntity)
              .toList();
        } else if (rawEntity is List && rawEntity.isNotEmpty) {
          final allowed = rawEntity.map((value) => '$value').toSet();
          filtered = filtered
              .where((item) => allowed.contains(item['entity']))
              .toList();
        }
        final category = body['category'];
        if (category is String && category.isNotEmpty) {
          filtered = filtered.where((item) {
            final attachment = _isAttachment('${item['entity']}');
            return category == 'attachment' ? attachment : !attachment;
          }).toList();
        }
        filtered.sort(_compareItems);
        final rawCursor = body['cursor'];
        if (rawCursor is String && rawCursor.isNotEmpty) {
          final cursor = _decodeCursor(rawCursor);
          if (cursor == null || cursor.length != 3) {
            _json(request, 400, <String, dynamic>{
              'error': 'cursor 非法或已损坏',
              'code': 'invalid_args',
            });
            return;
          }
          final cursorItem = <String, dynamic>{
            'entity': cursor[0],
            'id': cursor[1],
            'rev': cursor[2],
          };
          filtered = filtered
              .where((item) => _compareItems(item, cursorItem) > 0)
              .toList();
        }
        final requestedLimit = body['limit'];
        int? limit;
        if (requestedLimit is int && requestedLimit > 0) {
          limit = requestedLimit;
        } else if (pageSize != null && pageSize! > 0) {
          limit = pageSize;
        }
        if (legacyPull) {
          _json(request, 200, <String, dynamic>{
            'ok': true,
            'hubId': body['hubId'],
            'cursor': '',
            'count': filtered.length,
            'items': filtered,
            'at': DateTime.now().millisecondsSinceEpoch,
          });
          return;
        }
        final hasMore = limit != null && filtered.length > limit;
        final page = limit != null ? filtered.take(limit).toList() : filtered;
        final nextCursor = hasMore && page.isNotEmpty
            ? _encodeCursor(page.last)
            : '';
        _json(request, 200, <String, dynamic>{
          'ok': true,
          'hubId': body['hubId'],
          'cursor': '',
          'count': page.length,
          'items': page,
          'nextCursor': nextCursor,
          'nextAfter': nextCursor,
          'hasMore': hasMore,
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

    test('口令保护密钥加密、错误口令拒绝并兼容迁移旧明文密钥', () async {
      final temp = Directory.systemTemp.createTempSync('hub_backup_key_pass_');
      addTearDown(() {
        if (temp.existsSync()) {
          temp.deleteSync(recursive: true);
        }
      });
      final keyFile = File('${temp.path}/backup.key.json');
      final legacy = HubBackupKeyStore(keyFile);
      final key = await legacy.loadOrCreate();
      final legacyJson =
          jsonDecode(keyFile.readAsStringSync()) as Map<String, dynamic>;
      expect(legacyJson['version'], 1);
      expect(legacyJson['key'], base64Encode(key));

      final protected = HubBackupKeyStore(
        keyFile,
        protection: HubBackupKeyProtection.passphrase,
        passphrase: 'correct horse battery staple',
      );
      final migrated = await protected.loadOrCreate();
      expect(migrated, key, reason: '迁移旧明文密钥不应更换密钥');
      final content = keyFile.readAsStringSync();
      final protectedJson = jsonDecode(content) as Map<String, dynamic>;
      expect(protectedJson['version'], 2);
      expect(protectedJson['protection'], 'passphrase');
      expect(protectedJson['kdf'], 'pbkdf2-hmac-sha256');
      expect(content.contains(base64Encode(key)), isFalse);
      expect(await protected.read(), key);

      final wrong = HubBackupKeyStore(
        keyFile,
        protection: HubBackupKeyProtection.passphrase,
        passphrase: 'wrong passphrase',
      );
      await expectLater(
        wrong.read(),
        throwsA(
          isA<HubBackupException>().having(
            (HubBackupException e) => e.code,
            'code',
            'bad_key',
          ),
        ),
      );
      final missing = HubBackupKeyStore(keyFile);
      await expectLater(
        missing.read(),
        throwsA(
          isA<HubBackupException>().having(
            (HubBackupException e) => e.code,
            'code',
            'bad_key',
          ),
        ),
      );

      final freshFile = File('${temp.path}/fresh.key.json');
      final fresh = HubBackupKeyStore(
        freshFile,
        protection: HubBackupKeyProtection.passphrase,
        passphrase: 'new passphrase',
      );
      final freshKey = await fresh.loadOrCreate();
      expect(freshKey, hasLength(HubBackupCrypto.keyBytes));
      expect(await fresh.read(), freshKey);
    });

    test('OS 凭据保护可注入实现并在读取时兼容迁移旧明文密钥', () async {
      final temp = Directory.systemTemp.createTempSync('hub_backup_key_os_');
      addTearDown(() {
        if (temp.existsSync()) {
          temp.deleteSync(recursive: true);
        }
      });
      final keyFile = File('${temp.path}/backup.key.json');
      final legacy = HubBackupKeyStore(keyFile);
      final key = await legacy.loadOrCreate();

      final protector = _XorKeyProtector();
      final osProtected = HubBackupKeyStore(
        keyFile,
        protection: HubBackupKeyProtection.dpapi,
        protector: protector,
      );
      expect(await osProtected.loadOrCreate(), key);
      final json =
          jsonDecode(keyFile.readAsStringSync()) as Map<String, dynamic>;
      expect(json['version'], 2);
      expect(json['protection'], 'dpapi');
      expect('${json['payload']}'.startsWith('fake:v1:'), isTrue);
      expect(keyFile.readAsStringSync().contains(base64Encode(key)), isFalse);
      expect(await osProtected.read(), key);
      final compatible = HubBackupKeyStore(keyFile, protector: protector);
      expect(await compatible.read(), key);
    });

    test('Windows DPAPI 保护真实往返', () async {
      final temp = Directory.systemTemp.createTempSync('hub_backup_key_dpapi_');
      addTearDown(() {
        if (temp.existsSync()) {
          temp.deleteSync(recursive: true);
        }
      });
      final keyFile = File('${temp.path}/backup.key.json');
      final store = HubBackupKeyStore(
        keyFile,
        protection: HubBackupKeyProtection.dpapi,
      );
      final key = await store.loadOrCreate();
      final json =
          jsonDecode(keyFile.readAsStringSync()) as Map<String, dynamic>;
      expect(json['protection'], 'dpapi');
      expect('${json['payload']}'.startsWith('dpapi:v1:'), isTrue);
      expect(keyFile.readAsStringSync().contains(base64Encode(key)), isFalse);
      expect(await store.read(), key);
      expect(await HubBackupKeyStore(keyFile).read(), key);
    }, skip: !Platform.isWindows);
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

    test('outbox 恢复：dry-run 不写入、写回还原数据、同 rev 幂等、低 rev 跳过汇报', () async {
      final service = HubBackupService(
        db: db,
        hubId: 'hub_test',
        key: key,
        clock: clock,
      );
      await service.runOnce(upload: false);
      final memoryRow = db.raw
          .select(
            "SELECT rowid AS rid, text FROM hub_memory WHERE id = 'mem_1'",
          )
          .first;
      final rid = memoryRow['rid'] as int;
      db.raw.execute('UPDATE hub_memory SET text = ? WHERE id = ?', <Object?>[
        'changed locally',
        'mem_1',
      ]);

      final dry = await service.restore(dryRun: true);
      expect(dry['ok'], isTrue);
      expect(dry['dryRun'], isTrue);
      expect(dry['conflictPolicy'], 'monotonic_rev');
      expect(dry['applied'], 0);
      expect(dry['wouldApply'] as int, greaterThan(0));
      expect(
        db.raw
            .select("SELECT text FROM hub_memory WHERE id = 'mem_1'")
            .first['text'],
        'changed locally',
      );
      expect(
        db.raw
            .select(
              "SELECT COUNT(*) AS c FROM backup_state WHERE key = 'restore.applied'",
            )
            .first['c'],
        0,
      );

      final restored = await service.restore();
      expect(restored['ok'], isTrue);
      expect(restored['dryRun'], isFalse);
      expect(restored['applied'] as int, greaterThan(0));
      expect(restored['tables'] as List, contains('hub_memory'));
      expect(
        db.raw
            .select("SELECT text FROM hub_memory WHERE id = 'mem_1'")
            .first['text'],
        'remember secret alpha',
      );

      final again = await service.restore();
      expect(again['applied'], 0);
      expect(again['idempotent'], restored['items']);
      expect(again['stale'], 0);

      final staleCipher = await HubBackupCrypto.encryptItem(
        plaintext: utf8.encode(
          jsonEncode(<String, dynamic>{
            'id': 'mem_1',
            'scope': 'room:main',
            'text': 'stale old value',
            'created_at': now,
          }),
        ),
        key: key,
        aad: HubBackupCrypto.aadFor(
          entity: 'hub_memory',
          entityId: '$rid',
          op: 'upsert',
          rev: 0,
        ),
      );
      db.raw.execute(
        'INSERT INTO backup_outbox (entity, entity_id, op, rev, payload_json, '
        'created_at, attempts, next_attempt_at) VALUES (?, ?, ?, ?, ?, ?, 0, ?)',
        <Object?>[
          'hub_memory',
          '$rid',
          'upsert',
          0,
          jsonEncode(<String, dynamic>{
            'v': 1,
            'alg': 'aes-256-gcm',
            'ciphertext': base64Encode(staleCipher),
          }),
          now,
          now,
        ],
      );
      final staleRun = await service.restore();
      expect(staleRun['applied'], 0);
      expect(staleRun['stale'], 1);
      final skipped = staleRun['skippedItems'] as List;
      expect(
        skipped.any((entry) => entry is Map && entry['reason'] == 'stale'),
        isTrue,
      );
      expect(
        db.raw
            .select("SELECT text FROM hub_memory WHERE id = 'mem_1'")
            .first['text'],
        'remember secret alpha',
      );
    });

    test('cloud 恢复：支持覆盖 hubId 与 token，写回被删数据', () async {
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
      await service.runOnce();
      expect(service.pendingCount(), 0);
      expect(cloud.items, isNotEmpty);
      db.raw.execute('DELETE FROM hub_memory WHERE id = ?', <Object?>['mem_1']);

      cloud.requiredToken = 'restore-token';
      final restored = await service.restore(
        source: 'cloud',
        hubId: 'hub_override',
        token: 'restore-token',
      );
      expect(restored['ok'], isTrue);
      expect(restored['source'], 'cloud');
      expect(restored['hubId'], 'hub_override');
      expect(restored['applied'] as int, greaterThan(0));
      final row = db.raw
          .select("SELECT text FROM hub_memory WHERE id = 'mem_1'")
          .first;
      expect(row['text'], 'remember secret alpha');
    });

    test('损坏密文与不支持载荷版本被拒绝且不改动现有数据', () async {
      final service = HubBackupService(
        db: db,
        hubId: 'hub_test',
        key: key,
        clock: clock,
      );
      await service.runOnce(upload: false);
      db.raw.execute('UPDATE hub_memory SET text = ? WHERE id = ?', <Object?>[
        'local keep',
        'mem_1',
      ]);
      final row = db.raw
          .select(
            "SELECT id, payload_json FROM backup_outbox "
            "WHERE entity = 'hub_memory' ORDER BY id LIMIT 1",
          )
          .first;
      final payload =
          jsonDecode(row['payload_json'] as String) as Map<String, dynamic>;
      db.raw.execute(
        'UPDATE backup_outbox SET payload_json = ? WHERE id = ?',
        <Object?>[
          jsonEncode(<String, dynamic>{...payload, 'v': 2}),
          row['id'],
        ],
      );
      await expectLater(
        service.restore(),
        throwsA(
          isA<HubBackupException>().having(
            (HubBackupException e) => e.code,
            'code',
            'unsupported_version',
          ),
        ),
      );
      db.raw.execute(
        'UPDATE backup_outbox SET payload_json = ? WHERE id = ?',
        <Object?>[jsonEncode(payload), row['id']],
      );
      final cipherBytes = base64Decode(payload['ciphertext'] as String);
      cipherBytes[0] ^= 0xff;
      db.raw.execute(
        'UPDATE backup_outbox SET payload_json = ? WHERE id = ?',
        <Object?>[
          jsonEncode(<String, dynamic>{
            ...payload,
            'ciphertext': base64Encode(cipherBytes),
          }),
          row['id'],
        ],
      );
      await expectLater(
        service.restore(),
        throwsA(
          isA<HubBackupException>().having(
            (HubBackupException e) => e.code,
            'code',
            'decrypt_failed',
          ),
        ),
      );
      expect(
        db.raw
            .select("SELECT text FROM hub_memory WHERE id = 'mem_1'")
            .first['text'],
        'local keep',
      );
      expect(
        db.raw
            .select(
              "SELECT COUNT(*) AS c FROM backup_state WHERE key = 'restore.applied'",
            )
            .first['c'],
        0,
      );
    });

    test('恢复写入失败时事务整体回滚，不破坏现有数据', () async {
      final service = HubBackupService(
        db: db,
        hubId: 'hub_test',
        key: key,
        clock: clock,
      );
      db.raw.execute('UPDATE hub_memory SET text = ? WHERE id = ?', <Object?>[
        'local keep',
        'mem_1',
      ]);
      db.raw.execute('DELETE FROM backup_outbox');

      Future<void> addItem({
        required int rowId,
        required int rev,
        required Map<String, dynamic> row,
        String op = 'upsert',
      }) async {
        final cipher = await HubBackupCrypto.encryptItem(
          plaintext: utf8.encode(jsonEncode(row)),
          key: key,
          aad: HubBackupCrypto.aadFor(
            entity: 'hub_memory',
            entityId: '$rowId',
            op: op,
            rev: rev,
          ),
        );
        db.raw.execute(
          'INSERT INTO backup_outbox (entity, entity_id, op, rev, payload_json, '
          'created_at, attempts, next_attempt_at) VALUES (?, ?, ?, ?, ?, ?, 0, ?)',
          <Object?>[
            'hub_memory',
            '$rowId',
            op,
            rev,
            jsonEncode(<String, dynamic>{
              'v': 1,
              'alg': 'aes-256-gcm',
              'ciphertext': base64Encode(cipher),
            }),
            now,
            now,
          ],
        );
      }

      await addItem(
        rowId: 900,
        rev: 5,
        row: <String, dynamic>{
          'id': 'mem_900',
          'scope': 'room:main',
          'text': 'should rollback',
          'created_at': now,
        },
      );
      await addItem(
        rowId: 901,
        rev: 5,
        row: <String, dynamic>{
          'id': 'mem_901',
          'scope': 'room:main',
          'created_at': now,
        },
      );
      await expectLater(
        service.restore(),
        throwsA(
          isA<HubBackupException>().having(
            (HubBackupException e) => e.code,
            'code',
            'restore_failed',
          ),
        ),
      );
      expect(
        db.raw
            .select("SELECT COUNT(*) AS c FROM hub_memory WHERE id = 'mem_900'")
            .first['c'],
        0,
      );
      expect(
        db.raw
            .select("SELECT text FROM hub_memory WHERE id = 'mem_1'")
            .first['text'],
        'local keep',
      );
      expect(
        db.raw
            .select(
              "SELECT COUNT(*) AS c FROM backup_state WHERE key = 'restore.applied'",
            )
            .first['c'],
        0,
      );
    });

    test('恢复可写入指定目标库，dry-run 不创建目标文件', () async {
      final service = HubBackupService(
        db: db,
        hubId: 'hub_test',
        key: key,
        clock: clock,
      );
      await service.runOnce(upload: false);
      final targetPath = '${temp.path}/restored.db';

      final dry = await service.restore(targetPath: targetPath, dryRun: true);
      expect(dry['ok'], isTrue);
      expect(dry['wouldApply'] as int, greaterThan(0));
      expect(File(targetPath).existsSync(), isFalse);

      final restored = await service.restore(targetPath: targetPath);
      expect(restored['ok'], isTrue);
      expect(restored['applied'] as int, greaterThan(0));
      expect(File(targetPath).existsSync(), isTrue);

      final targetDb = HubDatabase.open(File(targetPath));
      try {
        final row = targetDb.raw
            .select("SELECT text FROM hub_memory WHERE id = 'mem_1'")
            .first;
        expect(row['text'], 'remember secret alpha');
      } finally {
        targetDb.close();
      }
    });
    test('附件加密备份默认关闭：不扫描附件、不写附件出站/状态、恢复明确拒绝', () async {
      final store = HubAttachmentStore(db, paths: paths, clock: clock);
      final attachment = await store.putBytes(
        utf8.encode('attachment plaintext alpha'),
        mime: 'text/plain',
        name: 'alpha.txt',
      );
      final service = HubBackupService(
        db: db,
        hubId: 'hub_test',
        key: key,
        attachments: store,
        clock: clock,
      );
      final result = await service.runOnce(upload: false);
      expect(result.containsKey('attachments'), isFalse);
      expect(
        service.statusJson()['attachments'],
        containsPair('enabled', false),
      );
      final attachmentOutbox =
          db.raw
                  .select(
                    "SELECT COUNT(*) AS c FROM backup_outbox "
                    "WHERE entity IN ('attachment_manifest', 'attachment_chunk')",
                  )
                  .first['c']
              as int;
      expect(attachmentOutbox, 0);
      final stateRows =
          db.raw
                  .select(
                    "SELECT COUNT(*) AS c FROM backup_state WHERE key LIKE 'attachment.%'",
                  )
                  .first['c']
              as int;
      expect(stateRows, 0);
      await expectLater(
        service.restoreAttachments(source: 'outbox'),
        throwsA(
          isA<HubBackupException>().having(
            (HubBackupException e) => e.code,
            'code',
            'backup_attachments_disabled',
          ),
        ),
      );
      expect(store.fileOf(attachment), isNotNull);
    });

    test('附件增量分块加密、幂等跳过、云端只有密文并可 pull 恢复/跳过', () async {
      final cloud = _FakeBackupCloud();
      await cloud.start();
      addTearDown(cloud.close);
      final client = HubBackupClient(
        baseUri: Uri.parse(cloud.baseUrl),
        headers: const <String, dynamic>{'authorization': 'Bearer hub-token'},
      );
      addTearDown(client.dispose);
      final store = HubAttachmentStore(db, paths: paths, clock: clock);
      final plain = utf8.encode('secret attachment bytes beta');
      final attachment = await store.putBytes(
        plain,
        mime: 'application/octet-stream',
        name: 'beta.bin',
      );
      final service = HubBackupService(
        db: db,
        hubId: 'hub_test',
        key: key,
        client: client,
        attachments: store,
        backupAttachments: true,
        attachmentChunkSize: 8,
        clock: clock,
      );
      final first = await service.runOnce(upload: false);
      final attachmentsResult = first['attachments'] as Map<String, dynamic>;
      expect(attachmentsResult['enabled'], isTrue);
      expect(attachmentsResult['new'], 1);
      final expectedChunks = (plain.length + 7) ~/ 8;
      expect(attachmentsResult['chunks'], expectedChunks);
      final payloadRows = db.raw.select(
        "SELECT payload_json FROM backup_outbox "
        "WHERE entity IN ('attachment_manifest', 'attachment_chunk')",
      );
      expect(payloadRows, hasLength(expectedChunks + 1));
      final payloadText = payloadRows
          .map((row) => row['payload_json'] as String)
          .join('\n');
      expect(payloadText.contains('secret attachment'), isFalse);
      expect(payloadText.contains('beta.bin'), isFalse);

      now += 60000;
      final second = await service.runOnce(upload: false);
      final secondAttachments = second['attachments'] as Map<String, dynamic>;
      expect(secondAttachments['new'], 0);
      expect(secondAttachments['chunks'], 0);
      expect(
        db.raw
                .select(
                  "SELECT COUNT(*) AS c FROM backup_outbox "
                  "WHERE entity IN ('attachment_manifest', 'attachment_chunk')",
                )
                .first['c']
            as int,
        expectedChunks + 1,
      );

      final pushed = await service.runOnce();
      expect(pushed['error'], isNull);
      expect(service.pendingCount(), 0, reason: '附件与 hub.db 密文块统一推送并在 ack 后清理');
      final cloudText = jsonEncode(cloud.items.values.toList());
      expect(cloudText.contains('secret attachment'), isFalse);
      expect(
        cloud.items.keys.where((key) => key.startsWith('attachment_manifest|')),
        hasLength(1),
      );
      expect(
        cloud.items.keys.where((key) => key.startsWith('attachment_chunk|')),
        hasLength(expectedChunks),
      );
      final status = service.statusJson();
      final attachmentStatus = status['attachments'] as Map<String, dynamic>;
      expect(attachmentStatus['enabled'], isTrue);
      expect(attachmentStatus['manifestCount'], 1);
      expect(attachmentStatus['pending'], 0);
      expect(attachmentStatus['keyId'], isNot(service.keyId));
      final verifiedDb = await service.verify(source: 'cloud');
      expect(verifiedDb['ok'], isTrue);
      expect(verifiedDb['rows'] as int, greaterThan(0));

      final temp2 = Directory.systemTemp.createTempSync(
        'hub_backup_restore_att_',
      );
      addTearDown(() {
        if (temp2.existsSync()) {
          temp2.deleteSync(recursive: true);
        }
      });
      final paths2 = HubPaths(temp2.path);
      paths2.ensureCreated();
      final db2 = HubDatabase.open(paths2.databaseFile);
      addTearDown(() {
        if (!db2.isClosed) {
          db2.close();
        }
      });
      final store2 = HubAttachmentStore(db2, paths: paths2, clock: clock);
      final service2 = HubBackupService(
        db: db2,
        hubId: 'hub_test',
        key: key,
        client: client,
        attachments: store2,
        backupAttachments: true,
        attachmentChunkSize: 8,
        clock: clock,
      );
      final dryRun = await service2.restoreAttachments(
        source: 'cloud',
        dryRun: true,
      );
      expect(dryRun['ok'], isTrue);
      expect(dryRun['dryRun'], isTrue);
      expect(dryRun['attachments'], 1);
      expect(dryRun['restored'], 0);
      expect(dryRun['wouldRestore'], 1);
      expect(dryRun['skipped'], 0);
      expect(paths2.attachmentFile(attachment.sha256).existsSync(), isFalse);

      final restored = await service2.restoreAttachments(source: 'cloud');
      expect(restored['ok'], isTrue);
      expect(restored['dryRun'], isFalse);
      expect(restored['attachments'], 1);
      expect(restored['restored'], 1);
      expect(restored['wouldRestore'], 0);
      expect(restored['skipped'], 0);
      expect(restored['bytes'], plain.length);
      final restoredFile = paths2.attachmentFile(attachment.sha256);
      expect(restoredFile.existsSync(), isTrue);
      expect(await restoredFile.readAsBytes(), plain);
      final record = store2.findBySha(attachment.sha256);
      expect(record, isNotNull);
      expect(record!.mime, 'application/octet-stream');
      expect(record.name, 'beta.bin');
      expect(record.source, 'backup-restore');

      final again = await service2.restoreAttachments(source: 'cloud');
      expect(again['restored'], 0);
      expect(again['wouldRestore'], 0);
      expect(again['skipped'], 1);
    });

    test('附件恢复：任一密文损坏整体拒绝且不落盘临时文件清理', () async {
      final cloud = _FakeBackupCloud();
      await cloud.start();
      addTearDown(cloud.close);
      final client = HubBackupClient(
        baseUri: Uri.parse(cloud.baseUrl),
        headers: const <String, dynamic>{'authorization': 'Bearer hub-token'},
      );
      addTearDown(client.dispose);
      final store = HubAttachmentStore(db, paths: paths, clock: clock);
      final first = await store.putBytes(
        utf8.encode('first attachment content'),
        mime: 'text/plain',
        name: 'first.txt',
      );
      final second = await store.putBytes(
        utf8.encode('second attachment content'),
        mime: 'text/plain',
        name: 'second.txt',
      );
      final service = HubBackupService(
        db: db,
        hubId: 'hub_test',
        key: key,
        client: client,
        attachments: store,
        backupAttachments: true,
        attachmentChunkSize: 8,
        clock: clock,
      );
      await service.runOnce();
      expect(service.pendingCount(), 0);
      final chunkKey = cloud.items.keys.firstWhere(
        (key) =>
            key.startsWith('attachment_chunk|') && key.contains(second.sha256),
      );
      final chunkItem = cloud.items[chunkKey]!;
      final cipher = base64Decode(chunkItem['ciphertext'] as String);
      cipher[0] ^= 0xff;
      cloud.items[chunkKey] = <String, dynamic>{
        ...chunkItem,
        'ciphertext': base64Encode(cipher),
      };

      final temp2 = Directory.systemTemp.createTempSync(
        'hub_backup_corrupt_att_',
      );
      addTearDown(() {
        if (temp2.existsSync()) {
          temp2.deleteSync(recursive: true);
        }
      });
      final paths2 = HubPaths(temp2.path);
      paths2.ensureCreated();
      final db2 = HubDatabase.open(paths2.databaseFile);
      addTearDown(() {
        if (!db2.isClosed) {
          db2.close();
        }
      });
      final store2 = HubAttachmentStore(db2, paths: paths2, clock: clock);
      final service2 = HubBackupService(
        db: db2,
        hubId: 'hub_test',
        key: key,
        client: client,
        attachments: store2,
        backupAttachments: true,
        attachmentChunkSize: 8,
        clock: clock,
      );
      await expectLater(
        service2.restoreAttachments(source: 'cloud'),
        throwsA(
          isA<HubBackupException>().having(
            (HubBackupException e) => e.code,
            'code',
            'decrypt_failed',
          ),
        ),
      );
      expect(paths2.attachmentFile(first.sha256).existsSync(), isFalse);
      expect(paths2.attachmentFile(second.sha256).existsSync(), isFalse);
      expect(store2.findBySha(first.sha256), isNull);
      expect(store2.findBySha(second.sha256), isNull);
      final tempRestoreDir = store2.tempDirectory;
      if (tempRestoreDir.existsSync()) {
        expect(
          tempRestoreDir.listSync().where((e) => e is Directory),
          isEmpty,
          reason: '损坏恢复失败后应清理临时 staging 目录',
        );
      }
    });

    test('附件备份上传遇到云端配额拒绝时保留出站行并退避重试', () async {
      final cloud = _FakeBackupCloud();
      await cloud.start();
      addTearDown(cloud.close);
      cloud.quotaExceeded = true;
      final client = HubBackupClient(
        baseUri: Uri.parse(cloud.baseUrl),
        headers: const <String, dynamic>{'authorization': 'Bearer hub-token'},
      );
      addTearDown(client.dispose);
      final store = HubAttachmentStore(db, paths: paths, clock: clock);
      await store.putBytes(
        utf8.encode('quota attachment content'),
        mime: 'text/plain',
        name: 'quota.txt',
      );
      final service = HubBackupService(
        db: db,
        hubId: 'hub_test',
        key: key,
        client: client,
        attachments: store,
        backupAttachments: true,
        clock: clock,
      );
      final failed = await service.runOnce();
      expect(failed['attachments'], isA<Map>());
      expect('${failed['error']}', contains('配额'));
      final attachmentPending =
          db.raw
                  .select(
                    "SELECT COUNT(*) AS c FROM backup_outbox "
                    "WHERE entity IN ('attachment_manifest', 'attachment_chunk')",
                  )
                  .first['c']
              as int;
      expect(attachmentPending, 2);
      expect(service.statusJson()['cloudReachable'], isFalse);
      expect('${service.statusJson()['error']}', contains('配额'));

      cloud.quotaExceeded = false;
      now += const Duration(minutes: 10).inMilliseconds;
      final recovered = await service.runOnce();
      expect(recovered['error'], isNull);
      expect(service.pendingCount(), 0);
      expect(service.statusJson()['cloudReachable'], isTrue);
      expect(
        cloud.items.keys.where((key) => key.startsWith('attachment_manifest|')),
        hasLength(1),
      );
    });

    test('附件大文件流式分块上传与恢复：按块入队/校验，不调用整文件读写 API', () async {
      final cloud = _FakeBackupCloud();
      await cloud.start();
      addTearDown(cloud.close);
      final client = HubBackupClient(
        baseUri: Uri.parse(cloud.baseUrl),
        headers: const <String, dynamic>{'authorization': 'Bearer hub-token'},
      );
      addTearDown(client.dispose);
      final store = HubAttachmentStore(db, paths: paths, clock: clock);
      final plain = List<int>.generate(
        4096,
        (index) => (index * 31 + 7) & 0xff,
      );
      final attachment = await store.putBytes(
        plain,
        mime: 'application/octet-stream',
        name: 'large.bin',
      );
      const chunkSize = 64;
      final service = HubBackupService(
        db: db,
        hubId: 'hub_test',
        key: key,
        client: client,
        attachments: store,
        backupAttachments: true,
        attachmentChunkSize: chunkSize,
        clock: clock,
      );
      final snapshot = await service.runOnce(upload: false);
      final attachmentsResult = snapshot['attachments'] as Map<String, dynamic>;
      expect(attachmentsResult['new'], 1);
      expect(attachmentsResult['chunks'], plain.length ~/ chunkSize);
      final chunkRows =
          db.raw.select(
                "SELECT COUNT(*) AS c FROM backup_outbox "
                "WHERE entity = 'attachment_chunk' AND entity_id LIKE ?",
                <Object?>['${attachment.sha256}:%'],
              ).first['c']
              as int;
      expect(chunkRows, plain.length ~/ chunkSize);
      final manifestRow =
          db.raw.select(
                "SELECT COUNT(*) AS c FROM backup_outbox "
                "WHERE entity = 'attachment_manifest' AND entity_id = ?",
                <Object?>[attachment.sha256],
              ).first['c']
              as int;
      expect(manifestRow, 1);

      final pushed = await service.runOnce();
      expect(pushed['error'], isNull);
      expect(service.pendingCount(), 0);

      final temp2 = Directory.systemTemp.createTempSync(
        'hub_backup_stream_restore_',
      );
      addTearDown(() {
        if (temp2.existsSync()) {
          temp2.deleteSync(recursive: true);
        }
      });
      final paths2 = HubPaths(temp2.path);
      paths2.ensureCreated();
      final db2 = HubDatabase.open(paths2.databaseFile);
      addTearDown(() {
        if (!db2.isClosed) {
          db2.close();
        }
      });
      final store2 = _NoWholeFileAttachmentStore(
        db2,
        paths: paths2,
        clock: clock,
      );
      final service2 = HubBackupService(
        db: db2,
        hubId: 'hub_test',
        key: key,
        client: client,
        attachments: store2,
        backupAttachments: true,
        attachmentChunkSize: chunkSize,
        clock: clock,
      );
      final dryRun = await service2.restoreAttachments(
        source: 'cloud',
        dryRun: true,
      );
      expect(dryRun['attachments'], 1);
      expect(dryRun['chunks'], plain.length ~/ chunkSize);
      expect(dryRun['wouldRestore'], 1);
      final restored = await service2.restoreAttachments(source: 'cloud');
      expect(restored['ok'], isTrue);
      expect(restored['restored'], 1);
      expect(restored['chunks'], plain.length ~/ chunkSize);
      expect(restored['bytes'], plain.length);
      expect(store2.putBytesCalls, 0, reason: '恢复不应整文件 putBytes');
      expect(store2.readBytesCalls, 0, reason: '恢复不应整文件 readBytes');
      final target = paths2.attachmentFile(attachment.sha256);
      expect(target.existsSync(), isTrue);
      expect(await target.readAsBytes(), plain);
      expect(
        target.parent.listSync().where(
          (entity) => entity.path.endsWith('.restore.tmp'),
        ),
        isEmpty,
        reason: '流式写回临时文件应原子改名后无残留',
      );
      final record = store2.findBySha(attachment.sha256);
      expect(record, isNotNull);
      expect(record!.source, 'backup-restore');
      expect(record.name, 'large.bin');
      expect(record.mime, 'application/octet-stream');
    });

    test('附件上传扫描流式校验：损坏文件不产生任何分块/清单出站行', () async {
      final store = HubAttachmentStore(db, paths: paths, clock: clock);
      final attachment = await store.putBytes(
        utf8.encode('expected attachment bytes'),
        mime: 'text/plain',
        name: 'corrupt.txt',
      );
      await paths
          .attachmentFile(attachment.sha256)
          .writeAsBytes(utf8.encode('tampered content with wrong digest'));
      final service = HubBackupService(
        db: db,
        hubId: 'hub_test',
        key: key,
        attachments: store,
        backupAttachments: true,
        attachmentChunkSize: 8,
        clock: clock,
      );
      final result = await service.runOnce(upload: false);
      final attachmentsResult = result['attachments'] as Map<String, dynamic>;
      expect(attachmentsResult['new'], 0);
      expect(attachmentsResult['failed'], 1);
      expect(attachmentsResult['chunks'], 0);
      final outbox = db.raw.select(
        "SELECT COUNT(*) AS c FROM backup_outbox "
        "WHERE entity IN ('attachment_manifest', 'attachment_chunk')",
      );
      expect(outbox.first['c'], 0, reason: '损坏文件校验失败不应留下部分分块');
      final attachmentStatus =
          service.statusJson()['attachments'] as Map<String, dynamic>;
      expect(attachmentStatus['manifestCount'], 0);
    });

    test('cloud 分页拉取：多页恢复、游标续传与 db/附件实体过滤', () async {
      final cloud = _FakeBackupCloud();
      await cloud.start();
      addTearDown(cloud.close);
      cloud.pageSize = 2;
      final client = HubBackupClient(
        baseUri: Uri.parse(cloud.baseUrl),
        headers: const <String, dynamic>{'authorization': 'Bearer hub-token'},
      );
      addTearDown(client.dispose);
      final store = HubAttachmentStore(db, paths: paths, clock: clock);
      final attachment = await store.putBytes(
        utf8.encode('paged attachment bytes alpha beta'),
        mime: 'text/plain',
        name: 'paged.txt',
      );
      final service = HubBackupService(
        db: db,
        hubId: 'hub_test',
        key: key,
        client: client,
        attachments: store,
        backupAttachments: true,
        attachmentChunkSize: 8,
        clock: clock,
      );
      await service.runOnce();
      expect(service.pendingCount(), 0);
      expect(cloud.items.length, greaterThan(3));

      // 直接游标续传：首页 2 条，再用 nextCursor 拉取剩余不重复。
      final firstPage = await client.pull(hubId: 'hub_test', limit: 2);
      expect(firstPage.items, hasLength(2));
      expect(firstPage.hasMore, isTrue);
      expect(firstPage.nextCursor, isNotEmpty);
      final rest = await client.pullAll(
        hubId: 'hub_test',
        startCursor: firstPage.nextCursor,
        pageLimit: 2,
      );
      final firstKeys = firstPage.items
          .map((item) => '${item.entity}|${item.id}')
          .toSet();
      final restKeys = rest.map((item) => '${item.entity}|${item.id}').toSet();
      expect(firstKeys.intersection(restKeys), isEmpty);
      expect(firstKeys.length + restKeys.length, cloud.items.length);

      // db 恢复只拉 db 实体（category=db），且能跨多页恢复。
      db.raw.execute('DELETE FROM hub_memory WHERE id = ?', <Object?>['mem_1']);
      final bodyStart = cloud.pullBodies.length;
      final restored = await service.restore(source: 'cloud');
      expect(restored['ok'], isTrue);
      expect(restored['applied'] as int, greaterThan(0));
      expect(
        db.raw
            .select("SELECT text FROM hub_memory WHERE id = 'mem_1'")
            .first['text'],
        'remember secret alpha',
      );
      final dbPulls = cloud.pullBodies.sublist(bodyStart);
      expect(dbPulls.length, greaterThan(1));
      expect(dbPulls.every((body) => body['category'] == 'db'), isTrue);
      expect(dbPulls.any((body) => body['cursor'] != null), isTrue);

      // 附件恢复只拉附件实体（entity 过滤），且传了 cursor 分页。
      final temp2 = Directory.systemTemp.createTempSync(
        'hub_backup_paged_restore_',
      );
      addTearDown(() {
        if (temp2.existsSync()) {
          temp2.deleteSync(recursive: true);
        }
      });
      final paths2 = HubPaths(temp2.path);
      paths2.ensureCreated();
      final db2 = HubDatabase.open(paths2.databaseFile);
      addTearDown(() {
        if (!db2.isClosed) {
          db2.close();
        }
      });
      final store2 = HubAttachmentStore(db2, paths: paths2, clock: clock);
      final service2 = HubBackupService(
        db: db2,
        hubId: 'hub_test',
        key: key,
        client: client,
        attachments: store2,
        backupAttachments: true,
        attachmentChunkSize: 8,
        clock: clock,
      );
      final attachmentBodyStart = cloud.pullBodies.length;
      final restoredAttachments = await service2.restoreAttachments(
        source: 'cloud',
      );
      expect(restoredAttachments['ok'], isTrue);
      expect(restoredAttachments['restored'], 1);
      expect(
        await paths2.attachmentFile(attachment.sha256).readAsBytes(),
        utf8.encode('paged attachment bytes alpha beta'),
      );
      final attachmentPulls = cloud.pullBodies.sublist(attachmentBodyStart);
      expect(attachmentPulls.isNotEmpty, isTrue);
      expect(
        attachmentPulls.every(
          (body) =>
              body['category'] == 'attachment' &&
              body['entity'] is List &&
              (body['entity'] as List).contains('attachment_manifest') &&
              (body['entity'] as List).contains('attachment_chunk'),
        ),
        isTrue,
      );

      // 旧服务端响应（无 nextCursor/hasMore 字段）仍兼容：restore 可一次拉全。
      cloud.legacyPull = true;
      final legacyRestored = await service2.restoreAttachments(
        source: 'cloud',
        dryRun: true,
      );
      expect(legacyRestored['ok'], isTrue);
      expect(legacyRestored['attachments'], 1);
    });

    test('pull 分页中途失败可重试恢复，push 按批量上限提示续传', () async {
      final cloud = _FakeBackupCloud();
      await cloud.start();
      addTearDown(cloud.close);
      final client = HubBackupClient(
        baseUri: Uri.parse(cloud.baseUrl),
        headers: const <String, dynamic>{'authorization': 'Bearer hub-token'},
      );
      addTearDown(client.dispose);
      cloud.pageSize = 2;
      cloud.failPullAfterPages = 1;
      final service = HubBackupService(
        db: db,
        hubId: 'hub_test',
        key: key,
        client: client,
        clock: clock,
      );
      await service.runOnce();
      expect(service.pendingCount(), 0);
      // 先让首页成功，第二页失败：pullAll 抛错后重置故障再次完整拉取。
      await expectLater(
        client.pullAll(hubId: 'hub_test', pageLimit: 2),
        throwsA(
          isA<HubBackupException>().having(
            (HubBackupException e) => e.code,
            'code',
            'unavailable',
          ),
        ),
      );
      cloud.failPullAfterPages = 0;
      final all = await client.pullAll(hubId: 'hub_test', pageLimit: 2);
      expect(all.length, cloud.items.length);

      // push 批量上限提示：服务端提示 maxBatchItems=1，客户端退避后按 1 条分批续传。
      final cloud2 = _FakeBackupCloud();
      await cloud2.start();
      addTearDown(cloud2.close);
      cloud2.maxBatchItems = 1;
      final client2 = HubBackupClient(
        baseUri: Uri.parse(cloud2.baseUrl),
        headers: const <String, dynamic>{'authorization': 'Bearer hub-token'},
      );
      addTearDown(client2.dispose);
      final temp2 = Directory.systemTemp.createTempSync('hub_backup_batch_');
      addTearDown(() {
        if (temp2.existsSync()) {
          temp2.deleteSync(recursive: true);
        }
      });
      final paths2 = HubPaths(temp2.path);
      paths2.ensureCreated();
      final db2 = HubDatabase.open(paths2.databaseFile);
      addTearDown(() {
        if (!db2.isClosed) {
          db2.close();
        }
      });
      db2.ensureIdentity(primaryTerminalId: 'term_primary', nowMs: now);
      db2.raw.execute(
        'INSERT INTO hub_memory (id, scope, text, created_at) VALUES (?, ?, ?, ?)',
        <Object?>['mem_1', 'room:main', 'batch test alpha', now],
      );
      db2.raw.execute(
        'INSERT INTO hub_memory (id, scope, text, created_at) VALUES (?, ?, ?, ?)',
        <Object?>['mem_2', 'room:main', 'batch test beta', now],
      );
      final service2 = HubBackupService(
        db: db2,
        hubId: 'hub_batch',
        key: key,
        client: client2,
        batchSize: 100,
        clock: clock,
      );
      final firstRun = await service2.runOnce();
      expect('${firstRun['error']}', contains('上限'));
      expect(service2.pendingCount(), greaterThan(1));
      expect(service2.statusJson()['cloudReachable'], isFalse);
      expect(
        db2.raw
            .select(
              "SELECT value FROM backup_state WHERE key = 'push.maxBatchItems'",
            )
            .first['value'],
        '1',
      );
      final attempts = db2.raw
          .select('SELECT attempts FROM backup_outbox ORDER BY id LIMIT 1')
          .first['attempts'];
      expect(attempts, 1);
      // 退避窗口内不强发。
      final tooSoon = await service2.pushPending();
      expect(tooSoon['pushed'], 0);
      now += const Duration(minutes: 10).inMilliseconds;
      var guard = 0;
      while (service2.pendingCount() > 0 && guard < 50) {
        guard++;
        await service2.pushPending();
        now += const Duration(minutes: 10).inMilliseconds;
      }
      expect(service2.pendingCount(), 0);
      expect(cloud2.items.length, greaterThan(1));
      expect(
        cloud2.pushes.every((body) => (body['items'] as List).length == 1),
        isTrue,
      );
      final cursorState = db2.raw
          .select("SELECT value FROM backup_state WHERE key = 'cursor'")
          .first['value'];
      expect('$cursorState', isNotEmpty);
      expect(service2.statusJson()['cloudReachable'], isTrue);
    });

    test('附件与 db 配额互不影响：大附件不挤占 db 配额', () async {
      final cloud = _FakeBackupCloud();
      await cloud.start();
      addTearDown(cloud.close);
      cloud.dbMaxBytes = 4000;
      cloud.attachmentMaxBytes = 80000;
      final client = HubBackupClient(
        baseUri: Uri.parse(cloud.baseUrl),
        headers: const <String, dynamic>{'authorization': 'Bearer hub-token'},
      );
      addTearDown(client.dispose);
      final store = HubAttachmentStore(db, paths: paths, clock: clock);
      final plain = List<int>.generate(30000, (index) => index & 0xff);
      await store.putBytes(
        plain,
        mime: 'application/octet-stream',
        name: 'big.bin',
      );
      final service = HubBackupService(
        db: db,
        hubId: 'hub_test',
        key: key,
        client: client,
        attachments: store,
        backupAttachments: true,
        attachmentChunkSize: plain.length,
        clock: clock,
      );
      final result = await service.runOnce();
      expect(result['error'], isNull);
      expect(service.pendingCount(), 0);
      expect(
        cloud.items.keys.where((key) => key.startsWith('attachment_chunk|')),
        isNotEmpty,
      );
      expect(
        cloud.items.keys.where((key) => !key.startsWith('attachment_')),
        isNotEmpty,
      );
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
        await expectLater(
          client.invoke('hub.backup.restore'),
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

        final restoreDry = await client.invoke(
          'hub.backup.restore',
          args: <String, dynamic>{'source': 'cloud', 'dryRun': true},
        );
        expect(restoreDry['ok'], isTrue);
        expect(restoreDry['dryRun'], isTrue);
        expect(restoreDry['applied'], 0);
        expect(restoreDry['wouldApply'] as int, greaterThan(0));
        final restoreDryOut = StringBuffer();
        expect(
          await runHubCli(
            <String>[
              'backup',
              'restore',
              '--source',
              'cloud',
              '--dry-run',
              '--hub-id',
              'hub_override',
              '--token',
              'hub-token',
              '--data-dir',
              temp.path,
            ],
            out: restoreDryOut,
            err: StringBuffer(),
          ),
          0,
        );
        expect(restoreDryOut.toString(), contains('"dryRun": true'));
        expect(restoreDryOut.toString(), contains('"hubId": "hub_override"'));
        final restoreReal = await client.invoke(
          'hub.backup.restore',
          args: <String, dynamic>{'source': 'cloud'},
        );
        expect(restoreReal['applied'] as int, greaterThan(0));
        final restoreAgain = await client.invoke(
          'hub.backup.restore',
          args: <String, dynamic>{'source': 'cloud'},
        );
        expect(restoreAgain['applied'], 0);
        expect(restoreAgain['idempotent'] as int, greaterThan(0));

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

    test('开启附件备份后 daemon run/restore-attachments 与 CLI 子命令可用', () async {
      final daemon = HubDaemon(
        paths: paths,
        enableChat: false,
        taskSweepInterval: null,
        enableBackup: true,
        enableBackupAttachments: true,
        backupInterval: const Duration(hours: 1),
      );
      await daemon.start(primaryTerminalId: 'term_primary');
      addTearDown(daemon.stop);
      final bytes = utf8.encode('daemon attachment content');
      final record = await daemon.attachmentStore!.putBytes(
        bytes,
        mime: 'text/plain',
        name: 'daemon.txt',
      );
      final client = HubControlClient(paths);
      try {
        final ran = await client.invoke(
          'hub.backup.run',
          args: <String, dynamic>{'upload': false},
        );
        final attachmentResult = ran['attachments'] as Map<String, dynamic>;
        expect(attachmentResult['enabled'], isTrue);
        expect(attachmentResult['new'], 1);
        expect(attachmentResult['chunks'], 1);
        final status = await client.status();
        final backup = status['backup'] as Map<String, dynamic>;
        final attachmentStatus = backup['attachments'] as Map<String, dynamic>;
        expect(attachmentStatus['enabled'], isTrue);
        expect(attachmentStatus['manifestCount'], 1);

        paths.attachmentFile(record.sha256).deleteSync();
        final dry = await client.invoke(
          'hub.backup.restore-attachments',
          args: <String, dynamic>{'source': 'outbox', 'dryRun': true},
        );
        expect(dry['ok'], isTrue);
        expect(dry['dryRun'], isTrue);
        expect(dry['attachments'], 1);
        expect(dry['restored'], 0);
        expect(dry['wouldRestore'], 1);
        expect(dry['skipped'], 0);
        expect(paths.attachmentFile(record.sha256).existsSync(), isFalse);

        final cliOut = StringBuffer();
        expect(
          await runHubCli(
            <String>[
              'backup',
              'restore-attachments',
              '--source',
              'outbox',
              '--dry-run',
              '--data-dir',
              temp.path,
            ],
            out: cliOut,
            err: StringBuffer(),
          ),
          0,
        );
        expect(cliOut.toString(), contains('"dryRun": true'));
        expect(cliOut.toString(), contains('"wouldRestore": 1'));

        final restored = await client.invoke(
          'hub.backup.restore-attachments',
          args: <String, dynamic>{'source': 'outbox'},
        );
        expect(restored['restored'], 1);
        expect(restored['skipped'], 0);
        expect(restored['bytes'], bytes.length);
        expect(paths.attachmentFile(record.sha256).existsSync(), isTrue);
        expect(await paths.attachmentFile(record.sha256).readAsBytes(), bytes);
        final again = await client.invoke(
          'hub.backup.restore-attachments',
          args: <String, dynamic>{'source': 'outbox'},
        );
        expect(again['restored'], 0);
        expect(again['skipped'], 1);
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
      expect(helpOut.toString(), contains('backup restore'));
      expect(helpOut.toString(), contains('--dry-run'));
      expect(helpOut.toString(), contains('--backup-key-protection'));
      expect(helpOut.toString(), contains('--backup-attachments'));
      expect(helpOut.toString(), contains('restore-attachments'));

      final missingBackupErr = StringBuffer();
      expect(
        await runHubCli(
          <String>['serve', '--backup-attachments'],
          out: StringBuffer(),
          err: missingBackupErr,
        ),
        64,
      );
      expect(missingBackupErr.toString(), contains('--backup-attachments'));
    });
  });
}
