import 'package:dobuilder_app_kit/services/github_app_jwt.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/github_app_test_key.dart';

/// GitHub App 的 RS256 JWT：用 OpenSSL 签出的参考值比对，确认 header / payload
/// 的编码与 PKCS#1 v1.5 填充都和标准实现一致（GitHub 只认 RS256）。
void main() {
  // OpenSSL 3.2 用同一把私钥对下面这条 signingInput 签出的结果。
  const expectedSignature =
      'KrSUZbZn8RL8TGKVMyc0D-1OWbkc1BtoP0TkVJfq_k48f8ks5iwoYWcGUqRovN4GYU7I3vRN'
      'TSaWYtLzMlf3xNkeq7QW5FM_j0rpAfXJ3yFW5E5Npmh97h_-47Qy86BIMeFMqsSf6MizAu_'
      'oDtpE1T7GKZFoEu6YAxvctFBzovjtFhERU2XerPUblefM5JqPoyM8UddxM23sEALy0hoNtV3'
      'HLHnaF-QHAJOGZop_6D4HU5o0LdL8LSjZI5vaOTdSTNyBh1jaDhSyLZASg3wY6Girpbfcwsh'
      'QlkXKYdCfQt3KNO5CuZ_qIKLLXEJbS1iok3TZBfO5SeDRspZ82Mm1Bw';

  final issuedAt = DateTime.utc(2026, 12, 13, 12);

  test('PKCS#1 私钥签出的 JWT 与 OpenSSL 参考签名一致', () {
    final jwt = GitHubAppJwt.sign(
      appId: '123456',
      privateKeyPem: pkcs1TestKey,
      issuedAt: issuedAt,
    );
    final parts = jwt.split('.');
    expect(parts, hasLength(3));
    // header: {"alg":"RS256","typ":"JWT"}
    expect(parts[0], 'eyJhbGciOiJSUzI1NiIsInR5cCI6IkpXVCJ9');
    // payload: {"iat":1797163200,"exp":1797163740,"iss":123456}
    expect(
      parts[1],
      'eyJpYXQiOjE3OTcxNjMyMDAsImV4cCI6MTc5NzE2Mzc0MCwiaXNzIjoxMjM0NTZ9',
    );
    expect(parts[2], expectedSignature);
  });

  test('PKCS#8 形式的同一把私钥签出一模一样的结果', () {
    final fromPkcs1 = GitHubAppJwt.sign(
      appId: '123456',
      privateKeyPem: pkcs1TestKey,
      issuedAt: issuedAt,
    );
    final fromPkcs8 = GitHubAppJwt.sign(
      appId: '123456',
      privateKeyPem: pkcs8TestKey,
      issuedAt: issuedAt,
    );
    expect(fromPkcs8, fromPkcs1);
  });

  test('iss 支持字符串形式，签发时间默认落在过去 60 秒', () {
    final jwt = GitHubAppJwt.sign(
      appId: 'not-a-number',
      privateKeyPem: pkcs1TestKey,
      issuedAt: GitHubAppJwt.recommendedIssuedAt(issuedAt),
    );
    expect(jwt, contains('.'));

    final recommended = GitHubAppJwt.recommendedIssuedAt(issuedAt);
    expect(issuedAt.difference(recommended), const Duration(seconds: 60));
    expect(recommended.isUtc, isTrue);
  });

  test('有效期超过 10 分钟直接拒绝，不等 GitHub 回 401', () {
    expect(
      () => GitHubAppJwt.sign(
        appId: '1',
        privateKeyPem: pkcs1TestKey,
        issuedAt: issuedAt,
        lifetime: const Duration(minutes: 30),
      ),
      throwsArgumentError,
    );
  });

  test('不是 PEM、被截断或类型不对的私钥都抛 FormatException', () {
    for (final pem in <String>[
      '',
      'not a pem',
      '-----BEGIN RSA PRIVATE KEY-----\nMIIEow\n-----END RSA PRIVATE KEY-----',
      '-----BEGIN PUBLIC KEY-----\nAAAA\n-----END PUBLIC KEY-----',
    ]) {
      expect(
        () => GitHubAppJwt.sign(
          appId: '1',
          privateKeyPem: pem,
          issuedAt: issuedAt,
        ),
        throwsA(isA<FormatException>()),
        reason: '应该拒绝：$pem',
      );
    }
  });
}
