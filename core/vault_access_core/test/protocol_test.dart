import 'package:dobuilder_vault_access_core/vault_access_core.dart';
import 'package:test/test.dart';

void main() {
  test('keypass 格式、哈希与常量时间比较', () {
    final keypass = generateVaultKeypass();
    expect(keypass, startsWith(vaultKeypassPrefix));
    expect(isVaultKeypassFormat(keypass), isTrue);
    expect(isVaultKeypassFormat('dbvk_short'), isFalse);
    expect(isVaultKeypassFormat('plain-text'), isFalse);

    final other = generateVaultKeypass();
    expect(other, isNot(keypass));
    expect(hashVaultKeypass(keypass), hasLength(64));
    expect(hashVaultKeypass(keypass), isNot(contains(vaultKeypassPrefix)));
    expect(constantTimeEquals('abc', 'abc'), isTrue);
    expect(constantTimeEquals('abc', 'abd'), isFalse);
    expect(constantTimeEquals('abc', 'ab'), isFalse);
  });

  test('shareId 格式与公开模型往返', () {
    final shareId = generateVaultShareId();
    expect(shareId, startsWith(vaultShareIdPrefix));
    expect(isVaultShareIdFormat(shareId), isTrue);
    expect(isVaultShareIdFormat('vsh_short'), isFalse);
    expect(isVaultShareIdFormat('dbvk_a1b2c3d4e5f60718'), isFalse);
    expect(shareId, isNot(generateVaultShareId()));

    const share = VaultShare(
      id: 'vsh_a1b2c3d4e5f60718',
      entryId: 7,
      key: 'api_token',
      label: 'GitHub · api_token',
      secret: false,
    );
    final restoredShare = VaultShare.fromJson(share.toJson());
    expect(restoredShare.id, share.id);
    expect(restoredShare.entryId, 7);
    expect(restoredShare.key, 'api_token');
    expect(restoredShare.secret, isFalse);

    const publicShare = VaultPublicShare(
      shareId: 'vsh_a1b2c3d4e5f60718',
      label: 'GitHub · api_token',
      secret: false,
    );
    final restoredPublic = VaultPublicShare.fromJson(publicShare.toJson());
    expect(restoredPublic.shareId, publicShare.shareId);
    expect(restoredPublic.label, 'GitHub · api_token');
    expect(restoredPublic.toJson().containsKey('entryId'), isFalse);
    expect(restoredPublic.toJson().containsKey('key'), isFalse);

    const read = VaultReadResult(
      shareId: 'vsh_a1b2c3d4e5f60718',
      label: 'GitHub · private_key',
      secret: true,
      value: '-----BEGIN KEY-----\nabc\n-----END KEY-----',
    );
    final readRestored = VaultReadResult.fromJson(read.toJson());
    expect(readRestored.shareId, read.shareId);
    expect(readRestored.value, contains('BEGIN KEY'));
    expect(readRestored.secret, isTrue);

    final status = VaultStatus.fromJson(<String, Object?>{
      'unlocked': true,
      'keypassLabel': '给本地助手',
      'allowSecret': true,
      'secretReadsRemaining': 19,
      'expiresAt': '2026-12-20T10:00:00.000Z',
    });
    expect(status.unlocked, isTrue);
    expect(status.keypassLabel, '给本地助手');
    expect(status.allowSecret, isTrue);
    expect(status.secretReadsRemaining, 19);
    expect(status.expiresAt, isNotNull);
  });
}
