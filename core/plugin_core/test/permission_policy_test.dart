import 'package:dobuilder_plugin_core/plugin_core.dart';
import 'package:test/test.dart';

void main() {
  group('PluginPermissionPolicy', () {
    const policy = PluginPermissionPolicy(
      permissions: <String>{'network', 'storage', 'files'},
      networkHosts: <String>['api.example.com', '*.example.org'],
    );

    test('精确主机与子域白名单', () {
      expect(policy.matchesNetworkHost('api.example.com'), isTrue);
      expect(policy.matchesNetworkHost('API.EXAMPLE.COM'), isTrue);
      expect(policy.matchesNetworkHost('a.example.org'), isTrue);
      expect(policy.matchesNetworkHost('a.b.example.org'), isTrue);
      expect(policy.matchesNetworkHost('example.org'), isFalse);
      expect(policy.matchesNetworkHost('evil-example.org'), isFalse);
    });

    test('网络请求按权限、scheme、私网与白名单依次判定', () {
      expect(
        policy.checkNetworkUri(Uri.parse('https://api.example.com/v1')),
        isNull,
      );
      expect(
        policy.checkNetworkUri(Uri.parse('https://other.example.com/')),
        'network_host_not_allowed',
      );
      expect(
        policy.checkNetworkUri(Uri.parse('ftp://api.example.com/file')),
        'network_scheme',
      );
      expect(
        policy.checkNetworkUri(Uri.parse('http://127.0.0.1:8080/')),
        'network_private_host',
      );
      expect(
        policy.checkNetworkUri(Uri.parse('http://localhost/')),
        'network_private_host',
      );
      expect(
        const PluginPermissionPolicy(permissions: <String>{'storage'})
            .checkNetworkUri(Uri.parse('https://api.example.com/')),
        'permission_network_missing',
      );
    });

    test('已声明但未实现的权限可被诊断', () {
      expect(policy.has('storage'), isTrue);
      expect(policy.declaredOnly, <String>['files']);
      expect(
        PluginPermissionPolicy.declaredOnlyPermissions,
        contains('native'),
      );
    });

    test('拦截内网与链本地 IPv4/IPv6', () {
      expect(PluginPermissionPolicy.isBlockedHost('10.0.0.1'), isTrue);
      expect(PluginPermissionPolicy.isBlockedHost('172.16.5.4'), isTrue);
      expect(PluginPermissionPolicy.isBlockedHost('192.168.1.1'), isTrue);
      expect(PluginPermissionPolicy.isBlockedHost('169.254.1.1'), isTrue);
      expect(PluginPermissionPolicy.isBlockedHost('100.64.0.1'), isTrue);
      expect(PluginPermissionPolicy.isBlockedHost('::1'), isTrue);
      expect(PluginPermissionPolicy.isBlockedHost('fe80::1'), isTrue);
      expect(PluginPermissionPolicy.isBlockedHost('8.8.8.8'), isFalse);
      expect(PluginPermissionPolicy.isBlockedHost('api.example.com'), isFalse);
    });

    test('主机模式只接受域名、可选 *. 前缀', () {
      expect(isValidNetworkHostPattern('api.example.com'), isTrue);
      expect(isValidNetworkHostPattern('*.example.com'), isTrue);
      expect(isValidNetworkHostPattern('*'), isFalse);
      expect(isValidNetworkHostPattern('http://example.com'), isFalse);
      expect(isValidNetworkHostPattern('example.com:443'), isFalse);
      expect(isValidNetworkHostPattern('.example.com'), isFalse);
    });
  });
}
