import 'dart:convert';

import 'package:cryptography/cryptography.dart';
import 'package:dobuilder_runtime_core/dobuilder_runtime_core.dart';
import 'package:test/test.dart';

CredentialCipher _cipher() {
  return CredentialCipher(
    kdf: Pbkdf2(macAlgorithm: Hmac.sha256(), iterations: 100000, bits: 256),
    iterations: 100000,
  );
}

void main() {
  test('加密 envelope 可往返解密且不裸露 Token', () async {
    final cipher = _cipher();
    const token = 'a1b2c3d4e5f60718293a4b5c6d7e8f90';
    final envelope = await cipher.encrypt(token, 'correct horse');

    expect(CredentialCipher.isEnvelope(envelope), isTrue);
    expect(envelope, isNot(contains(token)));
    expect(await cipher.decrypt(envelope, 'correct horse'), token);
  });

  test('口令错误与篡改的 envelope 都会被拒绝', () async {
    final cipher = _cipher();
    final envelope = await cipher.encrypt('secret-token-value', 'right');

    await expectLater(
      cipher.decrypt(envelope, 'wrong'),
      throwsA(
        isA<FormatException>().having(
          (error) => error.message,
          'message',
          contains('口令错误'),
        ),
      ),
    );

    final decoded = Map<String, dynamic>.from(
      JsonDecoder().convert(envelope) as Map,
    );
    final salt = decoded['salt'] as String;
    decoded['salt'] = salt[0] == 'A'
        ? 'B${salt.substring(1)}'
        : 'A${salt.substring(1)}';
    await expectLater(
      cipher.decrypt(JsonEncoder().convert(decoded), 'right'),
      throwsA(isA<FormatException>()),
    );
  });

  test('明文和历史格式不会被识别成 envelope', () {
    expect(CredentialCipher.isEnvelope('plain-token'), isFalse);
    expect(CredentialCipher.isEnvelope('{"version":0}'), isFalse);
    expect(CredentialCipher.isEnvelope('{oops'), isFalse);
  });
}
