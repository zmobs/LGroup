import 'package:lgroup_site_identity_core/site_identity_core.dart';
import 'package:test/test.dart';

void main() {
  test('令牌带 dbsi_ 前缀且是 43 位 base64url', () {
    final token = generateSiteIdentityAppToken();
    expect(token.startsWith(siteIdentityAppTokenPrefix), isTrue);
    expect(token.length, siteIdentityAppTokenPrefix.length + 43);
    expect(isSiteIdentityAppTokenFormat(token), isTrue);
    expect(token, isNot(generateSiteIdentityAppToken()));
  });

  test('非法令牌格式被拒绝', () {
    expect(isSiteIdentityAppTokenFormat(''), isFalse);
    expect(isSiteIdentityAppTokenFormat('dbsi_short'), isFalse);
    expect(isSiteIdentityAppTokenFormat('dbsi_${'a' * 43}!'), isFalse);
    expect(isSiteIdentityAppTokenFormat('dbvk_${'a' * 43}'), isFalse);
  });

  test('常量时间比较只对完全相同返回 true', () {
    expect(constantTimeEquals('abc', 'abc'), isTrue);
    expect(constantTimeEquals('abc', 'abd'), isFalse);
    expect(constantTimeEquals('abc', 'ab'), isFalse);
  });
}
