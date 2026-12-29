import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:lgroup_hub_core/hub_core.dart';
import 'package:test/test.dart';

void main() {
  late Directory temp;
  late HubDatabase db;
  late HubPaths paths;
  late HubAttachmentStore store;
  var now = 1000;

  String digestOf(List<int> bytes) => sha256.convert(bytes).toString();

  setUp(() {
    temp = Directory.systemTemp.createTempSync('hub_attachment_');
    paths = HubPaths(temp.path);
    paths.ensureCreated();
    db = HubDatabase.open(paths.databaseFile);
    store = HubAttachmentStore(
      db,
      paths: paths,
      clock: () => DateTime.fromMillisecondsSinceEpoch(now),
    );
  });

  tearDown(() {
    db.close();
    if (temp.existsSync()) {
      temp.deleteSync(recursive: true);
    }
  });

  test('putBytes 内容寻址去重、落盘索引与统计；同名内容不同名字复用同一条', () async {
    final bytes = utf8.encode('hello attachment');
    final digest = digestOf(bytes);
    final first = await store.putBytes(
      bytes,
      mime: 'text/plain',
      name: 'dir/说明.txt',
      source: 'chat',
    );
    expect(first.id, startsWith('att_'));
    expect(first.sha256, digest);
    expect(first.size, bytes.length);
    expect(first.mime, 'text/plain');
    expect(first.name, '说明.txt');
    expect(first.localPath, '${digest.substring(0, 2)}/$digest');
    expect(first.source, 'chat');
    expect(first.state, 'local');
    expect(first.createdAtMs, 1000);
    expect(first.lastUsedAtMs, 1000);

    final file = paths.attachmentFile(digest);
    expect(file.existsSync(), isTrue);
    expect(await file.readAsBytes(), bytes);
    expect(store.fileOf(first)!.path, file.path);

    now = 2000;
    final second = await store.putBytes(bytes, name: '另一个名字.txt');
    expect(second.id, first.id);
    expect(second.name, '另一个名字.txt');
    expect(second.mime, 'text/plain', reason: '空 mime 保留旧值');
    expect(second.createdAtMs, 1000);
    expect(second.lastUsedAtMs, 2000);
    expect(store.localCount, 1);
    expect(store.localBytes, bytes.length);
    expect(await store.readBytes(first.id), bytes);

    // 索引在但字节丢失：putBytes 重新写出内容。
    file.deleteSync();
    expect(store.fileOf(first), isNull);
    final repaired = await store.putBytes(bytes, name: '修复.txt');
    expect(repaired.id, first.id);
    expect(file.existsSync(), isTrue);
  });

  test('readChunks 按块流式读出，最后一块带 last', () async {
    final bytes = utf8.encode('abcdefghij');
    final attachment = await store.putBytes(bytes);
    final chunks = await store.readChunks(attachment.id, chunkSize: 4).toList();
    expect(chunks.length, 3);
    expect(utf8.decode(chunks[0].data), 'abcd');
    expect(chunks[0].index, 0);
    expect(chunks[0].last, isFalse);
    expect(utf8.decode(chunks[1].data), 'efgh');
    expect(chunks[1].last, isFalse);
    expect(utf8.decode(chunks[2].data), 'ij');
    expect(chunks[2].last, isTrue);

    // 空附件也产出一块 last。
    final empty = await store.putBytes(const <int>[]);
    final emptyChunks = await store.readChunks(empty.id).toList();
    expect(emptyChunks.single.last, isTrue);
    expect(emptyChunks.single.data, isEmpty);
  });

  test('分块上传：有序追加、摘要校验后入仓并落索引', () async {
    final bytes = utf8.encode('abcdefghij');
    final digest = digestOf(bytes);
    store.beginUpload(sha256: digest, size: bytes.length, chunkSize: 4);
    await store.putChunk(sha256: digest, index: 0, data: bytes.sublist(0, 4));
    await store.putChunk(sha256: digest, index: 1, data: bytes.sublist(4, 8));
    await store.putChunk(sha256: digest, index: 2, data: bytes.sublist(8));
    final attachment = await store.finishUpload(
      sha256: digest,
      mime: 'application/octet-stream',
      name: '上传.bin',
      source: 'ui:mobile',
    );
    expect(attachment.sha256, digest);
    expect(attachment.size, bytes.length);
    expect(attachment.name, '上传.bin');
    expect(attachment.source, 'ui:mobile');
    expect(paths.attachmentFile(digest).existsSync(), isTrue);
    expect(await store.readBytes(attachment.id), bytes);
    expect(store.localCount, 1);
    expect(store.localBytes, bytes.length);
    if (store.tempDirectory.existsSync()) {
      expect(store.tempDirectory.listSync(), isEmpty);
    }
  });

  test('分块上传错误：乱序、越界、未开始、摘要不符、不完整与 abort', () async {
    final bytes = utf8.encode('abcdefghij');
    final digest = digestOf(bytes);
    expect(
      () => store.beginUpload(sha256: 'not-digest', size: 1),
      throwsA(
        isA<HubAttachmentException>().having(
          (HubAttachmentException e) => e.code,
          'code',
          'bad_frame',
        ),
      ),
    );

    await expectLater(
      store.putChunk(sha256: digest, index: 0, data: bytes),
      throwsA(isA<HubAttachmentException>()),
    );
    store.beginUpload(sha256: digest, size: bytes.length, chunkSize: 4);
    expect(
      () => store.beginUpload(sha256: digest, size: bytes.length),
      throwsA(
        isA<HubAttachmentException>().having(
          (HubAttachmentException e) => e.code,
          'code',
          'conflict',
        ),
      ),
    );
    await expectLater(
      store.putChunk(sha256: digest, index: 1, data: bytes.sublist(0, 4)),
      throwsA(isA<HubAttachmentException>()),
    );
    await store.putChunk(sha256: digest, index: 0, data: bytes.sublist(0, 8));
    final smallDigest = digestOf(utf8.encode('abc'));
    store.beginUpload(sha256: smallDigest, size: 3);
    await expectLater(
      store.putChunk(sha256: smallDigest, index: 0, data: utf8.encode('abcd')),
      throwsA(
        isA<HubAttachmentException>().having(
          (HubAttachmentException e) => e.code,
          'code',
          'blob_too_large',
        ),
      ),
    );
    await store.abortUpload(smallDigest);
    // 不完整 finish 失败并清理临时文件。
    await expectLater(
      store.finishUpload(sha256: digest),
      throwsA(
        isA<HubAttachmentException>().having(
          (HubAttachmentException e) => e.code,
          'code',
          'bad_frame',
        ),
      ),
    );
    expect(store.tempDirectory.listSync(), isEmpty);

    // 摘要不符：声明的 sha 与内容不一致。
    final fakeDigest = digestOf(utf8.encode('other'));
    store.beginUpload(sha256: fakeDigest, size: 3);
    await store.putChunk(
      sha256: fakeDigest,
      index: 0,
      data: utf8.encode('abc'),
    );
    await expectLater(
      store.finishUpload(sha256: fakeDigest),
      throwsA(
        isA<HubAttachmentException>().having(
          (HubAttachmentException e) => e.code,
          'code',
          'blob_digest_mismatch',
        ),
      ),
    );
    expect(store.tempDirectory.listSync(), isEmpty);
    expect(store.localCount, 0);

    // abort 清理临时文件并释放同名上传。
    store.beginUpload(sha256: digest, size: bytes.length);
    await store.putChunk(sha256: digest, index: 0, data: bytes.sublist(0, 4));
    await store.abortUpload(digest);
    if (store.tempDirectory.existsSync()) {
      expect(store.tempDirectory.listSync(), isEmpty);
    }
    store.beginUpload(sha256: digest, size: bytes.length);
    await store.abortUpload(digest);
  });

  test('cleanupTemp 清理遗留半截上传；readChunks 对缺失附件报 not_found', () async {
    store.tempDirectory.createSync(recursive: true);
    final stale = File('${store.tempDirectory.path}/stale.part');
    await stale.writeAsBytes(<int>[1, 2, 3]);
    store.cleanupTemp();
    expect(store.tempDirectory.listSync(), isEmpty);

    await expectLater(
      store.readBytes('missing'),
      throwsA(
        isA<HubAttachmentException>().having(
          (HubAttachmentException e) => e.code,
          'code',
          'not_found',
        ),
      ),
    );
    await expectLater(
      store.readChunks('missing').toList(),
      throwsA(isA<HubAttachmentException>()),
    );

    final attachment = await store.putBytes(utf8.encode('data'));
    paths.attachmentFile(attachment.sha256).deleteSync();
    await expectLater(
      store.readBytes(attachment.id),
      throwsA(
        isA<HubAttachmentException>().having(
          (HubAttachmentException e) => e.code,
          'code',
          'not_found',
        ),
      ),
    );
  });
}
