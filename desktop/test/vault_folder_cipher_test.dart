import 'dart:convert';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:dobuilder_app_kit/models/vault_folder.dart';
import 'package:dobuilder_app_kit/services/vault/vault_folder_cipher.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('往返加解密，且密文不含明文', () async {
    final salt = VaultFolder.newSalt();
    final cipher = VaultFolderCipher(
      'master-password',
      folderId: 'vf_test',
      salt: salt,
      iterations: 1000,
    );
    final clear = Uint8List.fromList(utf8.encode('HostName example.com'));
    final encrypted = await cipher.encrypt(clear);

    expect(VaultFolderCipher.isEncryptedFile(encrypted), isTrue);
    expect(encrypted.sublist(0, 5), VaultFolderCipher.magic);
    expect(encrypted.toString(), isNot(contains('example.com')));

    final restored = await VaultFolderCipher(
      'master-password',
      folderId: 'vf_test',
      salt: salt,
      iterations: 1000,
    ).decrypt(encrypted);
    expect(restored, clear);
  });

  test('错误密码或篡改会失败', () async {
    final salt = VaultFolder.newSalt();
    final encrypted = await VaultFolderCipher(
      'right',
      folderId: 'vf_test',
      salt: salt,
      iterations: 1000,
    ).encrypt(Uint8List.fromList([1, 2, 3, 4]));

    expect(
      () => VaultFolderCipher(
        'wrong',
        folderId: 'vf_test',
        salt: salt,
        iterations: 1000,
      ).decrypt(encrypted),
      throwsA(isA<SecretBoxAuthenticationError>()),
    );

    final tampered = Uint8List.fromList(encrypted)..[6] ^= 0xff;
    expect(
      () => VaultFolderCipher(
        'right',
        folderId: 'vf_test',
        salt: salt,
        iterations: 1000,
      ).decrypt(tampered),
      throwsA(isA<SecretBoxAuthenticationError>()),
    );
  });

  test('不同文件夹密钥隔离，nonce 每次不同', () async {
    final salt = VaultFolder.newSalt();
    final clear = Uint8List.fromList([9, 9, 9]);
    final a = VaultFolderCipher(
      'pw',
      folderId: 'vf_a',
      salt: salt,
      iterations: 1000,
    );
    final b = VaultFolderCipher(
      'pw',
      folderId: 'vf_b',
      salt: salt,
      iterations: 1000,
    );

    final ea = await a.encrypt(clear);
    final eb = await b.encrypt(clear);
    expect(ea, isNot(equals(eb)));

    expect(() => b.decrypt(ea), throwsA(isA<SecretBoxAuthenticationError>()));

    final second = await a.encrypt(clear);
    expect(
      ea.sublist(5, 5 + VaultFolderCipher.nonceLength),
      isNot(equals(second.sublist(5, 5 + VaultFolderCipher.nonceLength))),
    );
  });
}
