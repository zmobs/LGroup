import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lgroup_app_kit/services/plugins/plugin_satellite_grants.dart';
import 'package:lgroup_plugin_core/plugin_core.dart';

PluginManifest _manifest({
  String id = 'com.example.server',
  String version = '1.0.0',
  List<String> platforms = const <String>['linux'],
  List<String> capabilities = const <String>['systemd.units'],
  String privilege = 'user',
}) {
  return PluginManifest(
    schemaVersion: 1,
    apiVersion: 1,
    id: id,
    name: '示例',
    version: PluginVersion.parse(version),
    uses: const <String>['ui.close'],
    permissions: const <String>['satellite'],
    satellite: PluginSatelliteSpec(
      platforms: platforms,
      capabilities: capabilities,
      privilege: privilege,
    ),
  );
}

void main() {
  late Directory directory;
  late PluginSatelliteGrantStore store;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp(
      'lgroup_satellite_grants_',
    );
    store = PluginSatelliteGrantStore(directory);
  });

  tearDown(() async {
    if (await directory.exists()) {
      await directory.delete(recursive: true);
    }
  });

  test('按插件与分身分别授权，写入后可重新读取', () async {
    final manifest = _manifest();
    await store.grant(
      manifest: manifest,
      terminalId: 'term_linux_a',
      platform: 'linux',
    );

    expect(await store.grantFor(
      pluginId: manifest.id,
      terminalId: 'term_linux_a',
    ), isNotNull);
    expect(await store.grantFor(
      pluginId: manifest.id,
      terminalId: 'term_linux_b',
    ), isNull);

    // 另一台分身必须单独同意，不会被同一插件全局授权覆盖。
    final reopened = PluginSatelliteGrantStore(directory);
    expect(await reopened.grantsFor(manifest.id), hasLength(1));
    final grant = await reopened.grant(
      manifest: manifest,
      terminalId: 'term_linux_b',
      platform: 'linux',
    );
    expect(grant.terminalId, 'term_linux_b');
    expect(await reopened.grantsFor(manifest.id), hasLength(2));
  });

  test('平台不在插件声明范围内拒绝授权', () async {
    final manifest = _manifest(platforms: const <String>['linux']);
    await expectLater(
      store.grant(
        manifest: manifest,
        terminalId: 'term_mac',
        platform: 'macos',
      ),
      throwsArgumentError,
    );
    expect(await store.grantsFor(manifest.id), isEmpty);
  });

  test('权限判定要求能力命中且满足 root 运行身份', () async {
    final manifest = _manifest(
      capabilities: const <String>['systemd.units', 'apps.deploy'],
      privilege: 'root',
    );
    await store.grant(
      manifest: manifest,
      terminalId: 'term_linux_a',
      platform: 'linux',
    );

    expect(await store.permits(
      pluginId: manifest.id,
      terminalId: 'term_linux_a',
      capability: 'apps.deploy',
    ), isTrue);
    expect(await store.permits(
      pluginId: manifest.id,
      terminalId: 'term_linux_a',
      capability: 'shell.exec',
    ), isFalse);
    expect(await store.permits(
      pluginId: manifest.id,
      terminalId: 'term_other',
      capability: 'apps.deploy',
    ), isFalse);
    expect(await store.permits(
      pluginId: manifest.id,
      terminalId: 'term_linux_a',
      capability: 'apps.deploy',
      requiredPrivilege: 'root',
    ), isTrue);

    final userManifest = _manifest(privilege: 'user');
    await store.grant(
      manifest: userManifest,
      terminalId: 'term_linux_a',
      platform: 'linux',
    );
    expect(await store.permits(
      pluginId: userManifest.id,
      terminalId: 'term_linux_a',
      capability: 'systemd.units',
      requiredPrivilege: 'root',
    ), isFalse);
  });

  test('撤销单台分身授权与卸载清理全部授权', () async {
    final manifest = _manifest(
      platforms: const <String>['linux', 'macos'],
    );
    await store.grant(
      manifest: manifest,
      terminalId: 'term_a',
      platform: 'linux',
    );
    await store.grant(
      manifest: manifest,
      terminalId: 'term_b',
      platform: 'macos',
    );

    expect(await store.revoke(
      pluginId: manifest.id,
      terminalId: 'term_a',
    ), isTrue);
    expect(await store.revoke(
      pluginId: manifest.id,
      terminalId: 'term_a',
    ), isFalse);
    expect(await store.grantsFor(manifest.id), hasLength(1));

    expect(await store.revokePlugin(manifest.id), 1);
    expect(await store.grantsFor(manifest.id), isEmpty);
  });

  test('升级扩大能力时重新授权会覆盖旧范围', () async {
    await store.grant(
      manifest: _manifest(capabilities: const <String>['systemd.units']),
      terminalId: 'term_linux_a',
      platform: 'linux',
    );
    expect(await store.permits(
      pluginId: 'com.example.server',
      terminalId: 'term_linux_a',
      capability: 'apps.deploy',
    ), isFalse);

    final upgraded = _manifest(
      version: '1.1.0',
      capabilities: const <String>['systemd.units', 'apps.deploy'],
    );
    await store.grant(
      manifest: upgraded,
      terminalId: 'term_linux_a',
      platform: 'linux',
    );
    expect(await store.permits(
      pluginId: upgraded.id,
      terminalId: 'term_linux_a',
      capability: 'apps.deploy',
    ), isTrue);
    expect(await store.grantsFor(upgraded.id), hasLength(1));
  });
}
