import 'package:dobuilder_plugin_core/plugin_core.dart';
import 'package:test/test.dart';

void main() {
  group('PluginVersion', () {
    test('解析合法版本', () {
      expect(PluginVersion.parse('1.2.3'), const PluginVersion(1, 2, 3));
      expect(PluginVersion.parse('0.0.0'), const PluginVersion(0, 0, 0));
      expect(PluginVersion.parse('10.20.30'), const PluginVersion(10, 20, 30));
    });

    test('拒绝非严格 semver', () {
      for (final value in <String>[
        '',
        '1',
        '1.0',
        '1.0.0.0',
        'v1.0.0',
        '01.0.0',
        '1.0.0-beta',
        '1.0.0+build',
        'a.b.c',
      ]) {
        expect(PluginVersion.tryParse(value), isNull, reason: value);
      }
    });

    test('比较按 major/minor/patch', () {
      const a = PluginVersion(1, 2, 3);
      const b = PluginVersion(1, 2, 4);
      const c = PluginVersion(1, 3, 0);
      const d = PluginVersion(2, 0, 0);
      expect(a < b, isTrue);
      expect(b < c, isTrue);
      expect(c < d, isTrue);
      expect(d > a, isTrue);
      expect(a <= a, isTrue);
      expect(a >= a, isTrue);
      expect(a.compareTo(b), lessThan(0));
    });

    test('等值与 hashCode', () {
      expect(const PluginVersion(1, 2, 3), const PluginVersion(1, 2, 3));
      expect(
        const PluginVersion(1, 2, 3).hashCode,
        const PluginVersion(1, 2, 3).hashCode,
      );
    });
  });
}
