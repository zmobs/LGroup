import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' show sha256;
import 'package:lgroup_hub_core/hub_core.dart';
import 'package:test/test.dart';

class _Ticket {
  _Ticket({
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

/// 假云端 `/api/hub/blobs/stage*`：只收密文、只发 ticket，并记录所有请求体
/// 以断言密钥/明文从未进入云端。
class _FakeCloud {
  late HttpServer _server;
  final Map<String, _Ticket> tickets = <String, _Ticket>{};
  final Map<String, List<int>> objects = <String, List<int>>{};
  final List<String> issueBodies = <String>[];
  final List<String> ticketRequestHeaders = <String>[];
  final List<List<int>> uploadedBodies = <List<int>>[];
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

  Future<String> _readText(HttpRequest request) =>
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

  String _key(_Ticket ticket) => 'hub-blobs/${ticket.hubId}/${ticket.id}';

  Future<void> _handle(HttpRequest request) async {
    try {
      final path = request.uri.path;
      if (path == '/api/hub/blobs/stage' && request.method == 'POST') {
        await _handleIssue(request);
        return;
      }
      if (path.startsWith('/api/hub/blobs/stage/')) {
        await _handleTicket(
          request,
          path.substring('/api/hub/blobs/stage/'.length),
        );
        return;
      }
      _json(request, 404, <String, dynamic>{'code': 'not_found'});
    } on Object catch (error) {
      _json(request, 500, <String, dynamic>{
        'code': 'mock_error',
        'error': '$error',
      });
    } finally {
      await request.response.close();
    }
  }

  Future<void> _handleIssue(HttpRequest request) async {
    if (!_isHub(request)) {
      _json(request, 401, <String, dynamic>{'code': 'unauthorized'});
      return;
    }
    final raw = await _readText(request);
    issueBodies.add(raw);
    final body = jsonDecode(raw) as Map<String, dynamic>;
    final ttlSeconds = (body['ttlSeconds'] as num?)?.toInt() ?? 3600;
    final id = 'hbt_${(_counter++).toString().padLeft(24, '0')}';
    final ticket = _Ticket(
      id: id,
      hubId: body['hubId'] as String,
      attachmentId: body['attachmentId'] as String,
      sha256Hex: body['sha256'] as String,
      size: body['size'] as int,
      cipherSize: (body['cipherSize'] as num?)?.toInt() ?? 0,
      direction: body['direction'] as String,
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
      'url': '/api/hub/blobs/stage/${ticket.id}',
    });
  }

  Future<void> _handleTicket(HttpRequest request, String ticketId) async {
    final ticket = tickets[ticketId];
    if (ticket == null) {
      _json(request, 404, <String, dynamic>{'code': 'not_found'});
      return;
    }
    if (ticket.consumedAtMs != null) {
      _json(request, 410, <String, dynamic>{'code': 'consumed'});
      return;
    }
    if (DateTime.now().millisecondsSinceEpoch >= ticket.expiresAtMs) {
      _json(request, 410, <String, dynamic>{'code': 'expired'});
      return;
    }
    ticketRequestHeaders.add(
      '${request.headers.value('x-hub-id')}|'
      '${request.headers.value('x-attachment-id')}|'
      '${request.headers.value('x-blob-sha256')}|'
      '${request.headers.value('x-blob-size')}',
    );
    if (request.method == 'PUT') {
      if (ticket.direction == 'get' && !_isHub(request)) {
        _json(request, 401, <String, dynamic>{'code': 'unauthorized'});
        return;
      }
      final bytes = await _readBytes(request);
      uploadedBodies.add(bytes);
      if (ticket.cipherSize > 0 && bytes.length != ticket.cipherSize) {
        _json(request, 400, <String, dynamic>{'code': 'size_mismatch'});
        return;
      }
      objects[_key(ticket)] = bytes;
      ticket.uploadedAtMs = DateTime.now().millisecondsSinceEpoch;
      _json(request, 201, <String, dynamic>{'ok': true});
      return;
    }
    if (request.method == 'GET') {
      if (ticket.direction == 'put' && !_isHub(request)) {
        _json(request, 401, <String, dynamic>{'code': 'unauthorized'});
        return;
      }
      if (ticket.uploadedAtMs == null) {
        _json(request, 404, <String, dynamic>{'code': 'not_uploaded'});
        return;
      }
      final bytes = objects.remove(_key(ticket));
      ticket.consumedAtMs = DateTime.now().millisecondsSinceEpoch;
      if (bytes == null) {
        _json(request, 404, <String, dynamic>{'code': 'not_found'});
        return;
      }
      request.response.statusCode = 200;
      request.response.headers.contentType = ContentType.binary;
      request.response.add(bytes);
      return;
    }
    if (request.method == 'DELETE') {
      if (!_isHub(request)) {
        _json(request, 401, <String, dynamic>{'code': 'unauthorized'});
        return;
      }
      objects.remove(_key(ticket));
      tickets.remove(ticket.id);
      _json(request, 200, <String, dynamic>{'ok': true});
      return;
    }
    _json(request, 405, <String, dynamic>{'code': 'method_not_allowed'});
  }
}

HubLinkFrame _linkFrame(
  Map<String, dynamic> frame,
  HubLinkTransport transport,
) => HubLinkFrame(
  peerId: 'dev_1',
  transport: transport,
  sessionId: 'sess_1',
  frame: frame,
);

void main() {
  late _FakeCloud cloud;
  late Directory hubTemp;
  late Directory peerTemp;
  late HubPaths hubPaths;
  late HubPaths peerPaths;
  late HubDatabase hubDb;
  late HubDatabase peerDb;
  late HubAttachmentStore hubStore;
  late HubAttachmentStore peerStore;
  late HubBlobStagingClient hubClient;
  late HubBlobStagingCoordinator coordinator;
  late HubBlobStagingPeerHandler peerHandler;
  late List<Map<String, dynamic>> hubSent;
  late List<Map<String, dynamic>> peerSent;
  const threshold = 16;

  setUp(() async {
    cloud = _FakeCloud();
    await cloud.start();
    hubTemp = Directory.systemTemp.createTempSync('hub_stage_e2e_hub_');
    peerTemp = Directory.systemTemp.createTempSync('hub_stage_e2e_peer_');
    hubPaths = HubPaths(hubTemp.path)..ensureCreated();
    peerPaths = HubPaths(peerTemp.path)..ensureCreated();
    hubDb = HubDatabase.open(hubPaths.databaseFile);
    peerDb = HubDatabase.open(peerPaths.databaseFile);
    hubStore = HubAttachmentStore(hubDb, paths: hubPaths);
    peerStore = HubAttachmentStore(peerDb, paths: peerPaths);
    hubClient = HubBlobStagingClient(
      baseUri: Uri.parse(cloud.baseUrl),
      headers: const <String, dynamic>{'authorization': 'Bearer hub-token'},
    );
    hubSent = <Map<String, dynamic>>[];
    peerSent = <Map<String, dynamic>>[];
    late HubBlobStagingPeerHandler handler;
    coordinator = HubBlobStagingCoordinator(
      store: hubStore,
      client: hubClient,
      hubId: 'hub_1',
      thresholdBytes: threshold,
      ttlSeconds: 60,
      send: (peerId, transport, frame) async {
        hubSent.add(Map<String, dynamic>.from(frame));
        unawaited(handler.handleFrame(frame));
        return true;
      },
    );
    handler = HubBlobStagingPeerHandler(
      store: peerStore,
      send: (frame) async {
        peerSent.add(Map<String, dynamic>.from(frame));
        unawaited(
          coordinator.handleFrame(_linkFrame(frame, HubLinkTransport.relay)),
        );
        return true;
      },
    );
    peerHandler = handler;
  });

  tearDown(() async {
    hubClient.dispose();
    await cloud.close();
    hubDb.close();
    peerDb.close();
    if (hubTemp.existsSync()) {
      hubTemp.deleteSync(recursive: true);
    }
    if (peerTemp.existsSync()) {
      peerTemp.deleteSync(recursive: true);
    }
  });

  test('跨网大文件自动走 R2：Hub 暂存密文 → Peer 下载解密入本地仓；密钥不进云端', () async {
    final plaintext = utf8.encode('large-payload-' * 40);
    expect(plaintext.length, greaterThan(threshold));
    final attachment = await hubStore.putBytes(
      plaintext,
      name: '大文件.bin',
      mime: 'application/octet-stream',
    );

    final result = await peerHandler.requestDownload(
      hubId: 'hub_1',
      attachmentId: attachment.id,
      size: attachment.size,
    );
    expect(result.ok, isTrue, reason: result.message);
    expect(result.state, HubBlobStagingState.stored);
    expect(result.attachment, isNotNull);
    expect(await peerStore.readBytes(result.attachment!.id), plaintext);
    expect(result.attachment!.sha256, sha256.convert(plaintext).toString());

    // Hub 发出的 offer 帧只在 HubLink 层带 key/ticket；云端只收到密文。
    final offer = hubSent.firstWhere(
      (frame) => frame['type'] == HubBlobStagingFrameType.offer,
    );
    expect(offer['key'], isNotNull);
    expect(offer['ticket'], isNotNull);
    expect(
      cloud.issueBodies.every((body) => !body.contains(offer['key'])),
      isTrue,
    );
    expect(cloud.uploadedBodies, hasLength(1));
    expect(cloud.uploadedBodies.single, isNot(plaintext));
    expect(
      String.fromCharCodes(cloud.uploadedBodies.single)
          .contains('large-payload'),
      isFalse,
      reason: '云端不得看到明文',
    );
    expect(
      cloud.uploadedBodies.single.sublist(0, 8),
      HubBlobStagingCrypto.magic,
    );
    expect(cloud.objects, isEmpty, reason: 'Peer 取回后暂存对象已删除');
    expect(
      peerSent.any(
        (frame) =>
            frame['type'] == HubBlobStagingFrameType.ack &&
            frame['state'] == HubBlobStagingState.stored &&
            frame['ok'] == true,
      ),
      isTrue,
    );
  });

  test('反向：执行端经 R2 上传产物，Hub 取回解密校验落本地仓', () async {
    final plaintext = utf8.encode('artifact-upload-' * 30);
    final result = await peerHandler.uploadToHub(
      hubId: 'hub_1',
      plaintext: plaintext,
      name: '产物.zip',
      mime: 'application/zip',
      attachmentId: 'att_upload_1',
    );
    expect(result.ok, isTrue, reason: result.message);
    expect(result.state, HubBlobStagingState.received);
    final stored = hubStore.findBySha(sha256.convert(plaintext).toString());
    expect(stored, isNotNull);
    expect(await hubStore.readBytes(stored!.id), plaintext);
    expect(stored.name, '产物.zip');
    expect(cloud.uploadedBodies.single, isNot(plaintext));
    expect(cloud.objects, isEmpty);
    final offer = hubSent.firstWhere(
      (frame) => frame['type'] == HubBlobStagingFrameType.offer,
    );
    expect(offer['direction'], 'put');
    expect(
      cloud.issueBodies.every((body) => !body.contains(offer['key'])),
      isTrue,
    );
  });

  test('超限/禁用有明确状态并清理暂存；LAN 仍走既有分块', () async {
    final bytes = utf8.encode('0123456789abcdef0123456789abcdef');
    final attachment = await hubStore.putBytes(bytes, name: 'a.bin');
    // 超限：Hub 拒绝后暂存请求回 too_large，且不产生云端对象。
    final hubAckFrames = <Map<String, dynamic>>[];
    final direct = HubBlobStagingCoordinator(
      store: hubStore,
      client: hubClient,
      hubId: 'hub_1',
      thresholdBytes: threshold,
      maxBytes: 8,
      ttlSeconds: 60,
      send: (peerId, transport, frame) async {
        hubAckFrames.add(Map<String, dynamic>.from(frame));
        return true;
      },
    );
    await direct.handleFrame(
      _linkFrame(
        HubBlobStagingFrames.request(
          reqId: 'req_too_large_2',
          hubId: 'hub_1',
          direction: HubBlobStagingRequestDirection.download,
          attachmentId: attachment.id,
          size: attachment.size,
        ),
        HubLinkTransport.relay,
      ),
    );
    expect(hubAckFrames.single['state'], HubBlobStagingState.tooLarge);
    expect(hubAckFrames.single['error'], 'blob_too_large');
    expect(cloud.objects, isEmpty);

    // LAN 链路：即使启用暂存也回 skipped(use_link_blob)，继续既有分块。
    final lanAck = <Map<String, dynamic>>[];
    final lanCoordinator = HubBlobStagingCoordinator(
      store: hubStore,
      client: hubClient,
      hubId: 'hub_1',
      thresholdBytes: threshold,
      send: (peerId, transport, frame) async {
        lanAck.add(Map<String, dynamic>.from(frame));
        return true;
      },
    );
    await lanCoordinator.handleFrame(
      _linkFrame(
        HubBlobStagingFrames.request(
          reqId: 'req_lan',
          hubId: 'hub_1',
          direction: HubBlobStagingRequestDirection.download,
          attachmentId: attachment.id,
          size: attachment.size,
        ),
        HubLinkTransport.lan,
      ),
    );
    expect(lanAck.single['state'], HubBlobStagingState.skipped);
    expect(lanAck.single['error'], 'use_link_blob');

    // 默认关闭（无暂存客户端）：HubBlobTransferService 回 disabled，不阻断分块。
    hubClient.dispose();
    final disabledService = HubBlobTransferService(
      store: hubStore,
      send: (peerId, transport, frame) async {
        hubAckFrames.add(Map<String, dynamic>.from(frame));
        return true;
      },
    );
    expect(disabledService.stagingAvailable, isFalse);
    await disabledService.handleFrame(
      _linkFrame(
        HubBlobStagingFrames.request(
          reqId: 'req_disabled',
          hubId: 'hub_1',
          direction: HubBlobStagingRequestDirection.download,
          attachmentId: attachment.id,
          size: attachment.size,
        ),
        HubLinkTransport.relay,
      ),
    );
    expect(hubAckFrames.last['state'], HubBlobStagingState.disabled);

    // 既有 blob_get 分块仍可用（按 attachmentId 或 blobId 均可）。
    final chunks = <int>[];
    final chunkFrames = <Map<String, dynamic>>[];
    final blobService = HubBlobTransferService(
      store: hubStore,
      chunkSize: 8,
      send: (peerId, transport, frame) async {
        chunkFrames.add(Map<String, dynamic>.from(frame));
        return true;
      },
    );
    await blobService.handleFrame(
      _linkFrame(<String, dynamic>{
        'type': 'blob_get_begin',
        'attachmentId': attachment.id,
      }, HubLinkTransport.lan),
    );
    final deadline = DateTime.now().add(const Duration(seconds: 5));
    while (DateTime.now().isBefore(deadline)) {
      final received = chunkFrames.where((f) => f['type'] == 'blob_get_chunk');
      if (received.any((f) => f['last'] == true)) {
        break;
      }
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    for (final frame in chunkFrames.where(
      (f) => f['type'] == 'blob_get_chunk',
    )) {
      chunks.addAll(base64Decode(frame['data'] as String));
    }
    expect(chunks, bytes);
  });

  test('Peer 侧本地超限/过期错误明确回传且 Hub 清理暂存对象', () async {
    final plaintext = utf8.encode('payload-too-large-for-peer-' * 4);
    final attachment = await hubStore.putBytes(plaintext);
    late HubBlobStagingPeerHandler tinyPeer;
    final tinyCoordinator = HubBlobStagingCoordinator(
      store: hubStore,
      client: hubClient,
      hubId: 'hub_1',
      thresholdBytes: threshold,
      ttlSeconds: 60,
      send: (peerId, transport, frame) async {
        hubSent.add(Map<String, dynamic>.from(frame));
        unawaited(tinyPeer.handleFrame(frame));
        return true;
      },
    );
    tinyPeer = HubBlobStagingPeerHandler(
      store: peerStore,
      maxBytes: 4,
      send: (frame) async {
        peerSent.add(Map<String, dynamic>.from(frame));
        unawaited(
          tinyCoordinator.handleFrame(
            _linkFrame(frame, HubLinkTransport.relay),
          ),
        );
        return true;
      },
    );
    final result = await tinyPeer.requestDownload(
      hubId: 'hub_1',
      attachmentId: attachment.id,
      size: attachment.size,
    );
    expect(result.ok, isFalse);
    expect(result.state, HubBlobStagingState.tooLarge);
    // Hub 收到失败 ack 后 abort ticket，云端对象/票据被清理。
    await Future<void>.delayed(const Duration(milliseconds: 80));
    expect(cloud.objects, isEmpty);
    expect(cloud.tickets, isEmpty);

    // 本地过期 ticket：显式映射 expired，不发请求。
    final expiredOffer = HubBlobStagingFrames.offer(
      reqId: 'req_expired',
      hubId: 'hub_1',
      ticket: HubBlobStagingTicket(
        ticket: 't_expired',
        hubId: 'hub_1',
        attachmentId: attachment.id,
        sha256: attachment.sha256,
        size: attachment.size,
        direction: 'get',
        expiresAtMs: DateTime.now().millisecondsSinceEpoch - 1,
      ),
      key: HubBlobStagingCrypto.generateKey(),
      stagingEndpoint: cloud.baseUrl,
      name: attachment.name,
    );
    final expiredAcks = <Map<String, dynamic>>[];
    final expiredPeer = HubBlobStagingPeerHandler(
      store: peerStore,
      send: (frame) async {
        expiredAcks.add(Map<String, dynamic>.from(frame));
        return true;
      },
    );
    await expiredPeer.handleFrame(expiredOffer);
    expect(expiredAcks.single['ok'], isFalse);
    expect(expiredAcks.single['state'], HubBlobStagingState.expired);
    expect(expiredAcks.single['error'], 'expired');
  });

  test('Hub 主动 pushDownloadToPeer 端到端同样可用', () async {
    final plaintext = utf8.encode('push-download-' * 30);
    final attachment = await hubStore.putBytes(plaintext, name: 'push.bin');
    final offered = await coordinator.pushDownloadToPeer(
      peerId: 'dev_1',
      transport: HubLinkTransport.relay,
      attachmentId: attachment.id,
    );
    expect(offered.ok, isTrue);
    expect(offered.state, HubBlobStagingState.offered);
    await Future<void>.delayed(const Duration(milliseconds: 100));
    final stored = peerHandler.attachmentFor(attachment.id);
    expect(stored, isNotNull);
    expect(await peerStore.readBytes(stored!.id), plaintext);
  });
}
