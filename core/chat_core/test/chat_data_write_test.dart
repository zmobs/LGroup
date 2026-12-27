import 'dart:convert';
import 'dart:typed_data';

import 'package:lgroup_chat_core/lgroup_chat_core.dart';
import 'package:test/test.dart';

void main() {
  test('canonical 映射与写能力白名单一致', () {
    expect(kPrimaryDataWriteCapabilities, <String>{
      'data.vault.entry.create',
      'data.library.import',
    });
    expect(
      canonicalDataWriteCapabilityId('vault.entry.create'),
      'data.vault.entry.create',
    );
    expect(
      canonicalDataWriteCapabilityId('library.import'),
      'data.library.import',
    );
    expect(
      canonicalDataWriteCapabilityId('data.vault.entry.create'),
      'data.vault.entry.create',
    );
    expect(canonicalDataWriteCapabilityId('system.power'), isEmpty);
    expect(canonicalDataWriteCapabilityId('  '), isEmpty);
  });

  test('帧类型映射与请求判定', () {
    expect(
      dataWriteResponseType(DataWriteFrame.write),
      DataWriteFrame.writeResult,
    );
    expect(
      dataWriteResponseType(DataWriteFrame.uploadBegin),
      DataWriteFrame.uploadAck,
    );
    expect(
      dataWriteResponseType(DataWriteFrame.uploadChunk),
      DataWriteFrame.uploadAck,
    );
    expect(
      dataWriteResponseType(DataWriteFrame.uploadFinish),
      DataWriteFrame.uploadResult,
    );
    expect(dataWriteResponseType(DataWriteFrame.writeResult), isEmpty);
    expect(isPrimaryDataWriteRequestType(DataWriteFrame.uploadChunk), isTrue);
    expect(isPrimaryDataWriteRequestType('diary.query'), isFalse);
    expect(dataUploadChunkBytes, 256 * 1024);
    expect(newDataWriteRequestId(), hasLength(16));
  });

  test('E2E 信封：JSON 与二进制往返、错钥与篡改均失败', () async {
    final pair = await generateTerminalWriteKeyPair();
    expect(pair.publicKey, hasLength(43));
    expect(pair.privateKey, hasLength(43));

    final payload = <String, Object?>{'title': '凭据', 'password': 'secret-123'};
    final sealed = await sealTerminalJson(
      payload,
      ownerPublicKey: pair.publicKey,
    );
    expect(sealed.startsWith('v1.'), isTrue);
    expect(sealed.contains('secret-123'), isFalse);
    expect(
      await openTerminalJson(sealed, privateKey: pair.privateKey),
      payload,
    );

    final clear = Uint8List.fromList(utf8.encode('分片内容' * 100));
    final sealedBytes = await sealTerminalPayload(
      clear,
      ownerPublicKey: pair.publicKey,
    );
    expect(
      await openTerminalPayload(sealedBytes, privateKey: pair.privateKey),
      clear,
    );

    final other = await generateTerminalWriteKeyPair();
    expect(
      await openTerminalJson(sealed, privateKey: other.privateKey),
      isNull,
    );
    final parts = sealed.split('.');
    expect(parts, hasLength(4));
    final tampered = '${parts[0]}.${parts[1]}.${parts[2]}.${'A' * 24}';
    expect(
      await openTerminalJson(tampered, privateKey: pair.privateKey),
      isNull,
    );
    expect(
      await openTerminalPayload('v1.bad', privateKey: pair.privateKey),
      isNull,
    );
    expect(
      () => sealTerminalJson(payload, ownerPublicKey: 'short'),
      throwsFormatException,
    );
  });
}
