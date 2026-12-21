import 'package:dobuilder_plugin_core/plugin_core.dart';
import 'package:test/test.dart';

void main() {
  group('PluginCompatibility', () {
    test('空集合表示不限', () {
      const compatibility = PluginCompatibility();
      expect(compatibility.isUnrestricted, isTrue);
      expect(compatibility.supports(role: null, platformId: null), isTrue);
    });

    test('角色限制', () {
      const compatibility = PluginCompatibility(
        roles: <PluginRole>{PluginRole.primary},
      );
      expect(
        compatibility.supports(role: PluginRole.primary, platformId: null),
        isTrue,
      );
      expect(
        compatibility.supports(role: PluginRole.satellite, platformId: null),
        isFalse,
      );
      expect(compatibility.supports(role: null, platformId: null), isFalse);
    });

    test('平台限制', () {
      const compatibility = PluginCompatibility(platforms: <String>{'windows'});
      expect(compatibility.supports(role: null, platformId: 'windows'), isTrue);
      expect(compatibility.supports(role: null, platformId: 'macos'), isFalse);
      expect(compatibility.supports(role: null, platformId: null), isFalse);
    });

    test('解析未知角色与非法平台会记错误', () {
      final issues = <PluginIssue>[];
      final compatibility = PluginCompatibility.parse(
        <String, Object?>{
          'roles': <Object?>['primary', 'server'],
          'platforms': <Object?>['Windows', 'mac-os'],
        },
        path: 'manifest.compatibility',
        issues: issues,
      );
      expect(compatibility.roles, <PluginRole>{PluginRole.primary});
      expect(compatibility.platforms, isEmpty);
      expect(issues.where((issue) => issue.isError).length, 3);
    });

    test('重复项是警告', () {
      final issues = <PluginIssue>[];
      PluginCompatibility.parse(
        <String, Object?>{
          'roles': <Object?>['primary', 'primary'],
          'platforms': <Object?>['windows', 'windows'],
        },
        path: 'manifest.compatibility',
        issues: issues,
      );
      expect(issues.every((issue) => !issue.isError), isTrue);
      expect(issues.length, 2);
    });

    test('toJson 平台排序', () {
      const compatibility = PluginCompatibility(
        roles: <PluginRole>{PluginRole.satellite, PluginRole.primary},
        platforms: <String>{'macos', 'windows'},
      );
      final json = compatibility.toJson();
      expect(json['platforms'], <String>['macos', 'windows']);
      expect(json['roles'], <String>['primary', 'satellite']);
    });
  });
}
