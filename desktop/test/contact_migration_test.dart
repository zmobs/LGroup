import 'package:dobuilder_app_kit/data/contact_migration.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('旧列归位判定', () {
    test('带 @ 与域名后缀的值判为邮箱', () {
      expect(classifyLegacyContact('me@example.com'), LegacyContactKind.email);
      expect(
        classifyLegacyContact('  user.name@mail.example.cn  '),
        LegacyContactKind.email,
      );
    });

    test('中国大陆手机号判为手机号', () {
      expect(classifyLegacyContact('13800138000'), LegacyContactKind.phone);
      expect(classifyLegacyContact('+8613800138000'), LegacyContactKind.phone);
      expect(classifyLegacyContact('138 0013 8000'), LegacyContactKind.phone);
    });

    test('带国家码或分隔符的号码判为手机号', () {
      expect(classifyLegacyContact('+14155552671'), LegacyContactKind.phone);
      expect(classifyLegacyContact('0755-88888888'), LegacyContactKind.phone);
    });

    test('纯数字短号不当作手机号，留在账号', () {
      expect(classifyLegacyContact('12345678'), LegacyContactKind.account);
    });

    test('普通账号名留在账号', () {
      expect(classifyLegacyContact('zhangsan'), LegacyContactKind.account);
      expect(
        classifyLegacyContact('user@localhost'),
        LegacyContactKind.account,
      );
      expect(classifyLegacyContact(''), LegacyContactKind.account);
    });
  });
}
