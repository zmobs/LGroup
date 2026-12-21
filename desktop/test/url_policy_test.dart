import 'dart:io';

import 'package:dobuilder_app_kit/services/automation/url_policy.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('UrlPolicy 白名单', () {
    final policy = UrlPolicy(
      allowedHosts: <String>{'example.com', '*.trusted.test'},
    );

    test('允许精确主机、子域和通配子域', () {
      expect(policy.validate(Uri.parse('https://example.com/a')), isNull);
      expect(policy.validate(Uri.parse('https://api.example.com/a')), isNull);
      expect(policy.validate(Uri.parse('https://x.trusted.test/a')), isNull);
    });

    test('拒绝白名单外的主机', () {
      expect(policy.validate(Uri.parse('https://evil.test/a')), isNotNull);
      expect(policy.allowsHost('example.com.evil.test'), isFalse);
    });

    test('拒绝非 http(s)、凭据和超长 URL', () {
      expect(policy.validate(Uri.parse('file:///etc/passwd')), isNotNull);
      expect(
        policy.validate(Uri.parse('https://user:pass@example.com/a')),
        isNotNull,
      );
      final long = 'https://example.com/${'a' * 3000}';
      expect(policy.validate(Uri.parse(long)), isNotNull);
    });

    test('拒绝字面量私网地址', () {
      final local = UrlPolicy(allowedHosts: <String>{'127.0.0.1'});
      expect(local.validate(Uri.parse('http://127.0.0.1/x')), isNotNull);
    });
  });

  group('私网地址判定', () {
    test('常见 IPv4 私网/回环/CGNAT', () {
      for (final address in <String>[
        '10.0.0.1',
        '172.16.0.1',
        '172.31.255.255',
        '192.168.1.1',
        '169.254.1.1',
        '100.64.0.1',
        '127.0.0.1',
        '0.0.0.0',
      ]) {
        expect(
          UrlPolicy.isPrivateAddress(InternetAddress(address)),
          isTrue,
          reason: address,
        );
      }
    });

    test('公网 IPv4 不误判', () {
      for (final address in <String>['8.8.8.8', '1.1.1.1', '203.0.113.1']) {
        expect(
          UrlPolicy.isPrivateAddress(InternetAddress(address)),
          isFalse,
          reason: address,
        );
      }
    });

    test('IPv6 回环、链路本地与 ULA', () {
      for (final address in <String>['::1', 'fc00::1', 'fe80::1', '::']) {
        expect(
          UrlPolicy.isPrivateAddress(InternetAddress(address)),
          isTrue,
          reason: address,
        );
      }
      expect(
        UrlPolicy.isPrivateAddress(InternetAddress('2001:4860:4860::8888')),
        isFalse,
      );
    });

    test('IPv4-mapped IPv6 也按 IPv4 判定', () {
      expect(
        UrlPolicy.isPrivateAddress(InternetAddress('::ffff:127.0.0.1')),
        isTrue,
      );
    });
  });

  test('localhost 主机名被单独拦截', () {
    expect(UrlPolicy.isBlockedHostname('localhost'), isTrue);
    expect(UrlPolicy.isBlockedHostname('LOCALHOST.'), isTrue);
    expect(UrlPolicy.isBlockedHostname('a.localhost'), isTrue);
    expect(UrlPolicy.isBlockedHostname('example.com'), isFalse);
  });
}
