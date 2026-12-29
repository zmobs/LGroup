import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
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

class _FakeBlobSender {
  final List<Map<String, dynamic>> sent = <Map<String, dynamic>>[];
  final List<HubLinkTransport> transports = <HubLinkTransport>[];

  Future<bool> send(
    String peerId,
    HubLinkTransport transport,
    Map<String, dynamic> frame,
  ) async {
    sent.add(Map<String, dynamic>.from(frame));
    transports.add(transport);
    return true;
  }
}

HubLinkFrame _frame(Map<String, dynamic> frame) => HubLinkFrame(
  peerId: 'dev_1',
  transport: HubLinkTransport.lan,
  sessionId: 'sess_1',
  frame: frame,
);

void main() {
  late Directory temp;
  late HubPaths paths;
  late HubDatabase db;
  late HubAttachmentStore store;
  late _FakeBlobSender sender;
  late HubBlobTransferService service;

  setUp(() {
    temp = Directory.systemTemp.createTempSync('hub_blob_service_');
    paths = HubPaths(temp.path);
    paths.ensureCreated();
    db = HubDatabase.open(paths.databaseFile);
    store = HubAttachmentStore(db, paths: paths);
    sender = _FakeBlobSender();
    service = HubBlobTransferService(
      store: store,
      send: sender.send,
      chunkSize: 6,
    );
  });

  tearDown(() {
    db.close();
    if (temp.existsSync()) {
      temp.deleteSync(recursive: true);
    }
  });

  test('blob_put 分块上传落本地仓并回 ack；blob_get 分块流回且校验摘要', () async {
    final bytes = utf8.encode('hello blob attachment');
    final digest = sha256.convert(bytes).toString();
    expect(
      await service.handleFrame(
        _frame(
          HubProtocol.blobPutBegin(
            blobId: digest,
            size: bytes.length,
            chunkSize: 8,
          ),
        ),
      ),
      isTrue,
    );
    var index = 0;
    for (var offset = 0; offset < bytes.length; offset += 8) {
      final end = offset + 8 < bytes.length ? offset + 8 : bytes.length;
      expect(
        await service.handleFrame(
          _frame(
            HubProtocol.blobPutChunk(
              blobId: digest,
              index: index,
              data: bytes.sublist(offset, end),
            ),
          ),
        ),
        isTrue,
      );
      index++;
    }
    expect(
      await service.handleFrame(_frame(HubProtocol.blobPutEnd(blobId: digest))),
      isTrue,
    );
    expect(sender.sent, hasLength(1));
    final ack = sender.sent.single;
    expect(ack['type'], HubFrameType.blobPutAck);
    expect(ack['ok'], isTrue);
    expect(ack['blobId'], digest);
    expect(ack['attachmentId'], isNotNull);
    expect(sender.transports.single, HubLinkTransport.lan);
    expect(store.localCount, 1);
    expect(await store.readBytes(ack['attachmentId'] as String), bytes);

    // blob_get：按 6 字节块流回，最后一块 last=true。
    sender.sent.clear();
    expect(
      await service.handleFrame(
        _frame(HubProtocol.blobGetBegin(blobId: digest)),
      ),
      isTrue,
    );
    await _waitUntil(
      () => sender.sent.any(
        (f) => f['type'] == HubFrameType.blobGetChunk && f['last'] == true,
      ),
      reason: 'blob_get 最后一块',
    );
    final chunks = sender.sent
        .where((f) => f['type'] == HubFrameType.blobGetChunk)
        .toList();
    expect(chunks.length, greaterThan(1));
    final rest = <int>[];
    for (final chunk in chunks) {
      final data = base64Decode(chunk['data'] as String);
      expect(data.length, lessThanOrEqualTo(6 * 1024));
      rest.addAll(
        chunk['data'] is String
            ? base64Decode(chunk['data'] as String)
            : const <int>[],
      );
    }
    expect(rest, bytes);

    // blob_get_ack 释放占位；未知摘要回 blob_abort。
    await service.handleFrame(
      _frame(
        HubProtocol.blobGetAck(
          blobId: digest,
          receivedBytes: bytes.length,
          ok: true,
        ),
      ),
    );
    sender.sent.clear();
    final unknown = sha256.convert(utf8.encode('missing')).toString();
    expect(
      await service.handleFrame(
        _frame(HubProtocol.blobGetBegin(blobId: unknown)),
      ),
      isTrue,
    );
    expect(sender.sent.single['type'], HubFrameType.blobAbort);
    expect(sender.sent.single['reason'], 'not_found');
  });

  test('blob_put 错误：非法摘要、乱序、摘要不符都明确回 ack 且不落库', () async {
    await service.handleFrame(
      _frame(<String, dynamic>{
        'type': HubFrameType.blobPutBegin,
        'blobId': 'not-a-digest',
        'size': 3,
      }),
    );
    expect(sender.sent.last['type'], HubFrameType.blobPutAck);
    expect(sender.sent.last['ok'], isFalse);
    expect(sender.sent.last['error'], 'bad_frame');

    final bytes = utf8.encode('abcdef');
    final digest = sha256.convert(bytes).toString();
    await service.handleFrame(
      _frame(HubProtocol.blobPutBegin(blobId: digest, size: bytes.length)),
    );
    // 乱序（跳过 index 0）→ ack 失败并 abort。
    await service.handleFrame(
      _frame(HubProtocol.blobPutChunk(blobId: digest, index: 1, data: bytes)),
    );
    expect(sender.sent.last['ok'], isFalse);
    expect(sender.sent.last['error'], 'bad_frame');

    // 重新来一次，内容摘要不符。
    final wrongDigest = sha256.convert(utf8.encode('other')).toString();
    await service.handleFrame(
      _frame(HubProtocol.blobPutBegin(blobId: wrongDigest, size: 3)),
    );
    await service.handleFrame(
      _frame(
        HubProtocol.blobPutChunk(
          blobId: wrongDigest,
          index: 0,
          data: utf8.encode('abc'),
        ),
      ),
    );
    await service.handleFrame(
      _frame(HubProtocol.blobPutEnd(blobId: wrongDigest)),
    );
    expect(sender.sent.last['ok'], isFalse);
    expect(sender.sent.last['error'], 'blob_digest_mismatch');
    expect(store.localCount, 0);

    // 非附件帧不消费。
    expect(
      await service.handleFrame(
        _frame(const <String, dynamic>{'type': 'message', 'text': 'hi'}),
      ),
      isFalse,
    );
  });

  test('daemon 控制命令 attachment.put/list/get 与 status.blobs 统计', () async {
    final daemon = HubDaemon(
      paths: paths,
      enableChat: false,
      taskSweepInterval: null,
    );
    await daemon.start(primaryTerminalId: 'term_primary');
    final client = HubControlClient(paths);
    addTearDown(() async {
      await daemon.stop();
      client.close();
    });

    final bytes = utf8.encode('控制端点上传的附件');
    final put = await client.invoke(
      'attachment.put',
      args: <String, dynamic>{
        'data': base64Encode(bytes),
        'name': '报告.txt',
        'mime': 'text/plain',
        'source': 'ui:desktop',
      },
    );
    final attachment = put['attachment'] as Map<String, dynamic>;
    expect(attachment['name'], '报告.txt');
    expect(attachment['size'], bytes.length);
    final attachmentId = attachment['id'] as String;

    final listed = await client.invoke('attachment.list');
    expect((listed['attachments'] as List), hasLength(1));

    final got = await client.invoke(
      'attachment.get',
      args: <String, dynamic>{'attachmentId': attachmentId},
    );
    expect(base64Decode(got['data'] as String), bytes);

    final status = await client.status();
    final blobs = status['blobs'] as Map<String, dynamic>;
    expect(blobs['localCount'], 1);
    expect(blobs['localBytes'], bytes.length);

    await expectLater(
      client.invoke(
        'attachment.get',
        args: <String, dynamic>{'attachmentId': 'missing'},
      ),
      throwsA(
        isA<HubControlException>().having(
          (HubControlException e) => e.code,
          'code',
          'not_found',
        ),
      ),
    );
  });
}
