import 'dart:convert';
import 'dart:io';

import 'package:dobuilder_app_kit/services/vault/vault_cli_keypass_store.dart';
import 'package:dobuilder_vault_access_core/vault_access_core.dart';
import 'package:flutter_test/flutter_test.dart';

VaultShare _testShare({bool secret = false}) => VaultShare(
  id: generateVaultShareId(),
  entryId: 1,
  key: 'field',
  label: '测试字段',
  secret: secret,
);

void main() {
  late Directory dataDirectory;
  late VaultCliKeypassStore store;

  setUp(() async {
    dataDirectory = await Directory.systemTemp.createTemp('vault_keypass_');
    store = VaultCliKeypassStore();
    await store.init(dataDirectory);
  });

  tearDown(() async {
    try {
      await dataDirectory.delete(recursive: true);
    } on FileSystemException {
      // 临时目录清理失败不影响结论。
    }
  });

  test('secret keypass 固定 5 分钟，普通 keypass 最长 7 天', () async {
    final secret = await store.issue(
      label: 'secret',
      ttl: const Duration(days: 2),
      allowSecret: true,
      shares: <VaultShare>[_testShare(secret: true)],
    );
    final secretTtl = secret.record.expiresAt.difference(
      secret.record.createdAt,
    );
    expect(secretTtl, vaultSecretKeypassTtl);
    expect(secret.record.secretReadLimit, vaultSecretReadLimit);

    final normal = await store.issue(
      label: 'normal',
      ttl: const Duration(days: 30),
      allowSecret: false,
      shares: <VaultShare>[_testShare()],
    );
    final normalTtl = normal.record.expiresAt.difference(
      normal.record.createdAt,
    );
    expect(normalTtl, vaultMaxKeypassTtl);
  });

  test('过期 keypass 校验失败', () async {
    final issued = await store.issue(
      label: '短',
      ttl: const Duration(seconds: 1),
      allowSecret: false,
      shares: <VaultShare>[_testShare()],
    );
    expect(store.validate(issued.plaintext).id, issued.record.id);
    await Future<void>.delayed(const Duration(milliseconds: 1100));
    expect(
      () => store.validate(issued.plaintext),
      throwsA(
        isA<VaultAccessException>().having(
          (error) => error.code,
          'code',
          'keypass_expired',
        ),
      ),
    );
  });

  test('旧 external_access.json 的令牌不迁移', () async {
    final vault = Directory('${dataDirectory.path}/vault');
    await vault.create(recursive: true);
    await File('${vault.path}/external_access.json').writeAsString(
      jsonEncode(<String, Object?>{
        'enabled': true,
        'tokens': <Object?>[
          <String, Object?>{'id': 'old', 'label': '旧令牌', 'hash': 'x'},
        ],
      }),
    );
    final fresh = VaultCliKeypassStore();
    await fresh.init(dataDirectory);
    expect(fresh.enabled, isFalse);
    expect(fresh.keypasses, isEmpty);
  });

  test('损坏的 keypass 文件按禁用处理且不覆盖', () async {
    final file = File('${dataDirectory.path}/vault/cli_access.json');
    await file.parent.create(recursive: true);
    await file.writeAsString('{not json');
    final fresh = VaultCliKeypassStore();
    await fresh.init(dataDirectory);
    expect(fresh.isReady, isFalse);
    expect(await file.readAsString(), '{not json');
  });
}
