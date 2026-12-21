import 'package:dobuilder_plugin_core/plugin_core.dart';
import 'package:test/test.dart';

void main() {
  group('PluginCompatibility', () {
    test('桌面平台白名单只认 windows / macos / linux', () {
      expect(kPluginHostDesktopPlatformIds, <String>{
        'windows',
        'macos',
        'linux',
      });
    });

    test('空集合表示在宿主允许的平台上不额外限制', () {
      const compatibility = PluginCompatibility();
      expect(compatibility.isUnrestricted, isTrue);
      expect(
        compatibility.supports(role: PluginRole.primary, platformId: 'windows'),
        isTrue,
      );
      expect(
        compatibility.supports(role: PluginRole.primary, platformId: 'linux'),
        isTrue,
      );
      expect(
        compatibility.supports(role: PluginRole.primary, platformId: null),
        isFalse,
      );
      expect(
        compatibility.supports(
          role: PluginRole.satellite,
          platformId: 'windows',
        ),
        isFalse,
      );
      expect(
        compatibility.supports(role: null, platformId: 'windows'),
        isFalse,
      );
    });

    test('角色限制：仅 primary 有效', () {
      const compatibility = PluginCompatibility(
        roles: <PluginRole>{PluginRole.primary},
      );
      expect(
        compatibility.supports(role: PluginRole.primary, platformId: 'macos'),
        isTrue,
      );
      expect(
        compatibility.supports(role: PluginRole.satellite, platformId: 'macos'),
        isFalse,
      );
      expect(compatibility.supports(role: null, platformId: 'macos'), isFalse);
    });

    test('只声明 satellite 的旧清单不会被视为支持', () {
      const compatibility = PluginCompatibility(
        roles: <PluginRole>{PluginRole.satellite},
      );
      expect(
        compatibility.supports(role: PluginRole.primary, platformId: 'windows'),
        isFalse,
      );
    });

    test('平台限制：只允许声明的桌面平台', () {
      const compatibility = PluginCompatibility(platforms: <String>{'windows'});
      expect(
        compatibility.supports(role: PluginRole.primary, platformId: 'windows'),
        isTrue,
      );
      expect(
        compatibility.supports(role: PluginRole.primary, platformId: 'macos'),
        isFalse,
      );
      expect(
        compatibility.supports(role: PluginRole.primary, platformId: 'android'),
        isFalse,
      );
      expect(
        compatibility.supports(role: PluginRole.primary, platformId: null),
        isFalse,
      );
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

    test('satellite 与移动平台兼容读取但记警告', () {
      final issues = <PluginIssue>[];
      final compatibility = PluginCompatibility.parse(
        <String, Object?>{
          'roles': <Object?>['satellite'],
          'platforms': <Object?>['android', 'windows'],
        },
        path: 'manifest.compatibility',
        issues: issues,
      );
      expect(compatibility.roles, <PluginRole>{PluginRole.satellite});
      expect(compatibility.platforms, <String>{'android', 'windows'});
      expect(issues.length, 2);
      expect(issues.every((issue) => !issue.isError), isTrue);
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

    test('toJson 保留废弃字段以便兼容读取旧清单', () {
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
