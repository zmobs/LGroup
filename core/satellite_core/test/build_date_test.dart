import 'package:lgroup_satellite_core/lgroup_satellite_core.dart';
import 'package:test/test.dart';

void main() {
  group('buildDateOf', () {
    test('解析构建脚本注入的日期段', () {
      expect(buildDateOf('0.1.0+01e348c.20261213'), DateTime(2026, 12, 13));
    });

    test('容忍 -dirty 后缀', () {
      expect(
        buildDateOf('0.1.0+01e348c.20261213-dirty'),
        DateTime(2026, 12, 13),
      );
    });

    test('旧构建只有语义版本时返回 null，不用今天兜底', () {
      expect(buildDateOf('0.1.0'), isNull);
      expect(buildDateOf(''), isNull);
    });

    test('日期段非法或越界时返回 null', () {
      expect(buildDateOf('0.1.0+01e348c.2026'), isNull);
      expect(buildDateOf('0.1.0+01e348c.20261301'), isNull);
      expect(buildDateOf('0.1.0+01e348c.2026ab13'), isNull);
    });
  });
}
