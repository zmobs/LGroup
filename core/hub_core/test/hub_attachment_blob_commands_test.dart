import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:lgroup_hub_core/hub_core.dart';
import 'package:test/test.dart';

void main() {
  late Directory temp;
  late HubPaths paths;
  late HubDaemon daemon;
  late HubControlClient client;

  setUp(() async {
    temp = Directory.systemTemp.createTempSync('hub_blob_cmd_');
    paths = HubPaths(temp.path);
    daemon = HubDaemon(
      paths: paths,
      enableChat: false,
      taskSweepInterval: null,
    );
    await daemon.start(primaryTerminalId: 'term_primary');
    client = HubControlClient(paths);
  });

  tearDown(() async {
    client.close();
    await daemon.stop();
    if (temp.existsSync()) {
      temp.deleteSync(recursive: true);
    }
  });

  test('attachment.blob.put 分块上传、finish 落库，blob.get 分块读回且与本机 put 兼容', () async {
    final bytes = utf8.encode('分块上传的跨端附件内容 hello-hub-blob');
    final digest = sha256.convert(bytes).toString();
    final begin = await client.invoke(
      'attachment.blob.put.begin',
      args: <String, dynamic>{
        'blobId': digest,
        'size': bytes.length,
        'chunkSize': 8,
        'name': '报告.txt',
        'mime': 'text/plain',
        'source': 'ui:desktop',
      },
    );
    expect(begin['blobId'], digest);
    expect(begin['chunkSize'], 8);

    var index = 0;
    for (var offset = 0; offset < bytes.length; offset += 8) {
      final end = offset + 8 < bytes.length ? offset + 8 : bytes.length;
      final chunk = await client.invoke(
        'attachment.blob.put.chunk',
        args: <String, dynamic>{
          'blobId': digest,
          'index': index,
          'data': base64Encode(bytes.sublist(offset, end)),
        },
      );
      expect(chunk['index'], index);
      index++;
    }
    final finished = await client.invoke(
      'attachment.blob.put.end',
      args: <String, dynamic>{'blobId': digest},
    );
    final attachment = finished['attachment'] as Map<String, dynamic>;
    expect(attachment['name'], '报告.txt');
    expect(attachment['mime'], 'text/plain');
    expect(attachment['size'], bytes.length);
    final attachmentId = attachment['id'] as String;

    final getBegin = await client.invoke(
      'attachment.blob.get.begin',
      args: <String, dynamic>{'attachmentId': attachmentId, 'chunkSize': 8},
    );
    expect(getBegin['blobId'], digest);
    expect(getBegin['size'], bytes.length);
    expect(getBegin['chunks'], (bytes.length + 7) ~/ 8);

    final rebuilt = <int>[];
    var getIndex = 0;
    while (true) {
      final chunk = await client.invoke(
        'attachment.blob.get.chunk',
        args: <String, dynamic>{
          'attachmentId': attachmentId,
          'index': getIndex,
          'chunkSize': 8,
        },
      );
      final data = base64Decode(chunk['data'] as String);
      rebuilt.addAll(data);
      final last = chunk['last'] == true;
      getIndex++;
      if (last) {
        break;
      }
    }
    expect(rebuilt, bytes);
    final ack = await client.invoke(
      'attachment.blob.get.ack',
      args: <String, dynamic>{'attachmentId': attachmentId},
    );
    expect(ack['ok'], isTrue);
    expect(ack['exists'], isTrue);

    // 本机回环 attachment.get / attachment.put 仍可用且内容寻址去重。
    final legacyGet = await client.invoke(
      'attachment.get',
      args: <String, dynamic>{'attachmentId': attachmentId},
    );
    expect(base64Decode(legacyGet['data'] as String), bytes);
    final legacyPut = await client.invoke(
      'attachment.put',
      args: <String, dynamic>{'data': base64Encode(bytes), 'name': '报告副本.txt'},
    );
    expect(
      (legacyPut['attachment'] as Map<String, dynamic>)['id'],
      attachmentId,
    );
    final status = await client.status();
    final blobs = status['blobs'] as Map<String, dynamic>;
    expect(blobs['localCount'], 1);
    expect(blobs['localBytes'], bytes.length);
  });

  test('attachment.blob 分块错误明确报错并清理临时上传', () async {
    final bytes = utf8.encode('abcdefgh');
    final digest = sha256.convert(bytes).toString();
    await client.invoke(
      'attachment.blob.put.begin',
      args: <String, dynamic>{
        'blobId': digest,
        'size': bytes.length,
        'chunkSize': 4,
      },
    );
    // 乱序分块：拒绝并中止本次上传。
    await expectLater(
      client.invoke(
        'attachment.blob.put.chunk',
        args: <String, dynamic>{
          'blobId': digest,
          'index': 1,
          'data': base64Encode(bytes.sublist(4)),
        },
      ),
      throwsA(
        isA<HubControlException>().having(
          (HubControlException e) => e.code,
          'code',
          'bad_frame',
        ),
      ),
    );
    await expectLater(
      client.invoke(
        'attachment.blob.put.end',
        args: <String, dynamic>{'blobId': digest},
      ),
      throwsA(
        isA<HubControlException>().having(
          (HubControlException e) => e.code,
          'code',
          'not_found',
        ),
      ),
    );

    // 重新开始后可显式中止；再次 chunk 报 not_found。
    await client.invoke(
      'attachment.blob.put.begin',
      args: <String, dynamic>{
        'blobId': digest,
        'size': bytes.length,
        'chunkSize': 4,
      },
    );
    final aborted = await client.invoke(
      'attachment.blob.put.abort',
      args: <String, dynamic>{'blobId': digest},
    );
    expect(aborted['aborted'], isTrue);
    await expectLater(
      client.invoke(
        'attachment.blob.put.chunk',
        args: <String, dynamic>{
          'blobId': digest,
          'index': 0,
          'data': base64Encode(bytes.sublist(0, 4)),
        },
      ),
      throwsA(
        isA<HubControlException>().having(
          (HubControlException e) => e.code,
          'code',
          'not_found',
        ),
      ),
    );

    // 读取不存在的附件与越界分块都明确 404 / bad_frame。
    await expectLater(
      client.invoke(
        'attachment.blob.get.begin',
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
    final put = await client.invoke(
      'attachment.put',
      args: <String, dynamic>{'data': base64Encode(bytes), 'name': 'x.bin'},
    );
    final id = (put['attachment'] as Map<String, dynamic>)['id'] as String;
    await expectLater(
      client.invoke(
        'attachment.blob.get.chunk',
        args: <String, dynamic>{
          'attachmentId': id,
          'index': 99,
          'chunkSize': 4,
        },
      ),
      throwsA(
        isA<HubControlException>().having(
          (HubControlException e) => e.code,
          'code',
          'bad_frame',
        ),
      ),
    );
  });
}
