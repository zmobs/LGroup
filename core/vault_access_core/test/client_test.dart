import 'dart:io';

import 'package:dobuilder_vault_access_core/vault_access_core.dart';
import 'package:test/test.dart';

import 'support/fake_vault_server.dart';

void main() {
  late FakeVaultServer server;

  setUp(() async {
    server = await FakeVaultServer.start();
  });

  tearDown(() async {
    await server.close();
  });

  test('status / list / read 走 loopback 并带鉴权头', () async {
    final client = VaultAccessClient(
      endpointFile: server.endpointFile,
      keypass: server.token,
    );

    final status = await client.status();
    expect(status.unlocked, isTrue);
    expect(status.keypassLabel, '测试 keypass');
    expect(status.allowSecret, isTrue);

    final shares = await client.list();
    expect(shares, hasLength(2));
    expect(shares.first.shareId, server.apiShareId);
    expect(shares.first.label, 'GitHub · api_token');
    expect(shares.first.toJson().containsKey('entryId'), isFalse);

    final normal = await client.read(shareId: server.apiShareId);
    expect(normal.value, 'tok-1');
    expect(normal.secret, isFalse);

    final secret = await client.read(shareId: server.keyShareId);
    expect(secret.value, contains('BEGIN KEY'));
    expect(secret.secret, isTrue);
  });

  test('锁箱与字段缺失返回稳定错误码', () async {
    final client = VaultAccessClient(
      endpointFile: server.endpointFile,
      keypass: server.token,
    );

    await expectLater(
      client.read(shareId: 'vsh_0000000000000000'),
      throwsA(
        isA<VaultAccessException>().having(
          (error) => error.code,
          'code',
          'not_found',
        ),
      ),
    );

    server.locked = true;
    await expectLater(
      client.list(),
      throwsA(
        isA<VaultAccessException>().having(
          (error) => error.code,
          'code',
          'vault_locked',
        ),
      ),
    );
  });

  test('普通 keypass 读密钥项得到 secret_scope_required', () async {
    server.allowSecret = false;
    final client = VaultAccessClient(
      endpointFile: server.endpointFile,
      keypass: server.token,
    );
    await expectLater(
      client.read(shareId: server.keyShareId),
      throwsA(
        isA<VaultAccessException>().having(
          (error) => error.code,
          'code',
          'secret_scope_required',
        ),
      ),
    );
  });

  test('端点文件缺失时返回 app_unavailable', () async {
    final missing = File(
      '${Directory.systemTemp.path}/no_such_vault_endpoint.json',
    );
    final client = VaultAccessClient(
      endpointFile: missing,
      keypass: server.token,
    );
    await expectLater(
      client.status(),
      throwsA(
        isA<VaultAccessException>().having(
          (error) => error.code,
          'code',
          'app_unavailable',
        ),
      ),
    );
  });

  test('读取 keypass 文件并校验格式', () async {
    final file = File(
      '${Directory.systemTemp.path}/vault_keypass_${DateTime.now().microsecondsSinceEpoch}',
    );
    addTearDown(() async {
      try {
        await file.delete();
      } on FileSystemException {
        // ignore
      }
    });
    await file.writeAsString(' ${server.token}\n');
    expect(await readVaultKeypassFile(file), server.token);

    await file.writeAsString('not-a-keypass');
    await expectLater(
      readVaultKeypassFile(file),
      throwsA(
        isA<VaultAccessException>().having(
          (error) => error.code,
          'code',
          'keypass_file_invalid',
        ),
      ),
    );
  });
}
