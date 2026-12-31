import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' show sha256;
import 'package:lgroup_hub_core/hub_core.dart';
import 'package:test/test.dart';

class _FakeTicket {
  _FakeTicket({
    required this.id,
    required this.hubId,
    required this.attachmentId,
    required this.sha256Hex,
    required this.size,
    required this.cipherSize,
    required this.direction,
    required this.expiresAtMs,
  });

  final String id;
  final String hubId;
  final String attachmentId;
  final String sha256Hex;
  final int size;
  final int cipherSize;
  final String direction;
  int expiresAtMs;
  int? uploadedAtMs;
  int? consumedAtMs;
}

/// 极简云端 mock：与 lg-server `/api/hub/blobs/stage*` 契约一致，
/// 只存密文与一次性 ticket，不解密不解析。
class _FakeCloud {
  late HttpServer _server;
  final Map<String, _FakeTicket> tickets = <String, _FakeTicket>{};
  final Map<String, List<int>> objects = <String, List<int>>{};
  List<int>? lastUploaded;
  var _counter = 0;

  String get baseUrl => 'http://127.0.0.1:${_server.port}';

  Future<void> start() async {
    _server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _server.listen(_handle);
  }

  Future<void> close() async {
    await _server.close(force: true);
  }

  bool _isHub(HttpRequest request) =>
      request.headers.value('authorization') == 'Bearer hub-token';

  Future<String> _readText(HttpRequest request) async =>
      utf8.decoder.bind(request).join();

  Future<List<int>> _readBytes(HttpRequest request) async {
    final bytes = <int>[];
    await for (final chunk in request) {
      bytes.addAll(chunk);
    }
    return bytes;
  }

  void _json(HttpRequest request, int status, Map<String, dynamic> body) {
    request.response.statusCode = status;
    request.response.headers.contentType = ContentType.json;
    request.response.write(jsonEncode(body));
  }

  String _key(_FakeTicket ticket) => 'hub-blobs/${ticket.hubId}/${ticket.id}';

  Future<void> _handle(HttpRequest request) async {
    try {
      final path = request.uri.path;
      if (path == '/api/hub/blobs/stage' && request.method == 'POST') {
        await _handleIssue(request);
        return;
      }
      if (path.startsWith('/api/hub/blobs/stage/')) {
        final ticketId = path.substring('/api/hub/blobs/stage/'.length);
        await _handleTicket(request, ticketId);
        return;
      }
      _json(request, 404, <String, dynamic>{
        'error': 'not found',
        'code': 'not_found',
      });
    } on Object catch (error) {
      _json(request, 500, <String, dynamic>{
        'error': 'mock failure: $error',
        'code': 'mock_error',
      });
    } finally {
      await request.response.close();
    }
  }

  Future<void> _handleIssue(HttpRequest request) async {
    if (!_isHub(request)) {
      _json(request, 401, <String, dynamic>{
        'error': '未授权',
        'code': 'unauthorized',
      });
      return;
    }
    final body = jsonDecode(await _readText(request)) as Map<String, dynamic>;
    final direction = body['direction'] as String;
    final ttlSeconds = (body['ttlSeconds'] as num?)?.toInt() ?? 3600;
    final id = 'hbt_${(_counter++).toString().padLeft(24, '0')}';
    final ticket = _FakeTicket(
      id: id,
      hubId: body['hubId'] as String,
      attachmentId: body['attachmentId'] as String,
      sha256Hex: body['sha256'] as String,
      size: body['size'] as int,
      cipherSize: (body['cipherSize'] as num?)?.toInt() ?? 0,
      direction: direction,
      expiresAtMs: DateTime.now().millisecondsSinceEpoch + ttlSeconds * 1000,
    );
    tickets[id] = ticket;
    _json(request, 200, <String, dynamic>{
      'ticket': ticket.id,
      'direction': ticket.direction,
      'hubId': ticket.hubId,
      'attachmentId': ticket.attachmentId,
      'sha256': ticket.sha256Hex,
      'size': ticket.size,
      'cipherSize': ticket.cipherSize,
      'expiresAt': ticket.expiresAtMs,
      'ttlSeconds': ttlSeconds,
      'url': '/api/hub/blobs/stage/${ticket.id}',
      'method': direction == 'put' ? 'PUT' : 'GET',
    });
  }

  Future<void> _handleTicket(HttpRequest request, String ticketId) async {
    final ticket = tickets[ticketId];
    if (ticket == null) {
      _json(request, 404, <String, dynamic>{
        'error': 'ticket 不存在',
        'code': 'not_found',
      });
      return;
    }
    if (ticket.consumedAtMs != null) {
      _json(request, 410, <String, dynamic>{
        'error': 'ticket 已被消费',
        'code': 'consumed',
      });
      return;
    }
    if (DateTime.now().millisecondsSinceEpoch >= ticket.expiresAtMs) {
      _json(request, 410, <String, dynamic>{
        'error': 'ticket 已过期',
        'code': 'expired',
      });
      return;
    }
    final headerChecks = <String, String>{
      'x-hub-id': ticket.hubId,
      'x-attachment-id': ticket.attachmentId,
      'x-blob-sha256': ticket.sha256Hex,
      'x-blob-size': '${ticket.size}',
    };
    for (final entry in headerChecks.entries) {
      final provided = request.headers.value(entry.key);
      if (provided != null && provided != entry.value) {
        _json(request, 400, <String, dynamic>{
          'error': '绑定头不一致',
          'code': 'binding_mismatch',
        });
        return;
      }
    }

    if (request.method == 'PUT') {
      if (ticket.direction == 'get' && !_isHub(request)) {
        _json(request, 401, <String, dynamic>{
          'error': '未授权',
          'code': 'unauthorized',
        });
        return;
      }
      if (ticket.uploadedAtMs != null) {
        _json(request, 409, <String, dynamic>{
          'error': '已上传',
          'code': 'already_uploaded',
        });
        return;
      }
      final bytes = await _readBytes(request);
      if (ticket.cipherSize > 0 && bytes.length != ticket.cipherSize) {
        _json(request, 400, <String, dynamic>{
          'error': '密文大小不符',
          'code': 'size_mismatch',
        });
        return;
      }
      objects[_key(ticket)] = bytes;
      lastUploaded = bytes;
      ticket.uploadedAtMs = DateTime.now().millisecondsSinceEpoch;
      _json(request, 201, <String, dynamic>{
        'ok': true,
        'ticket': ticket.id,
        'cipherSize': bytes.length,
      });
      return;
    }

    if (request.method == 'GET') {
      if (ticket.direction == 'put' && !_isHub(request)) {
        _json(request, 401, <String, dynamic>{
          'error': '未授权',
          'code': 'unauthorized',
        });
        return;
      }
      if (ticket.uploadedAtMs == null) {
        _json(request, 404, <String, dynamic>{
          'error': '尚未上传',
          'code': 'not_uploaded',
        });
        return;
      }
      final bytes = objects.remove(_key(ticket));
      ticket.consumedAtMs = DateTime.now().millisecondsSinceEpoch;
      if (bytes == null) {
        _json(request, 404, <String, dynamic>{
          'error': '对象不存在',
          'code': 'not_found',
        });
        return;
      }
      request.response.statusCode = 200;
      request.response.headers.contentType = ContentType.binary;
      request.response.headers.set('x-hub-id', ticket.hubId);
      request.response.headers.set('x-attachment-id', ticket.attachmentId);
      request.response.headers.set('x-blob-sha256', ticket.sha256Hex);
      request.response.headers.set('x-blob-size', '${ticket.size}');
      request.response.headers.set(
        'x-hub-blob-cipher-size',
        '${ticket.cipherSize > 0 ? ticket.cipherSize : bytes.length}',
      );
      request.response.add(bytes);
      return;
    }

    if (request.method == 'DELETE') {
      if (!_isHub(request)) {
        _json(request, 401, <String, dynamic>{
          'error': '未授权',
          'code': 'unauthorized',
        });
        return;
      }
      objects.remove(_key(ticket));
      tickets.remove(ticket.id);
      _json(request, 200, <String, dynamic>{'ok': true});
      return;
    }

    _json(request, 405, <String, dynamic>{
      'error': 'method not allowed',
      'code': 'method_not_allowed',
    });
  }
}

void main() {
  group('HubBlobStagingCrypto', () {
    test('分块加密/重组还原，密文不含明文且大小可预算', () async {
      final plaintext = utf8.encode('hello staging attachment, 分块加密测试');
      final key = HubBlobStagingCrypto.generateKey();
      expect(key, hasLength(32));
      final ciphertext = await HubBlobStagingCrypto.encrypt(
        plaintext: plaintext,
        key: key,
        chunkSize: 7,
      );
      expect(
        ciphertext.length,
        HubBlobStagingCrypto.cipherSizeFor(plaintext.length, chunkSize: 7),
      );
      expect(ciphertext.sublist(0, 8), HubBlobStagingCrypto.magic);
      expect(
        String.fromCharCodes(ciphertext).contains('hello staging'),
        isFalse,
        reason: '密文容器不应出现明文',
      );
      final decrypted = await HubBlobStagingCrypto.decrypt(
        ciphertext: ciphertext,
        key: key,
      );
      expect(decrypted, plaintext);

      // 篡改任一字节 / 错误密钥都认证失败。
      final tampered = Uint8List.fromList(ciphertext)..[12] ^= 0xff;
      await expectLater(
        HubBlobStagingCrypto.decrypt(ciphertext: tampered, key: key),
        throwsA(
          isA<HubBlobStagingException>().having(
            (HubBlobStagingException e) => e.code,
            'code',
            'decrypt_failed',
          ),
        ),
      );
      final otherKey = HubBlobStagingCrypto.generateKey();
      await expectLater(
        HubBlobStagingCrypto.decrypt(ciphertext: ciphertext, key: otherKey),
        throwsA(
          isA<HubBlobStagingException>().having(
            (HubBlobStagingException e) => e.code,
            'code',
            'decrypt_failed',
          ),
        ),
      );
    });

    test('空明文也产出一帧并可还原；非法容器/密钥明确报错', () async {
      final key = HubBlobStagingCrypto.generateKey();
      final ciphertext = await HubBlobStagingCrypto.encrypt(
        plaintext: const <int>[],
        key: key,
      );
      expect(ciphertext.length, HubBlobStagingCrypto.cipherSizeFor(0));
      expect(
        await HubBlobStagingCrypto.decrypt(ciphertext: ciphertext, key: key),
        isEmpty,
      );
      await expectLater(
        HubBlobStagingCrypto.decrypt(
          ciphertext: utf8.encode('not-a-container'),
          key: key,
        ),
        throwsA(
          isA<HubBlobStagingException>().having(
            (HubBlobStagingException e) => e.code,
            'code',
            'bad_container',
          ),
        ),
      );
      await expectLater(
        HubBlobStagingCrypto.encrypt(
          plaintext: const <int>[1],
          key: const <int>[1],
        ),
        throwsA(
          isA<HubBlobStagingException>().having(
            (HubBlobStagingException e) => e.code,
            'code',
            'invalid_args',
          ),
        ),
      );
    });
  });

  group('HubBlobStagingClient + HubAttachmentStore', () {
    late _FakeCloud cloud;
    late Directory temp;
    late HubPaths paths;
    late HubDatabase db;
    late HubAttachmentStore store;
    late HubBlobStagingClient hubClient;
    late HubBlobStagingClient peerClient;

    setUp(() async {
      cloud = _FakeCloud();
      await cloud.start();
      temp = Directory.systemTemp.createTempSync('hub_staging_');
      paths = HubPaths(temp.path);
      paths.ensureCreated();
      db = HubDatabase.open(paths.databaseFile);
      store = HubAttachmentStore(db, paths: paths);
      hubClient = HubBlobStagingClient(
        baseUri: Uri.parse(cloud.baseUrl),
        headers: const <String, dynamic>{'authorization': 'Bearer hub-token'},
      );
      peerClient = HubBlobStagingClient(baseUri: Uri.parse(cloud.baseUrl));
    });

    tearDown(() async {
      hubClient.dispose();
      peerClient.dispose();
      await cloud.close();
      db.close();
      if (temp.existsSync()) {
        temp.deleteSync(recursive: true);
      }
    });

    test('发送端 → Hub：put ticket 分块加密上传，Hub 取回解密校验落本地仓', () async {
      final plaintext = utf8.encode('large attachment payload ' * 8);
      final digest = sha256.convert(plaintext).toString();
      const chunkSize = 16;
      final key = HubBlobStagingCrypto.generateKey();
      final ticket = await hubClient.issuePutTicket(
        hubId: 'hub_test',
        attachmentId: 'att_pending',
        sha256: digest,
        size: plaintext.length,
        cipherSize: HubBlobStagingCrypto.cipherSizeFor(
          plaintext.length,
          chunkSize: chunkSize,
        ),
        ttlSeconds: 60,
      );
      expect(ticket.direction, 'put');

      final uploadedSize = await peerClient.uploadEncryptedToPutTicket(
        ticket: ticket,
        plaintext: plaintext,
        key: key,
        chunkSize: chunkSize,
      );
      expect(uploadedSize, ticket.cipherSize);
      final stored = cloud.lastUploaded!;
      expect(stored, hasLength(ticket.cipherSize));
      expect(stored, isNot(plaintext));
      expect(stored.sublist(0, 8), HubBlobStagingCrypto.magic);

      final attachment = await hubClient.fetchStagedUploadToStore(
        store: store,
        ticket: ticket,
        key: key,
        name: '大文件.bin',
        mime: 'application/octet-stream',
      );
      expect(attachment.sha256, digest);
      expect(attachment.size, plaintext.length);
      expect(attachment.name, '大文件.bin');
      expect(await store.readBytes(attachment.id), plaintext);
      expect(cloud.objects, isEmpty, reason: 'Hub 取回后对象已删除');
      expect(cloud.tickets[ticket.ticket]?.consumedAtMs, isNotNull);
    });

    test('Hub → 接收端：get ticket 暂存密文，接收端下载解密校验；重复使用被拒', () async {
      final plaintext = utf8.encode('download via staging ' * 6);
      final attachment = await store.putBytes(
        plaintext,
        mime: 'text/plain',
        name: '报告.txt',
      );
      final offer = await hubClient.stageAttachmentDownloadFromStore(
        store: store,
        attachmentId: attachment.id,
        hubId: 'hub_test',
        chunkSize: 20,
        ttlSeconds: 60,
      );
      expect(offer.ticket.direction, 'get');
      expect(offer.key, hasLength(32));
      expect(offer.sha256, attachment.sha256);
      expect(offer.cipherSize, offer.ticket.cipherSize);
      expect(cloud.lastUploaded, isNot(plaintext));
      expect(cloud.objects, isNotEmpty);

      final downloaded = await peerClient.downloadAndDecrypt(
        ticket: offer.ticket,
        key: offer.key,
      );
      expect(downloaded, plaintext);
      expect(cloud.objects, isEmpty, reason: '接收端下载后对象已删除');

      await expectLater(
        peerClient.downloadAndDecrypt(ticket: offer.ticket, key: offer.key),
        throwsA(
          isA<HubBlobStagingException>().having(
            (HubBlobStagingException e) => e.statusCode,
            'statusCode',
            410,
          ),
        ),
      );
    });

    test('错误密钥/摘要不符/过期/失败清理都有明确错误', () async {
      final plaintext = utf8.encode('sensitive payload');
      final attachment = await store.putBytes(plaintext);
      final offer = await hubClient.stageAttachmentDownloadFromStore(
        store: store,
        attachmentId: attachment.id,
        hubId: 'hub_test',
        ttlSeconds: 60,
      );
      final wrongKey = HubBlobStagingCrypto.generateKey();
      await expectLater(
        peerClient.downloadAndDecrypt(ticket: offer.ticket, key: wrongKey),
        throwsA(
          isA<HubBlobStagingException>().having(
            (HubBlobStagingException e) => e.code,
            'code',
            'decrypt_failed',
          ),
        ),
      );

      // 声明摘要与解密重组结果不一致：拒绝落盘/返回。
      final mismatchKey = HubBlobStagingCrypto.generateKey();
      final mismatchCipher = await HubBlobStagingCrypto.encrypt(
        plaintext: plaintext,
        key: mismatchKey,
      );
      final mismatchTicket = await hubClient.issueGetTicket(
        hubId: 'hub_test',
        attachmentId: attachment.id,
        sha256: 'b' * 64,
        size: plaintext.length,
        cipherSize: mismatchCipher.length,
        ttlSeconds: 60,
      );
      await hubClient.uploadCiphertext(mismatchTicket, mismatchCipher);
      await expectLater(
        peerClient.downloadAndDecrypt(ticket: mismatchTicket, key: mismatchKey),
        throwsA(
          isA<HubBlobStagingException>().having(
            (HubBlobStagingException e) => e.code,
            'code',
            'blob_digest_mismatch',
          ),
        ),
      );

      // 客户端本地发现过期，直接拒绝不发请求。
      final expiredLocal = HubBlobStagingTicket(
        ticket: mismatchTicket.ticket,
        hubId: mismatchTicket.hubId,
        attachmentId: mismatchTicket.attachmentId,
        sha256: mismatchTicket.sha256,
        size: mismatchTicket.size,
        direction: 'get',
        expiresAtMs: DateTime.now().millisecondsSinceEpoch - 1,
      );
      await expectLater(
        peerClient.downloadCiphertext(expiredLocal),
        throwsA(
          isA<HubBlobStagingException>().having(
            (HubBlobStagingException e) => e.code,
            'code',
            'expired',
          ),
        ),
      );

      // 服务端过期返回 410 -> 客户端映射 code/status。
      final putTicket = await hubClient.issuePutTicket(
        hubId: 'hub_test',
        attachmentId: 'att_2',
        sha256: attachment.sha256,
        size: attachment.size,
        ttlSeconds: 60,
      );
      cloud.tickets[putTicket.ticket]!.expiresAtMs =
          DateTime.now().millisecondsSinceEpoch - 1;
      await expectLater(
        peerClient.uploadEncryptedToPutTicket(
          ticket: putTicket,
          plaintext: plaintext,
          key: HubBlobStagingCrypto.generateKey(),
        ),
        throwsA(
          isA<HubBlobStagingException>()
              .having((HubBlobStagingException e) => e.code, 'code', 'expired')
              .having(
                (HubBlobStagingException e) => e.statusCode,
                'statusCode',
                410,
              ),
        ),
      );

      // 失败后可以显式 abort 清理。
      final abortTicket = await hubClient.issuePutTicket(
        hubId: 'hub_test',
        attachmentId: 'att_3',
        sha256: attachment.sha256,
        size: attachment.size,
        ttlSeconds: 60,
      );
      await hubClient.abortTicket(abortTicket.ticket);
      expect(cloud.tickets.containsKey(abortTicket.ticket), isFalse);
    });

    test('仅签发失败（无凭据/参数非法）不产生对象', () async {
      await expectLater(
        peerClient.issueTicket(
          hubId: 'hub_test',
          attachmentId: 'att_1',
          sha256: 'a' * 64,
          size: 3,
          direction: 'put',
        ),
        throwsA(
          isA<HubBlobStagingException>().having(
            (HubBlobStagingException e) => e.statusCode,
            'statusCode',
            401,
          ),
        ),
      );
      expect(cloud.tickets, isEmpty);
      await expectLater(
        hubClient.issueTicket(
          hubId: 'hub_test',
          attachmentId: 'att_1',
          sha256: 'a' * 64,
          size: 3,
          direction: 'both',
        ),
        throwsA(isA<HubBlobStagingException>()),
      );
    });
  });

  group('HubDaemon 可选配置与 CLI', () {
    late _FakeCloud cloud;
    late Directory temp;
    late HubPaths paths;

    setUp(() async {
      cloud = _FakeCloud();
      await cloud.start();
      temp = Directory.systemTemp.createTempSync('hub_staging_daemon_');
      paths = HubPaths(temp.path);
    });

    tearDown(() async {
      await cloud.close();
      if (temp.existsSync()) {
        temp.deleteSync(recursive: true);
      }
    });

    test('默认关闭；开启后可通过控制命令完成暂存/取回且 LAN 分块服务仍在', () async {
      final disabled = HubDaemon(
        paths: paths,
        enableChat: false,
        taskSweepInterval: null,
      );
      await disabled.start(primaryTerminalId: 'term_primary');
      final disabledClient = HubControlClient(paths);
      try {
        final status = await disabledClient.status();
        final blobs = status['blobs'] as Map<String, dynamic>;
        expect(blobs['stagingEnabled'], isFalse);
        expect(disabled.blobStagingClient, isNull);
        expect(disabled.blobService, isNotNull);
        await expectLater(
          disabledClient.invoke(
            'attachment.stage.download',
            args: <String, dynamic>{'attachmentId': 'att_x'},
          ),
          throwsA(
            isA<HubControlException>().having(
              (HubControlException e) => e.code,
              'code',
              'staging_disabled',
            ),
          ),
        );
      } finally {
        disabledClient.close();
        await disabled.stop();
      }

      final daemon = HubDaemon(
        paths: paths,
        enableChat: false,
        taskSweepInterval: null,
        enableBlobStaging: true,
        blobStagingEndpoint: Uri.parse(cloud.baseUrl),
        blobStagingHeaders: const <String, dynamic>{
          'authorization': 'Bearer hub-token',
        },
        blobStagingThresholdBytes: 1024,
      );
      await daemon.start(primaryTerminalId: 'term_primary');
      final client = HubControlClient(paths);
      final hubStagingClient = HubBlobStagingClient(
        baseUri: Uri.parse(cloud.baseUrl),
        headers: const <String, dynamic>{'authorization': 'Bearer hub-token'},
      );
      try {
        final status = await client.status();
        final blobs = status['blobs'] as Map<String, dynamic>;
        expect(blobs['stagingEnabled'], isTrue);
        expect(blobs['stagingThresholdBytes'], 1024);
        expect(blobs['stagingEndpoint'], cloud.baseUrl);
        expect(daemon.blobStagingClient, isNotNull);
        expect(daemon.blobService, isNotNull, reason: 'LAN/relay 分块不受影响');

        final plaintext = utf8.encode('daemon staging bytes ' * 4);
        final put = await client.invoke(
          'attachment.put',
          args: <String, dynamic>{
            'data': base64Encode(plaintext),
            'name': 'a.bin',
          },
        );
        final attachmentId =
            (put['attachment'] as Map<String, dynamic>)['id'] as String;
        final offered = await client.invoke(
          'attachment.stage.download',
          args: <String, dynamic>{
            'attachmentId': attachmentId,
            'ttlSeconds': 60,
          },
        );
        final ticket = HubBlobStagingTicket.fromJson(
          Map<String, dynamic>.from(offered['ticket'] as Map),
        );
        final key = base64Decode(offered['key'] as String);
        expect(ticket.direction, 'get');
        final peer = HubBlobStagingClient(baseUri: Uri.parse(cloud.baseUrl));
        addTearDown(peer.dispose);
        expect(
          await peer.downloadAndDecrypt(ticket: ticket, key: key),
          plaintext,
        );

        // 发送端上传到 put ticket，再通过控制命令让 Hub 取回落本地仓。
        final digest = sha256.convert(plaintext).toString();
        final putTicket = await hubStagingClient.issuePutTicket(
          hubId: daemon.identity!.hubId,
          attachmentId: 'att_pending',
          sha256: digest,
          size: plaintext.length,
          ttlSeconds: 60,
        );
        final peerKey = HubBlobStagingCrypto.generateKey();
        await peer.uploadEncryptedToPutTicket(
          ticket: putTicket,
          plaintext: plaintext,
          key: peerKey,
        );
        final fetched = await client.invoke(
          'attachment.stage.upload',
          args: <String, dynamic>{
            'ticket': putTicket.toJson(),
            'key': base64Encode(peerKey),
            'name': 'from-peer.bin',
          },
        );
        final fetchedAttachment = fetched['attachment'] as Map<String, dynamic>;
        expect(fetchedAttachment['sha256'], digest);
        expect(fetchedAttachment['size'], plaintext.length);
        expect(
          await daemon.attachmentStore!.readBytes(
            fetchedAttachment['id'] as String,
          ),
          plaintext,
        );
      } finally {
        hubStagingClient.dispose();
        client.close();
        await daemon.stop();
      }
    });

    test('CLI 参数校验：非法 --blob-stage-url / threshold 返回 64', () async {
      final badUrlErr = StringBuffer();
      expect(
        await runHubCli(
          <String>['serve', '--blob-stage-url', 'ftp://invalid'],
          out: StringBuffer(),
          err: badUrlErr,
        ),
        64,
      );
      expect(badUrlErr.toString(), contains('--blob-stage-url'));

      final badThresholdErr = StringBuffer();
      expect(
        await runHubCli(
          <String>['serve', '--blob-stage-threshold', '0'],
          out: StringBuffer(),
          err: badThresholdErr,
        ),
        64,
      );
      expect(badThresholdErr.toString(), contains('--blob-stage-threshold'));

      final helpOut = StringBuffer();
      expect(
        await runHubCli(<String>['--help'], out: helpOut, err: StringBuffer()),
        0,
      );
      expect(helpOut.toString(), contains('--blob-stage-url'));
    });
  });
}
