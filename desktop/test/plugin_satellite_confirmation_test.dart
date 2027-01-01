import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lgroup_app_kit/core/theme.dart';
import 'package:lgroup_app_kit/services/plugins/plugin_satellite_grants.dart';
import 'package:lgroup_app_kit/widgets/plugin_satellite_confirmation.dart';
import 'package:lgroup_app_kit/widgets/plugin_satellite_grant_dialog.dart';
import 'package:lgroup_plugin_core/plugin_core.dart';

PluginManifest _manifest({List<String> capabilities = const <String>['systemd.units']}) {
  return PluginManifest(
    schemaVersion: 1,
    apiVersion: 1,
    id: 'com.example.server',
    name: '服务器管理',
    version: PluginVersion.parse('1.0.0'),
    uses: const <String>['ui.close'],
    permissions: const <String>['satellite'],
    satellite: PluginSatelliteSpec(
      platforms: const <String>['linux'],
      capabilities: capabilities,
      privilege: 'root',
    ),
  );
}

class _MemoryGrantStore extends PluginSatelliteGrantStore {
  _MemoryGrantStore(super.dataDirectory);

  final List<PluginSatelliteGrant> _grants = <PluginSatelliteGrant>[];

  @override
  Future<List<PluginSatelliteGrant>> grantsFor(String pluginId) async =>
      <PluginSatelliteGrant>[
        for (final grant in _grants)
          if (grant.pluginId == pluginId) grant,
      ];

  @override
  Future<PluginSatelliteGrant?> grantFor({
    required String pluginId,
    required String terminalId,
  }) async {
    for (final grant in _grants) {
      if (grant.pluginId == pluginId && grant.terminalId == terminalId) {
        return grant;
      }
    }
    return null;
  }

  @override
  Future<PluginSatelliteGrant> grant({
    required PluginManifest manifest,
    required String terminalId,
    required String platform,
  }) async {
    _grants.removeWhere(
      (grant) =>
          grant.pluginId == manifest.id && grant.terminalId == terminalId,
    );
    final spec = manifest.satellite!;
    final grant = PluginSatelliteGrant(
      pluginId: manifest.id,
      terminalId: terminalId,
      platform: platform,
      capabilities: spec.capabilities,
      privilege: spec.privilege,
      grantedAt: DateTime.now(),
    );
    _grants.add(grant);
    return grant;
  }

  @override
  Future<bool> revoke({
    required String pluginId,
    required String terminalId,
  }) async {
    final before = _grants.length;
    _grants.removeWhere(
      (grant) =>
          grant.pluginId == pluginId && grant.terminalId == terminalId,
    );
    return _grants.length != before;
  }
}

void main() {
  late Directory directory;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('lgroup_satellite_conf_');
  });

  tearDown(() async {
    if (await directory.exists()) {
      await directory.delete(recursive: true);
    }
  });

  testWidgets('确认后逐台落授权，未勾选的旧授权会被撤销', (tester) async {
    final manifest = _manifest();
    final store = _MemoryGrantStore(directory);
    var result = false;
    var targets = const <PluginSatelliteTarget>[
      PluginSatelliteTarget(
        terminalId: 'term_a',
        label: 'seoul-a',
        platform: 'linux',
      ),
      PluginSatelliteTarget(
        terminalId: 'term_b',
        label: 'seoul-b',
        platform: 'linux',
      ),
    ];

    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, setState) => Column(
              children: <Widget>[
                TextButton(
                  onPressed: () async {
                    final ok = await confirmAndGrantPluginSatellites(
                      context,
                      manifest: manifest,
                      dataDirectory: directory, grantStore: store,
                      targetsProvider: () async => targets,
                    );
                    setState(() => result = ok);
                  },
                  child: const Text('安装'),
                ),
              ],
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('安装'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('seoul-a'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('seoul-b'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('同意并授权'));
    await tester.pumpAndSettle();

    expect(result, isTrue);
    expect(
      (await store.grantsFor(manifest.id)).map((g) => g.terminalId).toSet(),
      <String>{'term_a', 'term_b'},
    );
    expect(await store.permits(
      pluginId: manifest.id,
      terminalId: 'term_a',
      capability: 'systemd.units',
      requiredPrivilege: 'root',
    ), isTrue);

    // 第二次只保留 term_a：term_b 的授权应被撤销。
    targets = const <PluginSatelliteTarget>[
      PluginSatelliteTarget(
        terminalId: 'term_a',
        label: 'seoul-a',
        platform: 'linux',
      ),
    ];
    await tester.tap(find.text('安装'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('seoul-a'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('同意并授权'));
    await tester.pumpAndSettle();

    final grants = await store.grantsFor(manifest.id);
    expect(grants.map((g) => g.terminalId), ['term_a']);
    expect(grants.single.capabilities, <String>['systemd.units']);
  });

  testWidgets('用户取消授权时返回 false 且不写授权', (tester) async {
    final manifest = _manifest();
    final store = _MemoryGrantStore(directory);
    bool? result;
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                result = await confirmAndGrantPluginSatellites(
                  context,
                  manifest: manifest,
                  dataDirectory: directory, grantStore: store,
                  targetsProvider: () async => const <PluginSatelliteTarget>[
                    PluginSatelliteTarget(
                      terminalId: 'term_a',
                      label: 'seoul-a',
                      platform: 'linux',
                    ),
                  ],
                );
              },
              child: const Text('安装'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('安装'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();

    expect(result, isFalse);
    expect(await store.grantsFor(manifest.id), isEmpty);
  });

  testWidgets('无匹配平台的分身时无法完成授权', (tester) async {
    final manifest = _manifest();
    final store = _MemoryGrantStore(directory);
    bool? result;
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                result = await confirmAndGrantPluginSatellites(
                  context,
                  manifest: manifest,
                  dataDirectory: directory, grantStore: store,
                  targetsProvider: () async => const <PluginSatelliteTarget>[
                    PluginSatelliteTarget(
                      terminalId: 'term_win',
                      label: 'win-box',
                      platform: 'windows',
                    ),
                  ],
                );
              },
              child: const Text('安装'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('安装'));
    await tester.pumpAndSettle();

    final confirm = tester.widget<FilledButton>(
      find.widgetWithText(FilledButton, '同意并授权'),
    );
    expect(confirm.onPressed, isNull);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(result, isFalse);
  });
}
