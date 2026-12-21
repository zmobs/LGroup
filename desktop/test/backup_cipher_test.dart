import 'dart:convert';
import 'dart:typed_data';

import 'package:dobuilder_app_kit/services/backup/backup_cipher.dart';
import 'package:flutter_test/flutter_test.dart';

int _indexOf(List<int> haystack, List<int> needle) {
  for (var index = 0; index <= haystack.length - needle.length; index++) {
    var matched = true;
    for (var offset = 0; offset < needle.length; offset++) {
      if (haystack[index + offset] != needle[offset]) {
        matched = false;
        break;
      }
    }
    if (matched) {
      return index;
    }
  }
  return -1;
}

void main() {
  test('encrypts a diary file with a DBB2 header and decrypts it', () async {
    final cipher = BackupCipher('master-password', iterations: 1000);
    final salt = BackupCipher.generateSalt();
    final clear = Uint8List.fromList(
      List<int>.generate(4000, (index) => index % 251),
    );

    final encrypted = await cipher.encryptForDate(
      clear,
      dateKey: '2026-10-29',
      installSalt: salt,
    );

    expect(BackupCipher.isEncryptedFile(encrypted), isTrue);
    expect(encrypted.sublist(0, 4), [0x44, 0x42, 0x42, 0x32]);
    expect(encrypted[4], salt.length);
    expect(encrypted.sublist(5, 5 + salt.length), salt);
    expect(_indexOf(encrypted, utf8.encode('# 今天')), -1);

    final restored = await BackupCipher(
      'master-password',
      iterations: 1000,
    ).decryptFile(encrypted);
    expect(restored, clear);
  });

  test('includes the date key in the encrypted header', () async {
    final encrypted = await BackupCipher('master-password', iterations: 1000)
        .encryptForDate(
          Uint8List.fromList(utf8.encode('# 今天')),
          dateKey: '2026-10-29',
          installSalt: BackupCipher.generateSalt(),
        );

    final saltSize = encrypted[4];
    final dateSize = encrypted[4 + 1 + saltSize];
    final dateBytes = encrypted.sublist(
      4 + 1 + saltSize + 1,
      4 + 1 + saltSize + 1 + dateSize,
    );
    expect(utf8.decode(dateBytes), '2026-10-29');
  });

  test('derives a different key for each date', () async {
    final cipher = BackupCipher('master-password', iterations: 1000);
    final salt = BackupCipher.generateSalt();
    final clear = Uint8List.fromList(utf8.encode('# 同一天'));

    final first = await cipher.encryptForDate(
      clear,
      dateKey: '2026-10-28',
      installSalt: salt,
    );
    final second = await cipher.encryptForDate(
      clear,
      dateKey: '2026-10-29',
      installSalt: salt,
    );

    expect(first.length, second.length);
    expect(first, isNot(second));
    expect(await cipher.decryptFile(first), clear);
    expect(await cipher.decryptFile(second), clear);
  });

  test('rejects a file encrypted with another password', () async {
    final encrypted = await BackupCipher('right-password', iterations: 1000)
        .encryptForDate(
          Uint8List.fromList([1, 2, 3]),
          dateKey: '2026-10-29',
          installSalt: BackupCipher.generateSalt(),
        );

    await expectLater(
      BackupCipher('wrong-password', iterations: 1000).decryptFile(encrypted),
      throwsA(anything),
    );
  });

  test('rejects a file without the DoBuilder header', () async {
    await expectLater(
      BackupCipher('master-password')
          .decryptFile(Uint8List.fromList([1, 2, 3, 4, 5])),
      throwsA(isA<FormatException>()),
    );
  });
}
